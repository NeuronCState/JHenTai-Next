import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../model/lan_device_trust.dart';
import '../setting/advanced_setting.dart';
import '../setting/fish_audio_setting.dart';
import '../utils/toast_util.dart';
import 'engine/fish_audio_model_catalog.dart';
import 'engine/fish_audio_model_store.dart';
import 'engine/voice_runtime_installer.dart';
import 'fish_audio_adaptive_prosody.dart';
import 'fish_audio_cancellation.dart';
import 'fish_audio_playback.dart';
import 'lan_sharing_runtime.dart';
import 'log.dart';
import 'path_service.dart';

export 'fish_audio_cancellation.dart';
export 'fish_audio_playback.dart';

enum FishAudioSpeechState { idle, synthesizing, playing, error }

/// Fish Audio 3/2 synthesis, caching, and playback service.
///
/// Calls the configured local/LAN HTTP endpoint (`/v1/tts` with fallback to
/// OpenAI-compatible `/v1/audio/speech`), caches generated WAV audio under
/// `tempDir/fish_audio_cache` (bounded, least recently used first), and plays it
/// through [FishAudioPlayback].
///
/// Only one local request is current: [stop] or a newer request cancels the
/// older one, which then fails with [FishAudioCancelledException]. LAN host
/// synthesis ([synthesizeAudioBytesCached]) is outside that scope.
FishAudioSpeechService fishAudioSpeechService = FishAudioSpeechService();

class FishAudioSpeechService extends GetxController {
  FishAudioSpeechService({
    FishAudioPlayback? playback,
    Directory? cacheDirectory,
    Future<List<int>> Function(String text, FishAudioCancelToken token)?
    synthesizer,
    this.maxCacheBytes = defaultMaxCacheBytes,
  }) : _playback = playback ?? AudioplayersFishAudioPlayback(),
       _cacheDirectoryOverride = cacheDirectory,
       _synthesizer = synthesizer;

  static const String speechStateId = 'fish_audio_speech_state';
  static const int defaultMaxCacheBytes = 512 * 1024 * 1024;

  final FishAudioPlayback _playback;
  final Directory? _cacheDirectoryOverride;
  final Future<List<int>> Function(String text, FishAudioCancelToken token)?
  _synthesizer;
  final int maxCacheBytes;

  FishAudioSpeechState status = FishAudioSpeechState.idle;
  int? activePageIndex;
  String? lastError;

  /// The current local request; cancelled by [stop] and by newer requests.
  FishAudioCancelToken? _current;
  Future<void>? _foregroundSynthesis;
  _PrefetchJob? _prefetch;

  /// Files that cache eviction must keep: the one being played here, and the
  /// last one handed to an external (native) player.
  String? _playingPath;
  String? _handedOutPath;

  /// The last file written while the audio cache was off.
  String? _uncachedPath;
  int _tempSequence = 0;

  bool get isSynthesizing => status == FishAudioSpeechState.synthesizing;

  bool get isPlaying => status == FishAudioSpeechState.playing;

  bool get isBusy => isSynthesizing || isPlaying;

  Directory get _cacheDirectory =>
      _cacheDirectoryOverride ??
      Directory(p.join(pathService.tempDir.path, 'fish_audio_cache'));

  /// Removes short standalone SFX / onomatopoeia lines when enabled.
  static String cleanTextForSpeech(
    String rawText, {
    required bool skipOnomatopoeia,
  }) {
    final List<String> lines = rawText.split(RegExp(r'\r?\n'));
    final RegExp sfxLine = RegExp(
      r'^[ドドンッゴゴゴザワザワバキッバンパチッポンカチッハァッうっあぁーっ・…!?！？♡♥♪\s]{1,5}$',
    );
    final List<String> kept = <String>[];
    for (final String raw in lines) {
      final String line = raw.trim();
      if (line.isEmpty) {
        continue;
      }
      if (skipOnomatopoeia && sfxLine.hasMatch(line)) {
        continue;
      }
      kept.add(line);
    }
    return kept.join('\n').trim();
  }

  /// Synthesizes and plays [text]. Returns normally when stopped or superseded.
  ///
  /// [nextPageText] is read after this page has been synthesized; a non-empty
  /// value is prefetched into the cache.
  Future<void> speakText({
    required int pageIndex,
    required String text,
    bool forceRegenerate = false,
    String? Function()? nextPageText,
  }) async {
    final String cleaned = cleanTextForSpeech(
      text,
      skipOnomatopoeia: fishAudioSetting.skipOnomatopoeia.value,
    );
    if (cleaned.isEmpty) {
      toast('readerVoiceNoText'.tr);
      return;
    }

    final FishAudioCancelToken token = _beginRequest(pageIndex);
    try {
      await token.guard(_playback.stop());
      final File audioFile = await _obtainAudio(
        cleaned,
        forceRegenerate: forceRegenerate,
        token: token,
      );
      token.throwIfCancelled();
      final String? next = nextPageText?.call();
      if (next != null) {
        unawaited(prefetch(text: next));
      }

      _playingPath = audioFile.path;
      status = FishAudioSpeechState.playing;
      update(<Object>[speechStateId]);
      await token.guard(
        _playback.play(
          audioFile,
          speed: fishAudioSetting.speechSpeed.value,
          volume: fishAudioSetting.speechVolume.value,
        ),
      );
      _playingPath = null;
      _finishRequest(token);
    } on FishAudioCancelledException {
      // Whoever cancelled owns the state now.
    } on Object catch (error, stack) {
      if (!_isCurrent(token)) {
        return;
      }
      log.warning('Fish Audio synthesis/playback failed: $error');
      log.trace(stack);
      _playingPath = null;
      lastError = error.toString();
      status = FishAudioSpeechState.error;
      update(<Object>[speechStateId]);
      toast('readerVoiceSynthesizeFailed'.tr);
      _finishRequest(token);
    }
  }

