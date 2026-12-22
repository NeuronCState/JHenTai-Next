import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:get/get.dart';
import 'package:path/path.dart' as p;

import '../model/lan_device_trust.dart';
import '../setting/advanced_setting.dart';
import '../setting/fish_audio_setting.dart';
import '../utils/toast_util.dart';
import 'engine/fish_audio_model_catalog.dart';
import 'fish_audio_adaptive_prosody.dart';
import 'lan_sharing_runtime.dart';
import 'log.dart';
import 'path_service.dart';

enum FishAudioSpeechState { idle, synthesizing, playing, error }

/// Zero-new-dependency Fish Audio 3/2 synthesis, caching, and playback service.
///
/// Calls the configured local/LAN HTTP endpoint (`/v1/tts` with fallback to
/// OpenAI-compatible `/v1/audio/speech`), caches generated WAV audio under
/// `tempDir/fish_audio_cache`, and plays audio via `afplay` on macOS.
FishAudioSpeechService fishAudioSpeechService = FishAudioSpeechService();

class FishAudioSpeechService extends GetxController {
  static const String speechStateId = 'fish_audio_speech_state';

  FishAudioSpeechState status = FishAudioSpeechState.idle;
  int? activePageIndex;
  String? lastError;

  Process? _activeProcess;
  HttpClient? _activeClient;
  int _generation = 0;

  bool get isSynthesizing => status == FishAudioSpeechState.synthesizing;

  bool get isPlaying => status == FishAudioSpeechState.playing;

  bool get isBusy => isSynthesizing || isPlaying;

  Directory get _cacheDirectory =>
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

  Future<void> speakText({
    required int pageIndex,
    required String text,
    bool forceRegenerate = false,
  }) async {
    final String cleaned = cleanTextForSpeech(
      text,
      skipOnomatopoeia: fishAudioSetting.skipOnomatopoeia.value,
    );
    if (cleaned.isEmpty) {
      toast('readerVoiceNoText'.tr);
      return;
    }

    await stop();
    final int token = ++_generation;
    activePageIndex = pageIndex;
    lastError = null;
    status = FishAudioSpeechState.synthesizing;
    update(<Object>[speechStateId]);

    try {
      final File audioFile = await _resolveOrSynthesize(
        cleaned,
        forceRegenerate: forceRegenerate,
      );
      if (token != _generation) {
        return;
      }
      await _playAudioFile(audioFile, token: token);
    } on Object catch (error, stack) {
      if (token != _generation) {
        return;
      }
      log.warning('Fish Audio synthesis/playback failed: $error');
      log.trace(stack);
      lastError = error.toString();
      status = FishAudioSpeechState.error;
      update(<Object>[speechStateId]);
      toast('readerVoiceSynthesizeFailed'.tr);
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
    }
  }

  Future<void> stop() async {
    _generation++;
    _activeClient?.close(force: true);
    _activeClient = null;
    final Process? proc = _activeProcess;
    _activeProcess = null;
    if (proc != null) {
      try {
        proc.kill();
      } on Object {
        // Ignore already-exited processes.
      }
    }
    if (status != FishAudioSpeechState.idle || activePageIndex != null) {
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
    }
  }