  /// Marks the service busy while the caller prepares text (e.g. OCR). [stop]
  /// or a newer request cancels the returned token.
  FishAudioCancelToken beginPreparing(int pageIndex) {
    final FishAudioCancelToken token = _beginRequest(pageIndex);
    unawaited(_stopPlayback());
    return token;
  }

  /// Ends a [beginPreparing] request that will not be spoken.
  void finishPreparing(FishAudioCancelToken token) => _finishRequest(token);

  /// Stops playback and cancels the current request. [keepPrefetch] leaves the
  /// background synthesis of an upcoming page running (used on page turns).
  Future<void> stop({bool keepPrefetch = false}) async {
    _current?.cancel();
    _current = null;
    if (!keepPrefetch) {
      _cancelPrefetch();
    }
    _playingPath = null;
    _handedOutPath = null;
    if (status != FishAudioSpeechState.idle || activePageIndex != null) {
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
    }
    await _stopPlayback();
  }

  /// Synthesizes [text] into the cache at low priority. Changes no visible
  /// state, and any foreground request for other text cancels it.
  Future<void> prefetch({required String text}) async {
    if (!fishAudioSetting.prefetchNextPage.value ||
        !fishAudioSetting.enableAudioCache.value ||
        lanSharingRuntime.isMobileZeroStorageActive) {
      return;
    }
    final String cleaned = cleanTextForSpeech(
      text,
      skipOnomatopoeia: fishAudioSetting.skipOnomatopoeia.value,
    );
    if (cleaned.isEmpty) {
      return;
    }
    final String key = _buildCacheKey(cleaned);
    final _PrefetchJob? running = _prefetch;
    if (running?.key == key) {
      return running!.done;
    }
    _cancelPrefetch();
    final _PrefetchJob job = _PrefetchJob(key);
    _prefetch = job;
    job.done = _runPrefetch(job, cleaned);
    return job.done;
  }

  Future<void> _runPrefetch(_PrefetchJob job, String text) async {
    try {
      while (_foregroundSynthesis != null) {
        await job.token.guard(_foregroundSynthesis!);
      }
      job.token.throwIfCancelled();
      job.started = true;
      await _resolveOrSynthesize(
        text,
        forceRegenerate: false,
        token: job.token,
      );
    } on FishAudioCancelledException {
      // Superseded by a foreground request or stopped.
    } on Object catch (error) {
      log.debug('Fish Audio prefetch failed: $error');
    } finally {
      if (identical(_prefetch, job)) {
        _prefetch = null;
      }
    }
  }

  void _cancelPrefetch() {
    _prefetch?.token.cancel();
    _prefetch = null;
  }

  FishAudioCancelToken _beginRequest(int pageIndex) {
    _current?.cancel();
    final FishAudioCancelToken token = FishAudioCancelToken();
    _current = token;
    _playingPath = null;
    activePageIndex = pageIndex;
    lastError = null;
    status = FishAudioSpeechState.synthesizing;
    update(<Object>[speechStateId]);
    return token;
  }

  bool _isCurrent(FishAudioCancelToken token) =>
      identical(_current, token) && !token.isCancelled;

  void _finishRequest(FishAudioCancelToken token) {
    if (!_isCurrent(token)) {
      return;
    }
    _current = null;
    status = FishAudioSpeechState.idle;
    activePageIndex = null;
    update(<Object>[speechStateId]);
  }

  Future<void> _stopPlayback() async {
    try {
      await _playback.stop();
    } on Object catch (error) {
      log.warning('Failed to stop Fish Audio playback: $error');
    }
  }

  /// Foreground synthesis: joins a running prefetch of the same text, and
  /// cancels any other so it cannot delay this request.
  Future<File> _obtainAudio(
    String text, {
    required bool forceRegenerate,
    required FishAudioCancelToken token,
  }) async {
    final _PrefetchJob? job = _prefetch;
    if (job != null) {
      if (job.started && !forceRegenerate && job.key == _buildCacheKey(text)) {
        await token.guard(job.done);
      } else {
        _cancelPrefetch();
      }
    }
    final Completer<void> busy = Completer<void>();
    _foregroundSynthesis = busy.future;
    try {
      return await token.guard(
        _resolveOrSynthesize(
          text,
          forceRegenerate: forceRegenerate,
          token: token,
        ),
      );
    } finally {
      busy.complete();
      if (identical(_foregroundSynthesis, busy.future)) {
        _foregroundSynthesis = null;
      }
    }
  }

  Future<int> clearCache() async {
    final Directory dir = _cacheDirectory;
    if (!await dir.exists()) {
      return 0;
    }
    int deleted = 0;
    await for (final FileSystemEntity entity in dir.list()) {
      if (entity is File && !_isProtected(entity.path)) {
        try {
          await entity.delete();
          deleted++;
        } on Object {
          // Best-effort cache cleanup.
        }
      }
    }
    return deleted;
  }

  bool _isProtected(String path) =>
      (_playingPath != null && p.equals(path, _playingPath!)) ||
      (_handedOutPath != null && p.equals(path, _handedOutPath!));

  /// Deletes least recently used WAV files until the cache fits
  /// [maxCacheBytes]. [keep] and files in use are never deleted.
  @visibleForTesting
  Future<void> trimCache({String? keep}) async {
    try {
      final Directory dir = _cacheDirectory;
      if (!await dir.exists()) {
        return;
      }
      final DateTime staleTemp = DateTime.now().subtract(
        const Duration(hours: 1),
      );
      final List<(File, FileStat)> entries = <(File, FileStat)>[];
      int total = 0;
      await for (final FileSystemEntity entity in dir.list()) {
        if (entity is! File) {
          continue;
        }
        final FileStat stat = await entity.stat();
        if (stat.type != FileSystemEntityType.file) {
          continue;
        }
        if (entity.path.endsWith('.tmp')) {
          // Left behind by an interrupted write.
          if (stat.modified.isBefore(staleTemp)) {
            await entity.delete();
          }
          continue;
        }
        total += stat.size;
        entries.add((entity, stat));
      }
      entries.sort((a, b) => a.$2.modified.compareTo(b.$2.modified));
      for (final (File file, FileStat stat) in entries) {
        if (total <= maxCacheBytes) {
          break;
        }
        if (_isProtected(file.path) ||
            (keep != null && p.equals(file.path, keep))) {
          continue;
        }
        try {
          await file.delete();
          total -= stat.size;
        } on Object {
          // In use or already gone.
        }
      }
    } on FileSystemException catch (error) {
      log.warning('Failed to trim Fish Audio cache: $error');
    }
  }

  Future<List<int>> synthesizeToBytes({
    required int pageIndex,
    required String text,
    bool forceRegenerate = false,
  }) async {
    final String cleaned = cleanTextForSpeech(
      text,
      skipOnomatopoeia: fishAudioSetting.skipOnomatopoeia.value,
    );
    if (cleaned.isEmpty) {
      throw StateError('当前页未识别到可朗读文本');
    }
    _cancelPrefetch();
    return _runSynthesis(
      pageIndex,
      (FishAudioCancelToken token) =>
          token.guard(_requestTtsAudio(cleaned, token)),
    );
  }

  Future<File> synthesizeToFile({
    required int pageIndex,
    required String text,
    bool forceRegenerate = false,
  }) async {
    final String cleaned = cleanTextForSpeech(
      text,
      skipOnomatopoeia: fishAudioSetting.skipOnomatopoeia.value,
    );
    if (cleaned.isEmpty) {
      throw StateError('当前页未识别到可朗读文本');
    }
    return _runSynthesis(pageIndex, (FishAudioCancelToken token) async {
      final File file = await _obtainAudio(
        cleaned,
        forceRegenerate: forceRegenerate,
        token: token,
      );
      _handedOutPath = file.path;
      return file;
    });
  }

  Future<T> _runSynthesis<T>(
    int pageIndex,
    Future<T> Function(FishAudioCancelToken token) synthesize,
  ) async {
    final FishAudioCancelToken token = _beginRequest(pageIndex);
    try {
      await token.guard(_playback.stop());
      final T result = await synthesize(token);
      token.throwIfCancelled();
      _finishRequest(token);
      return result;
    } on FishAudioCancelledException {
      rethrow;
    } on Object catch (error) {
      if (!_isCurrent(token)) {
        throw const FishAudioCancelledException();
      }
      lastError = error.toString();
      _finishRequest(token);
      rethrow;
    }
  }

  Future<File> _resolveOrSynthesize(
    String text, {
    required bool forceRegenerate,
    required FishAudioCancelToken token,
  }) async {
    await _cacheDirectory.create(recursive: true);
    final String cacheKey = _buildCacheKey(text);
    final File cached = File(p.join(_cacheDirectory.path, '$cacheKey.wav'));
    if (fishAudioSetting.enableAudioCache.value &&
        !forceRegenerate &&
        await cached.exists() &&
        await cached.length() > 44) {
      await _touch(cached);
      return cached;
    }

    token.throwIfCancelled();
    final List<int> audioBytes = await _requestTtsAudio(text, token);
    token.throwIfCancelled();
    final File file = await _writeCacheFile(cached, audioBytes);
    await _replaceUncached(file.path);
    await trimCache(keep: file.path);
    return file;
  }

  /// With the cache off only the newest file is kept, so playback still works
  /// and nothing accumulates.
  Future<void> _replaceUncached(String path) async {
    final String? previous = _uncachedPath;
    _uncachedPath = fishAudioSetting.enableAudioCache.value ? null : path;
    if (previous == null ||
        p.equals(previous, path) ||
        (_playingPath != null && p.equals(previous, _playingPath!))) {
      return;
    }
    try {
      await File(previous).delete();
    } on FileSystemException {
      // In use or already gone.
    }
  }

  Future<File> _writeCacheFile(File target, List<int> bytes) async {
    final File temp = File('${target.path}.${_tempSequence++}.tmp');
    await temp.writeAsBytes(bytes, flush: true);
    if (await target.exists()) {
      await target.delete();
    }
    return temp.rename(target.path);
  }

  Future<void> _touch(File file) async {
    try {
      await file.setLastModified(DateTime.now());
    } on FileSystemException {
      // Only affects eviction order.
    }
  }

  String _buildCacheKey(
    String text, {
    String? modelId,
    String? emotionStyle,
    String? toneMode,
    String? customToneInstruct,
    String? refText,
    double? temperature,
    double? topP,
    double? repetitionPenalty,
    int? seed,
    String? refHash,
  }) {
    final String payload = jsonEncode(<String, dynamic>{
      'text': text,
      'model': modelId ?? fishAudioSetting.selectedModelId.value,
      'emotion': emotionStyle ?? fishAudioSetting.emotionStyle.value.name,
      'toneMode': toneMode ?? fishAudioSetting.toneMode.value.name,
      'customToneInstruct':
          customToneInstruct ?? fishAudioSetting.customToneInstruct.value,
      'multiSpeaker': fishAudioSetting.enableMultiSpeaker.value,
      'ref': refHash ?? fishAudioSetting.referenceAudioPath.value,
      'refText': refText ?? fishAudioSetting.referenceAudioText.value,
      'temp': temperature ?? fishAudioSetting.temperature.value,
      'topP': topP ?? fishAudioSetting.topP.value,
      'rep': repetitionPenalty ?? fishAudioSetting.repetitionPenalty.value,
      'seed': seed ?? fishAudioSetting.seed.value,
    });
    return sha256.convert(utf8.encode(payload)).toString();
  }