  Future<int> clearCache() async {
    final Directory dir = _cacheDirectory;
    if (!await dir.exists()) {
      return 0;
    }
    int deleted = 0;
    await for (final FileSystemEntity entity in dir.list()) {
      if (entity is File) {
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
    activePageIndex = pageIndex;
    lastError = null;
    status = FishAudioSpeechState.synthesizing;
    update(<Object>[speechStateId]);
    try {
      final List<int> bytes = await _requestTtsAudio(cleaned);
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
      return bytes;
    } on Object catch (error) {
      lastError = error.toString();
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
      rethrow;
    }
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
    activePageIndex = pageIndex;
    lastError = null;
    status = FishAudioSpeechState.synthesizing;
    update(<Object>[speechStateId]);
    try {
      final File file = await _resolveOrSynthesize(
        cleaned,
        forceRegenerate: forceRegenerate,
      );
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
      return file;
    } on Object catch (error) {
      lastError = error.toString();
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
      rethrow;
    }
  }

  Future<File> _resolveOrSynthesize(
    String text, {
    required bool forceRegenerate,
  }) async {
    await _cacheDirectory.create(recursive: true);
    final String cacheKey = _buildCacheKey(text);
    final File cached = File(p.join(_cacheDirectory.path, '$cacheKey.wav'));
    if (fishAudioSetting.enableAudioCache.value &&
        !forceRegenerate &&
        await cached.exists() &&
        await cached.length() > 44) {
      return cached;
    }

    final List<int> audioBytes = await _requestTtsAudio(text);
    final File temp = File('${cached.path}.tmp');
    await temp.writeAsBytes(audioBytes, flush: true);
    if (await cached.exists()) {
      await cached.delete();
    }
    return temp.rename(cached.path);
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

  Future<List<int>> _requestTtsAudio(String text) async {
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
      final String? refPath = fishAudioSetting.referenceAudioPath.value?.trim();
      List<Map<String, dynamic>>? references;
      if (refPath != null && refPath.isNotEmpty) {
        final File refFile = File(refPath);
        if (await refFile.exists()) {
          final List<int> refBytes = await refFile.readAsBytes();
          references = <Map<String, dynamic>>[
            <String, dynamic>{
              'audio': base64Encode(refBytes),
              'text': fishAudioSetting.referenceAudioText.value,
            },
          ];
        }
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
      final List<int>? remoteBytes = await lanSharingRuntime.trustService
          .requestRemoteTts(params: params);
      if (remoteBytes != null && remoteBytes.isNotEmpty) {
        return remoteBytes;
      }
      if (isMobile) {
        throw StateError('请确认已连接局域网 Mac 主机且主机已启动新版本并安装 Fish Audio 模型');
      }
    }

    return synthesizeAudioBytes(text: text);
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
    );
    if (cached != null && bytes.length > 44) {
      try {
        final File temp = File('${cached.path}.tmp');
        await temp.writeAsBytes(bytes, flush: true);
        if (await cached.exists()) {
          await cached.delete();
        }
        await temp.rename(cached.path);
      } on Object {
        // Best-effort host WAV caching.
      }
    }
    return bytes;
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
    String? refPath =
        (referenceAudioPathOverride ??
                fishAudioSetting.referenceAudioPath.value)
            ?.trim();
    File? tempRefFile;
    List<Map<String, dynamic>>? references = referencesOverride;
    try {
      if ((refPath == null ||
              refPath.isEmpty ||
              !await File(refPath).exists()) &&
          references != null &&
          references.isNotEmpty) {
        final String? encodedRef = references.first['audio']?.toString();
        if (encodedRef != null && encodedRef.isNotEmpty) {
          try {
            final List<int> refBytes = base64Decode(encodedRef);
            if (refBytes.isNotEmpty) {
              await pathService.tempDir.create(recursive: true);
              tempRefFile = File(
                p.join(
                  pathService.tempDir.path,
                  'fish_ref_${DateTime.now().microsecondsSinceEpoch}.wav',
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
      final AdaptiveProsodyPlan prosody =
          await FishAudioAdaptiveProsody.build(
            text: text,
            toneMode: resolvedToneMode,
            emotionStyle: resolvedEmotion,
            customInstruct: customToneInstruct,
            baseTemperature: temperature,
            isS2Pro: isS2Pro,
            llmAnnotator: llmAnnotator,
          );

      final Map<String, dynamic> body = <String, dynamic>{
        'text': prosody.annotatedText,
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

      final Uri? baseUri = Uri.tryParse(base);
      final bool isLocalEndpoint =
          baseUri != null &&
          (baseUri.host == '127.0.0.1' || baseUri.host == 'localhost');

      Object? lastErr;
      for (int attempt = 0; attempt < 2; attempt++) {
        final HttpClient client = HttpClient();
        client.connectionTimeout = const Duration(seconds: 10);
        _activeClient = client;
        try {
          for (final String route in const <String>[
            '/v1/tts',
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
                  route == '/v1/audio/speech'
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
                await for (final List<int> chunk in response) {
                  builder.add(chunk);
                }
                final List<int> bytes = builder.takeBytes();
                if (bytes.isEmpty) {
                  throw StateError('Empty audio response from $uri');
                }
                return bytes;
              }
              await response.drain<void>();
              lastErr = StateError('HTTP ${response.statusCode} from $uri');
            } on Object catch (error) {
              lastErr = error;
            }
          }
        } finally {
          if (identical(_activeClient, client)) {
            _activeClient = null;
          }
          client.close(force: true);
        }
        if (attempt == 0 &&
            Platform.isMacOS &&
            isLocalEndpoint &&
            modelId != null &&
            modelId.isNotEmpty) {
          final bool started = await _tryStartLocalMlxServer(
            modelId: modelId,
            port: baseUri.hasPort ? baseUri.port : 8080,
          );
          if (started) {
            continue;
          }
        }
        break;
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

  Process? _localServerProcess;

  void stopLocalServer() {
    final Process? proc = _localServerProcess;
    _localServerProcess = null;
    if (proc != null) {
      try {
        proc.kill();
      } on Object {
        // Ignore already-exited server process.
      }
    }
  }

  Future<bool> _tryStartLocalMlxServer({
    required String modelId,
    required int port,
  }) async {
    if (_localServerProcess != null) {
      return false;
    }
    final String root = pathService.jhFishAudioModelDir.path;
    final File venvPython = File(p.join(root, '.venv', 'bin', 'python'));
    final Directory modelDir = Directory(p.join(root, modelId));
    if (!await venvPython.exists() || !await modelDir.exists()) {
      return false;
    }
    try {
      log.info(
        'Starting local mlx_audio.server for $modelId on port $port...',
      );
      final Process proc = await Process.start(
        venvPython.path,
        <String>[
          '-m',
          'mlx_audio.server',
          '--host',
          '127.0.0.1',
          '--port',
          '$port',
        ],
      );
      _localServerProcess = proc;
      unawaited(proc.stdout.drain<void>());
      proc.stderr.transform(utf8.decoder).listen((String chunk) {
        final String trimmed = chunk.trim();
        if (trimmed.isNotEmpty) {
          log.debug('mlx_audio.server: $trimmed');
        }
      });
      unawaited(
        proc.exitCode.then((_) {
          if (identical(_localServerProcess, proc)) {
            _localServerProcess = null;
          }
        }),
      );
      final DateTime deadline = DateTime.now().add(const Duration(seconds: 25));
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
      log.warning('Failed to auto-start mlx_audio.server: $error');
      return false;
    }
  }

  Future<void> _playAudioFile(File audioFile, {required int token}) async {
    if (!Platform.isMacOS) {
      toast('readerVoicePlaybackUnsupported'.tr);
      status = FishAudioSpeechState.idle;
      activePageIndex = null;
      update(<Object>[speechStateId]);
      return;
    }

    status = FishAudioSpeechState.playing;
    update(<Object>[speechStateId]);

    final String speed = fishAudioSetting.speechSpeed.value.toStringAsFixed(2);
    final String volume =
        fishAudioSetting.speechVolume.value.toStringAsFixed(2);
    final Process process = await Process.start('afplay', <String>[
      '-r',
      speed,
      '-v',
      volume,
      audioFile.path,
    ]);
    _activeProcess = process;
    await process.exitCode;
    if (token != _generation) {
      return;
    }
    _activeProcess = null;
    status = FishAudioSpeechState.idle;
    activePageIndex = null;
    update(<Object>[speechStateId]);
  }
}