  Future<String?> _resolveLocalInstalledModelId() async {
    final String? configured = fishAudioSetting.selectedModelId.value?.trim();
    if (configured != null && configured.isNotEmpty) {
      try {
        final Directory dir = Directory(
          p.join(pathService.jhFishAudioModelDir.path, configured),
        );
        if (await dir.exists()) {
          return configured;
        }
      } on Object {
        return configured;
      }
    }
    try {
      final Directory root = pathService.jhFishAudioModelDir;
      if (!await root.exists()) {
        return configured;
      }
      for (final FishAudioModelDescriptor model
          in FishAudioModelCatalog.models) {
        final Directory dir = Directory(p.join(root.path, model.id));
        if (await dir.exists()) {
          return model.id;
        }
      }
    } on Object {
      // Ignore when pathService isn't initialized in headless tests.
    }
    return configured;
  }

  Future<bool> _hasAnyLocalFishModel() async {
    try {
      final Directory root = pathService.jhFishAudioModelDir;
      if (!await root.exists()) {
        return false;
      }
      for (final FishAudioModelDescriptor model
          in FishAudioModelCatalog.models) {
        final Directory dir = Directory(p.join(root.path, model.id));
        if (await dir.exists()) {
          return true;
        }
      }
    } on Object {
      return false;
    }
    return false;
  }

  Future<List<int>> _requestTtsAudio(
    String text,
    FishAudioCancelToken token,
  ) async {
    if (_synthesizer != null) {
      return _synthesizer(text, token);
    }
    final String base =
        fishAudioSetting.endpointUrl.value.replaceAll(RegExp(r'/+$'), '');
    final Uri? baseUri = Uri.tryParse(base);
    final bool isLocalEndpoint =
        baseUri != null &&
        (baseUri.host == '127.0.0.1' || baseUri.host == 'localhost');

    final bool hasPreferredLan =
        advancedSetting.lanPreferredServerDeviceId.value.trim().isNotEmpty;
    final bool isMobile = Platform.isIOS || Platform.isAndroid;
    final bool hasLocalModel = isMobile ? false : await _hasAnyLocalFishModel();
    final bool shouldTryLan =
        isMobile ||
        hasPreferredLan ||
        (isLocalEndpoint &&
            !hasLocalModel &&
            lanSharingRuntime.trustService.trustedDevices.any(
              (d) =>
                  lanSharingRuntime.trustService.connectionFor(d.deviceId).state ==
                  LanPeerConnectionState.connected,
            ));

    if (shouldTryLan) {
      final String? rawRefPath = fishAudioSetting.referenceAudioPath.value?.trim();
      final String? refPath = fishAudioSetting.resolveReferenceAudioPath(rawRefPath);
      List<Map<String, dynamic>>? references;
      if (refPath != null && refPath.isNotEmpty) {
        final File refFile = File(refPath);
        if (await refFile.exists()) {
          fishAudioSetting.referenceAudioMissing.value = false;
          final List<int> refBytes = await refFile.readAsBytes();
          references = <Map<String, dynamic>>[
            <String, dynamic>{
              'audio': base64Encode(refBytes),
              'text': fishAudioSetting.referenceAudioText.value,
              'fileName': p.basename(refPath),
            },
          ];
        } else {
          fishAudioSetting.referenceAudioMissing.value = true;
          log.warning(
            'TTS reference audio file is inaccessible or missing: $refPath '
            '(re-select audio file in Voice Settings)',
          );
        }
      } else {
        fishAudioSetting.referenceAudioMissing.value = false;
      }
      final Map<String, dynamic> params = <String, dynamic>{
        'text': text,
        if (fishAudioSetting.selectedModelId.value?.isNotEmpty == true)
          'modelId': fishAudioSetting.selectedModelId.value,
        'emotionStyle': fishAudioSetting.emotionStyle.value.name,
        'toneMode': fishAudioSetting.toneMode.value.name,
        if (fishAudioSetting.customToneInstruct.value.isNotEmpty)
          'customToneInstruct': fishAudioSetting.customToneInstruct.value,
        'temperature': fishAudioSetting.temperature.value,
        'topP': fishAudioSetting.topP.value,
        'repetitionPenalty': fishAudioSetting.repetitionPenalty.value,
        if (fishAudioSetting.seed.value != null)
          'seed': fishAudioSetting.seed.value,
        if (fishAudioSetting.referenceAudioText.value.isNotEmpty)
          'referenceText': fishAudioSetting.referenceAudioText.value,
        if (references != null) 'references': references,
      };
      token.throwIfCancelled();
      final List<int>? remoteBytes = await token.guard(
        lanSharingRuntime.trustService.requestRemoteTts(params: params),
      );
      if (remoteBytes != null && remoteBytes.isNotEmpty) {
        return remoteBytes;
      }
      if (isMobile) {
        throw StateError('请确认已连接局域网 Mac 主机且主机已启动新版本并安装 Fish Audio 模型');
      }
    }

    return synthesizeAudioBytes(text: text, cancelToken: token);
  }

  /// Host-side cached synthesis used by LAN remote TTS requests so mobile
  /// clients keep zero WAV files locally while repeat requests hit host disk.
  Future<List<int>> synthesizeAudioBytesCached({
    required String text,
    String? modelIdOverride,
    List<Map<String, dynamic>>? referencesOverride,
    String? referenceAudioPathOverride,
    String? referenceAudioTextOverride,
    double? temperatureOverride,
    double? topPOverride,
    double? repetitionPenaltyOverride,
    int? seedOverride,
    String? emotionStyleOverride,
    String? toneModeOverride,
    String? customToneInstructOverride,
    bool forceRegenerate = false,
    FishAudioCancelToken? cancelToken,
  }) async {
    final String? refHash =
        referencesOverride != null && referencesOverride.isNotEmpty
            ? sha256
                .convert(
                  utf8.encode(referencesOverride.first['audio']?.toString() ?? ''),
                )
                .toString()
            : referenceAudioPathOverride;
    final String cacheKey = _buildCacheKey(
      text,
      modelId: modelIdOverride,
      emotionStyle: emotionStyleOverride,
      toneMode: toneModeOverride,
      customToneInstruct: customToneInstructOverride,
      refText: referenceAudioTextOverride,
      temperature: temperatureOverride,
      topP: topPOverride,
      repetitionPenalty: repetitionPenaltyOverride,
      seed: seedOverride,
      refHash: refHash,
    );
    final bool canCache =
        fishAudioSetting.enableAudioCache.value &&
        !lanSharingRuntime.isMobileZeroStorageActive;
    File? cached;
    if (canCache) {
      await _cacheDirectory.create(recursive: true);
      cached = File(p.join(_cacheDirectory.path, '$cacheKey.wav'));
      if (!forceRegenerate &&
          await cached.exists() &&
          await cached.length() > 44) {
        await _touch(cached);
        return cached.readAsBytes();
      }
    }
    final List<int> bytes = await synthesizeAudioBytes(
      text: text,
      modelIdOverride: modelIdOverride,
      referencesOverride: referencesOverride,
      referenceAudioPathOverride: referenceAudioPathOverride,
      referenceAudioTextOverride: referenceAudioTextOverride,
      temperatureOverride: temperatureOverride,
      topPOverride: topPOverride,
      repetitionPenaltyOverride: repetitionPenaltyOverride,
      seedOverride: seedOverride,
      emotionStyleOverride: emotionStyleOverride,
      toneModeOverride: toneModeOverride,
      customToneInstructOverride: customToneInstructOverride,
      cancelToken: cancelToken,
    );
    if (cached != null && bytes.length > 44) {
      try {
        await _writeCacheFile(cached, bytes);
        await trimCache(keep: cached.path);
      } on Object {
        // Best-effort host WAV caching.
      }
    }
    return bytes;
  }

  static final RegExp _markupPattern = RegExp(
    r'<think>[\s\S]*?</think>|<thinking>[\s\S]*?</thinking>|<\|[^|>]*\|>|\[[a-zA-Z][a-zA-Z0-9\s,_-]{1,40}\]',
    caseSensitive: false,
  );

  /// Kana means Japanese, Hangul Korean, other Han Chinese, else English.
  static String detectSpeechLanguage(String text) {
    if (RegExp(r'[\u3041-\u3096\u30a1-\u30fa\uff66-\uff9f]').hasMatch(text)) {
      return 'ja';
    }
    if (RegExp(r'[\u1100-\u11ff\u3130-\u318f\uac00-\ud7a3]').hasMatch(text)) {
      return 'ko';
    }
    if (RegExp(r'[\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff]').hasMatch(text)) {
      return 'zh';
    }
    return 'en';
  }

  /// Infers a safe audio file extension from [fileName] or magic bytes so
  /// mlx_audio/ffmpeg decode MP3/M4A/OGG/FLAC reference clips properly.
  static String _inferAudioExtension(List<int> bytes, {String? fileName}) {
    const Set<String> allowed = <String>{
      '.wav',
      '.mp3',
      '.m4a',
      '.ogg',
      '.flac',
      '.aac',
    };
    if (fileName != null && fileName.isNotEmpty) {
      final String ext = p.extension(fileName).toLowerCase();
      if (allowed.contains(ext)) {
        return ext;
      }
    }
    if (bytes.length >= 12) {
      if (bytes[0] == 0x52 &&
          bytes[1] == 0x49 &&
          bytes[2] == 0x46 &&
          bytes[3] == 0x46) {
        return '.wav';
      }
      if (bytes[0] == 0x49 && bytes[1] == 0x44 && bytes[2] == 0x33) {
        return '.mp3';
      }
      if (bytes[0] == 0xFF && (bytes[1] & 0xE0) == 0xE0) {
        return '.mp3';
      }
      if (bytes[4] == 0x66 &&
          bytes[5] == 0x74 &&
          bytes[6] == 0x79 &&
          bytes[7] == 0x70) {
        return '.m4a';
      }
      if (bytes[0] == 0x4F &&
          bytes[1] == 0x67 &&
          bytes[2] == 0x67 &&
          bytes[3] == 0x53) {
        return '.ogg';
      }
      if (bytes[0] == 0x66 &&
          bytes[1] == 0x4C &&
          bytes[2] == 0x61 &&
          bytes[3] == 0x43) {
        return '.flac';
      }
    }
    return '.wav';
  }

  /// `/v1/audio/speech` body for Ming 3.0 TTS, for mlx_audio.server or
  /// audiocpp_server. [referenceAudio] is a path on the server host (mlx-audio
  /// also accepts base64); without it a built-in voice is used.
  @visibleForTesting
  static Map<String, dynamic> buildMingRequestBody({
    required FishAudioRuntimeKind runtimeKind,
    required String model,
    required String text,
    String? referenceAudio,
    String referenceText = '',
    int? seed,
  }) {
    final String input = text.replaceAll(_markupPattern, '').trim();
    final String language = detectSpeechLanguage(input);
    final bool clone = referenceAudio != null && referenceAudio.isNotEmpty;
    if (runtimeKind == FishAudioRuntimeKind.audioCpp) {
      return <String, dynamic>{
        'model': 'ming-tts',
        'input': input,
        'language': language,
        'response_format': 'wav',
        // Built-in voices belong to the `ip` template.
        if (!clone)
          'options': <String, dynamic>{
            'template_name': 'ip',
            'voice_id': 'US_Emma',
          },
        if (clone) 'voice_ref': referenceAudio,
        if (clone && referenceText.isNotEmpty) 'reference_text': referenceText,
      };
    }
    return <String, dynamic>{
      'model': model,
      'input': input,
      if (language != 'zh' && language != 'en') 'lang_code': language,
      'temperature': 0.0,
      'response_format': 'wav',
      'stream': false,
      if (seed != null) 'seed': seed,
      if (!clone) 'voice': language == 'en' ? 'US_Emma' : '灵小柔',
      if (clone) 'ref_audio': referenceAudio,
      // mlx_audio's bailingmm checks `ref_audio is not None and ref_text is not None`,
      // so omitting ref_text silently disables voice cloning.
      if (clone) 'ref_text': referenceText,
    };
  }

  Future<List<int>> synthesizeAudioBytes({
    required String text,
    String? modelIdOverride,
    List<Map<String, dynamic>>? referencesOverride,
    String? referenceAudioPathOverride,
    String? referenceAudioTextOverride,
    double? temperatureOverride,
    double? topPOverride,
    double? repetitionPenaltyOverride,
    int? seedOverride,
    String? emotionStyleOverride,
    String? toneModeOverride,
    String? customToneInstructOverride,
    FishAudioLlmProsodyAnnotator? llmAnnotator,
    FishAudioCancelToken? cancelToken,
  }) async {
    final String base =
        fishAudioSetting.endpointUrl.value.replaceAll(RegExp(r'/+$'), '');
    final String? rawOverride = modelIdOverride?.trim();
    final String? modelId =
        (rawOverride != null && rawOverride.isNotEmpty)
            ? rawOverride
            : await _resolveLocalInstalledModelId();
    String? modelPathOrId = modelId;
    if (modelId != null && modelId.isNotEmpty) {
      try {
        final Directory localDir = Directory(
          p.join(pathService.jhFishAudioModelDir.path, modelId),
        );
        if (await localDir.exists()) {
          modelPathOrId = localDir.path;
        }
      } on Object {
        // Ignore if pathService isn't initialized in headless tests.
      }
    }
    final String refText =
        referenceAudioTextOverride ?? fishAudioSetting.referenceAudioText.value;
    // The setting stores a path relative to the data directory.
    String? refPath = fishAudioSetting.resolveReferenceAudioPath(
      referenceAudioPathOverride,
    );
    File? tempRefFile;
    List<Map<String, dynamic>>? references = referencesOverride;
    try {
      // Prefer a LAN peer's uploaded reference audio over the host's local setting.
      if (referencesOverride != null && referencesOverride.isNotEmpty) {
        final String? encodedRef = referencesOverride.first['audio']?.toString();
        if (encodedRef != null && encodedRef.isNotEmpty) {
          try {
            final List<int> refBytes = base64Decode(encodedRef);
            if (refBytes.isNotEmpty) {
              final String ext = _inferAudioExtension(
                refBytes,
                fileName: referencesOverride.first['fileName']?.toString(),
              );
              await pathService.tempDir.create(recursive: true);
              tempRefFile = File(
                p.join(
                  pathService.tempDir.path,
                  'fish_ref_${DateTime.now().microsecondsSinceEpoch}$ext',
                ),
              );
              await tempRefFile.writeAsBytes(refBytes, flush: true);
              refPath = tempRefFile.path;
            }
          } on Object catch (error) {
            log.warning('Failed to materialize LAN reference audio: $error');
          }
        }
      }
      if (references == null && refPath != null && refPath.isNotEmpty) {
        final File refFile = File(refPath);
        if (await refFile.exists()) {
          final List<int> refBytes = await refFile.readAsBytes();
          references = <Map<String, dynamic>>[
            <String, dynamic>{'audio': base64Encode(refBytes), 'text': refText},
          ];
        }
      }
      final double temperature =
          temperatureOverride ?? fishAudioSetting.temperature.value;
      final double topP = topPOverride ?? fishAudioSetting.topP.value;
      final double repetitionPenalty =
          repetitionPenaltyOverride ?? fishAudioSetting.repetitionPenalty.value;
      final int? seed = seedOverride ?? fishAudioSetting.seed.value;
      final String emotionStyle =
          emotionStyleOverride ?? fishAudioSetting.emotionStyle.value.name;
      final FishAudioEmotionStyle resolvedEmotion =
          FishAudioEmotionStyle.values.firstWhere(
            (FishAudioEmotionStyle v) => v.name == emotionStyle,
            orElse: () => FishAudioEmotionStyle.natural,
          );
      final String rawToneMode =
          toneModeOverride ?? fishAudioSetting.toneMode.value.name;
      final FishAudioToneMode resolvedToneMode =
          FishAudioToneMode.values.firstWhere(
            (FishAudioToneMode v) => v.name == rawToneMode,
            orElse: () => FishAudioToneMode.adaptive,
          );
      final String customToneInstruct =
          customToneInstructOverride ??
          fishAudioSetting.customToneInstruct.value;
      final bool isS2Pro =
          modelId == null || !modelId.toLowerCase().contains('drama-3');
      final Uri? baseUri = Uri.tryParse(base);
      final bool isLocalEndpoint =
          baseUri != null &&
          (baseUri.host == '127.0.0.1' || baseUri.host == 'localhost');
      final FishAudioModelDescriptor? descriptor =
          modelId == null ? null : FishAudioModelCatalog.find(modelId);
      final bool isMing = descriptor?.generation == FishAudioGeneration.ming3;
      // Ming takes neither Fish emotion tags nor drama markup.
      final AdaptiveProsodyPlan? prosody =
          isMing
              ? null
              : await FishAudioAdaptiveProsody.build(
                text: text,
                toneMode: resolvedToneMode,
                emotionStyle: resolvedEmotion,
                customInstruct: customToneInstruct,
                baseTemperature: temperature,
                isS2Pro: isS2Pro,
                llmAnnotator: llmAnnotator,
              );

      String? mingReference;
      if (isMing && refPath != null && refPath.isNotEmpty) {
        if (await File(refPath).exists()) {
          if (isLocalEndpoint) {
            mingReference = p.absolute(refPath);
          } else if (descriptor!.runtimeKind == FishAudioRuntimeKind.mlxAudio) {
            mingReference = base64Encode(await File(refPath).readAsBytes());
          }
          if (mingReference != null && refText.trim().isEmpty) {
            log.warning(
              'Ming 3.0 TTS reference audio provided without referenceAudioText; '
              'voice cloning quality may degrade.',
            );
          }
        }
      }

      final Map<String, dynamic> body = isMing
          ? buildMingRequestBody(
            runtimeKind: descriptor!.runtimeKind,
            model: modelPathOrId!,
            text: text,
            referenceAudio: mingReference,
            referenceText: refText,
            seed: seed,
          )
          : <String, dynamic>{
        'text': prosody!.annotatedText,
        'input': prosody.annotatedText,
        if (prosody.instruct != null && prosody.instruct!.isNotEmpty)
          'instruct': prosody.instruct,
        if (modelPathOrId != null && modelPathOrId.isNotEmpty)
          'model': modelPathOrId,
        'format': 'wav',
        'response_format': 'wav',
        'stream': false,
        'streaming': fishAudioSetting.enableStreaming.value,
        'emotion_style': emotionStyle,
        'temperature': prosody.effectiveTemperature,
        'top_p': topP,
        'repetition_penalty': repetitionPenalty,
        if (seed != null) 'seed': seed,
        if (refPath != null && refPath.isNotEmpty) 'reference_audio': refPath,
        if (refPath != null && refPath.isNotEmpty) 'ref_audio': refPath,
        if (refText.isNotEmpty) 'reference_text': refText,
        if (refText.isNotEmpty) 'ref_text': refText,
        if (references != null) 'references': references,
      };

      Object? lastErr;
      for (int attempt = 0; attempt < 2; attempt++) {
        final HttpClient client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 10);
        cancelToken?.attach(client);
        try {
          for (final String route in <String>[
            if (!isMing) '/v1/tts',
            '/v1/audio/speech',
          ]) {
            try {
              final Uri uri = Uri.parse('$base$route');
              final HttpClientRequest request = await client.postUrl(uri);
              request.headers.contentType = ContentType.json;
              if (modelId != null && route == '/v1/tts') {
                request.headers.set('model', modelId);
              }
              final Map<String, dynamic> requestBody =
                  route == '/v1/audio/speech' && !isMing
                      ? (Map<String, dynamic>.from(body)
                        ..remove('references')
                        ..remove('streaming')
                        ..remove('format'))
                      : body;
              request.add(utf8.encode(jsonEncode(requestBody)));
              final HttpClientResponse response = await request.close().timeout(
                const Duration(seconds: 150),
              );
              if (response.statusCode >= 200 && response.statusCode < 300) {
                final BytesBuilder builder = BytesBuilder(copy: false);
                await for (final List<int> chunk in response.timeout(
                  const Duration(seconds: 60),
                )) {
                  builder.add(chunk);
                }
                final List<int> bytes = builder.takeBytes();
                if (bytes.isEmpty) {
                  throw StateError('Empty audio response from $uri');
                }
                return bytes;
              }
              await response.drain<void>().timeout(const Duration(seconds: 60));
              lastErr = StateError('HTTP ${response.statusCode} from $uri');
              // Only "this route does not take the request" tries the next one.
              if (!const <int>{
                400,
                404,
                405,
                422,
                501,
              }.contains(response.statusCode)) {
                break;
              }
            } on Object catch (error) {
              cancelToken?.throwIfCancelled();
              lastErr = error;
              // A timeout or broken connection must not repeat the synthesis.
              break;
            }
          }
        } finally {
          cancelToken?.detach(client);
          client.close(force: true);
        }
        // Auto-start only when nothing answered the connection.
        if (attempt == 0 &&
            lastErr is SocketException &&
            !Platform.isIOS &&
            !Platform.isAndroid &&
            isLocalEndpoint &&
            modelId != null &&
            modelId.isNotEmpty) {
          final Future<bool> start = _startLocalServerOnce(
            modelId: modelId,
            port: baseUri.hasPort ? baseUri.port : 8080,
          );
          final bool started =
              await (cancelToken == null ? start : cancelToken.guard(start));
          if (started) {
            continue;
          }
        }
        break;
      }
      if (isLocalEndpoint &&
          lastErr is SocketException &&
          descriptor != null &&
          await _isRuntimeMissing(descriptor)) {
        throw StateError('语音运行环境还没有安装，请在语音设置里点“安装运行环境”。');
      }
      throw StateError('Fish Audio 服务未启动或不可用: $lastErr');
    } finally {
      if (tempRefFile != null) {
        try {
          if (await tempRefFile.exists()) {
            await tempRefFile.delete();
          }
        } on Object {
          // Best-effort temp cleanup.
        }
      }
    }
  }

  /// Only ever holds a server process started by this app.
  Process? _localServerProcess;
  Future<bool>? _localServerStart;
  final List<Worker> _serverSettingWorkers = <Worker>[];
  AppLifecycleListener? _exitListener;

  void stopLocalServer() {
    final Process? proc = _localServerProcess;
    _localServerProcess = null;
    for (final Worker worker in _serverSettingWorkers) {
      worker.dispose();
    }
    _serverSettingWorkers.clear();
    _exitListener?.dispose();
    _exitListener = null;
    if (proc != null) {
      try {
        proc.kill();
      } on Object {
        // Ignore already-exited server process.
      }
    }
  }

  /// Takes ownership of a server this app started: it is stopped when its
  /// settings change or the app exits.
  @visibleForTesting
  void trackLocalServer(Process process) {
    stopLocalServer();
    _localServerProcess = process;
    _serverSettingWorkers.addAll(<Worker>[
      ever(fishAudioSetting.endpointUrl, (_) => stopLocalServer()),
      ever(fishAudioSetting.selectedModelId, (_) => stopLocalServer()),
      ever(fishAudioSetting.enabled, (bool enabled) {
        if (!enabled) {
          stopLocalServer();
        }
      }),
    ]);
    try {
      _exitListener = AppLifecycleListener(
        onExitRequested: () async {
          stopLocalServer();
          return AppExitResponse.exit;
        },
        onDetach: stopLocalServer,
      );
    } on Object {
      // No widgets binding (headless tests).
    }
    unawaited(
      process.exitCode.then((_) {
        if (identical(_localServerProcess, process)) {
          _localServerProcess = null;
        }
      }),
    );
  }

  Future<bool> _isRuntimeMissing(FishAudioModelDescriptor model) async {
    try {
      final VoiceRuntimeInstaller runtime =
          FishAudioModelStore.instance.runtime;
      return runtime.canInstall(model.runtimeKind) &&
          await runtime.executableFor(model.runtimeKind) == null;
    } on Object {
      return false;
    }
  }

  /// Concurrent requests share one startup attempt.
  Future<bool> _startLocalServerOnce({
    required String modelId,
    required int port,
  }) {
    return _localServerStart ??= _tryStartLocalServer(
      modelId: modelId,
      port: port,
    ).whenComplete(() => _localServerStart = null);
  }

  Future<bool> _tryStartLocalServer({
    required String modelId,
    required int port,
  }) async {
    if (_localServerProcess != null) {
      return false;
    }
    final FishAudioModelDescriptor? model = FishAudioModelCatalog.find(modelId);
    if (model == null) {
      return false;
    }
    final FishAudioModelStore store = FishAudioModelStore.instance;
    try {
      final Directory modelDir = store.modelDirectory(modelId);
      if (!await modelDir.exists()) {
        return false;
      }
      if (model.runtimeKind == FishAudioRuntimeKind.audioCpp) {
        // The port may have changed since the model was downloaded.
        await store.writeRuntimeConfig(
          model,
          endpointUrl: fishAudioSetting.endpointUrl.value,
        );
      }
      final VoiceRuntimeLaunch? launch = await store.runtime.launchFor(
        model.runtimeKind,
        port: port,
        configPath: p.join(
          modelDir.path,
          FishAudioModelStore.audioCppConfigFileName,
        ),
      );
      if (launch == null) {
        return false;
      }
      log.info('Starting the local voice server for $modelId on port $port...');
      final Process proc = await Process.start(
        launch.executable,
        launch.arguments,
        workingDirectory: launch.workingDirectory ?? modelDir.path,
        environment: launch.environment,
      );
      trackLocalServer(proc);
      unawaited(proc.stdout.drain<void>());
      proc.stderr.transform(const Utf8Decoder(allowMalformed: true)).listen((String chunk) {
        final String trimmed = chunk.trim();
        if (trimmed.isNotEmpty) {
          log.debug('voice server: $trimmed');
        }
      });
      // The first start after an installation compiles all Python modules.
      final DateTime deadline = DateTime.now().add(const Duration(seconds: 60));
      while (DateTime.now().isBefore(deadline) && _localServerProcess != null) {
        final HttpClient probe = HttpClient();
        probe.connectionTimeout = const Duration(seconds: 1);
        try {
          final HttpClientRequest req = await probe.getUrl(
            Uri.parse('http://127.0.0.1:$port/v1/models'),
          );
          final HttpClientResponse res = await req.close().timeout(
            const Duration(seconds: 2),
          );
          await res.drain<void>();
          if (res.statusCode == 200) {
            return true;
          }
        } on Object {
          // Server not ready yet.
        } finally {
          probe.close(force: true);
        }
        await Future<void>.delayed(const Duration(milliseconds: 400));
      }
      return false;
    } on Object catch (error) {
      log.warning('Failed to auto-start the local voice server: $error');
      return false;
    }
  }
}

class _PrefetchJob {
  _PrefetchJob(this.key);

  final String key;
  final FishAudioCancelToken token = FishAudioCancelToken();
  bool started = false;
  late final Future<void> done;
}
