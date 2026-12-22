import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:bonsoir/bonsoir.dart';
import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';
import 'package:extended_image/extended_image.dart'
    show
        extendedImageDiskCacheDirectory,
        ExtendedNetworkImageProvider,
        getExtendedImageDiskCacheDirectory;
import 'package:flutter/foundation.dart' show VoidCallback;
import 'package:get/get.dart' show RxInterface, Worker, everAll;
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:path/path.dart' as path;

import '../model/gallery_image.dart';
import '../model/gallery_image_page_url.dart';
import '../model/gallery_thumbnail.dart';
import '../network/eh_request.dart';
import '../setting/advanced_setting.dart';
import '../setting/download_setting.dart';
import '../setting/eh_setting.dart';
import '../setting/image_translation_setting.dart';
import '../setting/keyboard_shortcut_setting.dart';
import '../setting/mouse_setting.dart';
import '../setting/performance_setting.dart';
import '../setting/preference_setting.dart';
import '../setting/read_setting.dart';
import '../setting/site_setting.dart';
import '../setting/style_setting.dart';
import '../utils/eh_spider_parser.dart';
import '../utils/image_cache_util.dart';
import 'gallery_download/download_path_resolver.dart';
import 'gallery_download/gallery_download_service.dart';
import 'image_inpainting_service.dart';
import 'image_translation_service.dart';
import 'inference_service.dart';
import 'jh_service.dart';
import 'lan_compute_executors.dart';
import 'lan_compute_protocol.dart';
import 'lan_compute_runtime.dart';
import 'lan_device_trust_service.dart';
import 'lan_protocol_v2.dart';
import 'lan_unified_state_service.dart';
import 'log.dart';
import 'path_service.dart';
import '../database/database.dart';
import 'engine/engine_contract.dart';
import 'inference/onnx_model_store.dart';

LanSharingRuntime lanSharingRuntime = LanSharingRuntime(
  registerDefaultComputeExecutors: true,
);

/// Tracks requests that are waiting for a response from an authenticated LAN
/// session. The scheduler is injectable so timeout cleanup can be tested
/// without waiting for wall-clock time.
class LanPendingRequestRegistry<T> {
  final LanTimerScheduler _timerScheduler;
  final Duration _timeout;
  final Map<String, Completer<T>> _pending = {};
  final Map<String, LanScheduledTask> _timers = {};
  final Map<String, T> _timeoutValues = {};

  LanPendingRequestRegistry({
    required LanTimerScheduler timerScheduler,
    required Duration timeout,
  }) : _timerScheduler = timerScheduler,
       _timeout = timeout;

  int get length => _pending.length;

  Future<T> register(
    String id, {
    required T timeoutValue,
    void Function()? onTimeout,
  }) {
    if (_pending.containsKey(id)) {
      throw StateError('Duplicate LAN request id: $id');
    }
    final Completer<T> completer = Completer<T>();
    _pending[id] = completer;
    _timeoutValues[id] = timeoutValue;
    _timers[id] = _timerScheduler.schedule(_timeout, () {
      final Completer<T>? current = _pending.remove(id);
      _timers.remove(id);
      _timeoutValues.remove(id);
      onTimeout?.call();
      if (current != null && !current.isCompleted) {
        current.complete(timeoutValue);
      }
    });
    return completer.future;
  }

  bool complete(String id, T value) {
    final Completer<T>? completer = _pending.remove(id);
    if (completer == null) {
      return false;
    }
    _timers.remove(id)?.cancel();
    _timeoutValues.remove(id);
    if (!completer.isCompleted) {
      completer.complete(value);
    }
    return true;
  }

  /// Extends the deadline of a still-pending request. Used for chunked image
  /// transfers so a slow-but-progressing stream is not killed by a fixed
  /// wall-clock timer.
  void touch(String id) {
    final LanScheduledTask? current = _timers[id];
    if (current == null || !_timeoutValues.containsKey(id)) {
      return;
    }
    final T timeoutValue = _timeoutValues[id] as T;
    current.cancel();
    _timers[id] = _timerScheduler.schedule(_timeout, () {
      final Completer<T>? completer = _pending.remove(id);
      _timers.remove(id);
      _timeoutValues.remove(id);
      if (completer != null && !completer.isCompleted) {
        completer.complete(timeoutValue);
      }
    });
  }

  void completeAll(T value) {
    for (final LanScheduledTask timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _timeoutValues.clear();
    for (final Completer<T> completer in _pending.values) {
      if (!completer.isCompleted) {
        completer.complete(value);
      }
    }
    _pending.clear();
  }
}

class _LanComputeScheduledTaskAdapter implements LanComputeScheduledTask {
  final LanScheduledTask _delegate;

  const _LanComputeScheduledTaskAdapter(this._delegate);

  @override
  void cancel() => _delegate.cancel();
}

class _LanComputeTimerSchedulerAdapter implements LanComputeTimerScheduler {
  final LanTimerScheduler _delegate;

  const _LanComputeTimerSchedulerAdapter(this._delegate);

  @override
  LanComputeScheduledTask schedule(Duration delay, void Function() callback) =>
      _LanComputeScheduledTaskAdapter(_delegate.schedule(delay, callback));
}

class LanSharingRuntime
    with JHLifeCircleBeanErrorCatch
    implements
        JHLifeCircleBean,
        LanPeerPairer,
        LanPeerConnector,
        LanPeerBroadcaster {
  static const String serviceType = '_jhentai-lan._tcp';
  static const int protocolVersion = LanProtocolV2.version;
  static const int _maxRequestBytes = 64 * 1024;

  final LanDeviceTrustService trustService;
  final bool useServiceDiscovery;
  final InternetAddress bindAddress;
  final Random _secureRandom;
  final LanTimerScheduler _timerScheduler;
  final List<LanComputeExecutor> _computeExecutors;
  final bool _registerDefaultComputeExecutors;
  final LanComputeArtifactStore _computeArtifacts;
  final Set<Future<void> Function()> _activeComputeAdvertisers =
      <Future<void> Function()>{};
  final Set<LanComputeHostRuntime> _activeComputeRuntimes =
      <LanComputeHostRuntime>{};

  Future<List<Map<String, dynamic>>> Function()? remoteModelListHandler;
  Future<bool> Function(String id, String area)? remoteModelDownloadHandler;
  Future<bool> Function(String id, String? area)? remoteModelDeleteHandler;
  Future<bool> Function(String id, String area)? remoteModelSelectHandler;
  Future<List<int>?> Function(Map<String, dynamic> params)?
  remoteTtsSynthesizeHandler;
  Future<List<int>?> Function(Map<String, dynamic> params)?
  remoteSuperResolveHandler;
  void Function(String deviceId, String requestId)?
  remoteSuperResolveCancelHandler;
  void Function(String deviceId)? onPeerSessionClosed;
  Future<({List<int> bytes, bool embedded})?> Function(
    Map<String, dynamic> params,
  )?
  remoteInpaintEmbedHandler;
  bool? _mobileZeroStorageOverride;
  bool lastRemoteOcrTimedOut = false;

  bool get isMobilePlatform => Platform.isIOS || Platform.isAndroid;

  /// True when this mobile client is connected to a LAN host so all images,
  /// downloads, translation caches, TTS WAV caches, and AI models live on the
  /// host rather than mobile flash storage.
  bool get isMobileZeroStorageActive {
    final bool? override = _mobileZeroStorageOverride;
    if (override != null) {
      return override;
    }
    if (!isMobilePlatform ||
        advancedSetting.lanServerMode.value ||
        !advancedSetting.enableLanSharing.value) {
      return false;
    }
    return trustService.connectedOffloadPeer(
          permissions: const {
            LanSharePermission.imageCache,
            LanSharePermission.downloads,
          },
        ) !=
        null;
  }

  void setMobileZeroStorageForTesting(bool? value) {
    _mobileZeroStorageOverride = value;
  }

  /// Purges local image, reader SR, translation, inpainting, and TTS caches on
  /// mobile once connected to a LAN host.
  Future<void> purgeMobileLocalImageAndAiCaches() async {
    if (!isMobilePlatform && _mobileZeroStorageOverride != true) {
      return;
    }
    final List<Directory> dirs = <Directory>[
      Directory(path.join(pathService.tempDir.path, PathService.smartCacheFolderName)),
      _transientReaderDirectory,
      Directory(path.join(pathService.tempDir.path, 'reader-super-resolution')),
      Directory(path.join(pathService.tempDir.path, 'fish_audio_cache')),
      Directory(path.join(pathService.jhOcrModelDir.path, 'cache')),
    ];
    for (final Directory dir in dirs) {
      try {
        if (await dir.exists()) {
          await for (final FileSystemEntity entity in dir.list()) {
            try {
              await entity.delete(recursive: true);
            } on Object {
              // Best-effort cleanup of individual cache files.
            }
          }
        }
      } on Object {
        // Ignore uninitialized directories in tests.
      }
    }
    try {
      await imageInpaintingService.clearCache();
    } on Object {
      // Ignore uninitialized service in tests.
    }
  }

  /// Snapshot of all currently running or queued compute tasks served across
  /// active authenticated LAN client sessions.
  List<LanComputeHostTaskSnapshot> get activeComputeTasks {
    final List<LanComputeHostTaskSnapshot> tasks = <LanComputeHostTaskSnapshot>[];
    for (final LanComputeHostRuntime runtime in _activeComputeRuntimes) {
      tasks.addAll(runtime.taskSnapshots);
    }
    tasks.sort((a, b) => a.startedAt.compareTo(b.startedAt));
    return tasks;
  }
  final List<Worker> _computeSettingsWorkers = <Worker>[];
  Future<void> _lifecycleTail = Future<void>.value();
  final String _computeExecutorId;
  final String? _imageCacheDirectoryOverride;
  final bool _persistImagePageManifest;
  final Future<LanSharedImage?> Function(String imagePageHref)?
  _imageCacheResolverOverride;

  /// Test hook that replaces the downloaded-gallery lookup.
  final Future<LanSharedImage?> Function(String galleryUrl, int pageIndex)?
  _downloadResolverOverride;

  /// Test hook that replaces the host's downloaded-gallery catalog.
  final List<LanSharedGallerySummary> Function()? _galleryListOverride;

  /// Test hook that replaces the host's cached translation-result lookup.
  final Future<LanSharedTranslationResult?> Function(
    String sourceHash,
    String? persistentKey,
    String? targetLanguage,
  )?
  _translationResultResolverOverride;
  static const Duration pendingRequestTimeout = Duration(seconds: 3);
  static const Duration uploadRequestTimeout = Duration(seconds: 30);
  final Map<String, GalleryImage> _imagePageManifest = {};
  Future<void> _manifestWrite = Future<void>.value();
  final LanTaskQueue _imageTasks = LanTaskQueue(maxConcurrent: 2);

  HttpServer? _server;
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _discoverySubscription;
  Timer? _reconnectKeepaliveTimer;
  bool _started = false;

  LanSharingRuntime({
    LanDeviceTrustService? trustService,
    this.useServiceDiscovery = true,
    InternetAddress? bindAddress,
    Random? secureRandom,
    LanTimerScheduler? timerScheduler,
    Iterable<LanComputeExecutor> computeExecutors =
        const <LanComputeExecutor>[],
    LanComputeArtifactStore? computeArtifacts,
    bool registerDefaultComputeExecutors = false,
    String computeExecutorId = 'lan-compute-runtime',
    Future<LanSharedImage?> Function(String imagePageHref)? imageCacheResolver,
    Future<LanSharedImage?> Function(String galleryUrl, int pageIndex)?
    downloadResolver,
    List<LanSharedGallerySummary> Function()? galleryListOverride,
    Future<LanSharedTranslationResult?> Function(
      String sourceHash,
      String? persistentKey,
      String? targetLanguage,
    )?
    translationResultResolver,
    String? imageCacheDirectory,
  }) : trustService = trustService ?? lanDeviceTrustService,
       bindAddress = bindAddress ?? InternetAddress.anyIPv4,
       _secureRandom = secureRandom ?? Random.secure(),
       _timerScheduler = timerScheduler ?? const RealLanTimerScheduler(),
       _computeExecutors = List<LanComputeExecutor>.unmodifiable(
         computeExecutors,
       ),
       _computeArtifacts =
           computeArtifacts ??
           LanComputeArtifactStore(
             maxTotalBytes: 256 * 1024 * 1024,
             maxEntries: 256,
           ),
       _registerDefaultComputeExecutors = registerDefaultComputeExecutors,
       _computeExecutorId = computeExecutorId,
       _imageCacheDirectoryOverride = imageCacheDirectory,
       _persistImagePageManifest = trustService == null,
       _imageCacheResolverOverride = imageCacheResolver,
       _downloadResolverOverride = downloadResolver,
       _galleryListOverride = galleryListOverride,
       _translationResultResolverOverride = translationResultResolver;

  bool get isRunning => _started;

  bool get isServerRunning => _server != null;

  int? get serverPort => _server?.port;

  @override
  List<JHLifeCircleBean> get initDependencies => [
    trustService,
    log,
    if (_persistImagePageManifest) ...[
      lanUnifiedStateService,
      galleryDownloadService,
      imageTranslationService,
      inferenceService,
      downloadSetting,
      ehSetting,
      imageTranslationSetting,
      keyboardShortcutSetting,
      mouseSetting,
      performanceSetting,
      preferenceSetting,
      readSetting,
      siteSetting,
      styleSetting,
    ],
  ];

  @override
  Future<void> doInitBean() async {
    trustService.attachConnector(this);
    trustService.attachPairer(this);
    trustService.attachBroadcaster(this);
    if (_imageCacheResolverOverride == null && _persistImagePageManifest) {
      await _loadImagePageManifest();
      try {
        final directory = _transientReaderDirectory;
        if (await directory.exists()) {
          await directory.delete(recursive: true);
        }
      } on FileSystemException catch (error) {
        log.warning('LAN reader stale file cleanup failed: $error');
      }
    }
    if (trustService.isEnabled) {
      await start();
    }
  }

  Future<({String persistentKey, ImageTranslationResult result})?>
  fetchTranslationResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
    String? sourceDeviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    final LanSharedTranslationResult? shared = await trustService
        .requestTranslationResult(
          sourceHash: sourceHash,
          persistentKey: persistentKey,
          targetLanguage: targetLanguage,
          sourceDeviceId: sourceDeviceId,
        );
    if (shared == null) {
      return null;
    }
    try {
      final ImageTranslationResult parsed =
          ImageTranslationResult.successFromJson(shared.result);
      if (parsed.translatedText.trim().isEmpty) {
        return null;
      }
      return (persistentKey: shared.persistentKey, result: parsed);
    } on Object {
      return null;
    }
  }

  Future<bool> pushTranslationResult({
    required String persistentKey,
    required String sourceHash,
    String? targetLanguage,
    required ImageTranslationResult result,
    String? targetDeviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return false;
    }
    return trustService.pushTranslationResult(
      persistentKey: persistentKey,
      sourceHash: sourceHash,
      targetLanguage: targetLanguage,
      result: result.toJson(),
      targetDeviceId: targetDeviceId,
    );
  }

  Future<({List<int> bytes, String? mimeType})?> fetchUrlImageBytes({
    required String url,
    bool forceRefresh = false,
    String? deviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    return trustService.requestUrlImage(
      url: url,
      forceRefresh: forceRefresh,
      deviceId: deviceId,
    );
  }

  Future<({List<int> bytes, bool embedded})?> requestRemoteInpaintEmbed({
    required List<int> imageBytes,
    required String sourceHash,
    required ImageTranslationResult translation,
    bool force = false,
    String? deviceId,
  }) async {
    if (!_started || !trustService.isEnabled || imageBytes.isEmpty) {
      return null;
    }
    return trustService.requestRemoteInpaintEmbed(
      deviceId: deviceId,
      params: <String, dynamic>{
        'imageData': base64UrlEncode(imageBytes).replaceAll('=', ''),
        'sourceHash': sourceHash,
        'translation': translation.toJson(),
        'force': force,
      },
    );
  }

  bool hasReadyRemoteCompute(LanComputeCapability capability) {
    if (!_started ||
        !trustService.isEnabled ||
        advancedSetting.lanServerMode.value) {
      return false;
    }
    return trustService.readyComputeSessions(capability).isNotEmpty;
  }

  Future<
    ({List<RecognizedTextBlock> blocks, int? imageWidth, int? imageHeight})?
  >
  executeRemoteOcr({
    required List<int> imageBytes,
    required String sourceHash,
    Duration timeout = const Duration(seconds: 60),
    EngineCancellationToken? cancellationToken,
  }) async {
    lastRemoteOcrTimedOut = false;
    if (!_started || !trustService.isEnabled || imageBytes.isEmpty) {
      return null;
    }
    if (cancellationToken?.isCancelled ?? false) {
      return null;
    }
    final List<
      ({
        String deviceId,
        LanComputeSession session,
        LanComputeArtifactSession? artifacts,
      })
    >
    candidates = trustService.readyComputeSessions(LanComputeCapability.ocr);
    for (final candidate in candidates) {
      if (cancellationToken?.isCancelled ?? false) {
        return null;
      }
      final LanComputeCapabilityDescriptor? descriptor = candidate.session
          .computeDescriptor(LanComputeCapability.ocr);
      final LanComputeArtifactSession? artifacts = candidate.artifacts;
      if (descriptor == null ||
          !descriptor.ready ||
          descriptor.modelHash == null ||
          descriptor.configHash == null ||
          artifacts == null) {
        continue;
      }
      StreamSubscription<String>? cancelSub;
      EngineTask<LanComputeDataRef>? task;
      try {
        final bool uploaded = await artifacts.putComputeArtifact(
          kind: LanComputeArtifactKind.image,
          hash: sourceHash,
          bytes: imageBytes,
        );
        if (!uploaded || (cancellationToken?.isCancelled ?? false)) {
          continue;
        }
        final String taskId =
            'ocr-${DateTime.now().microsecondsSinceEpoch}-${_randomBase64Url(6)}';
        task = candidate.session.requestCompute(
          taskId: taskId,
          capability: LanComputeCapability.ocr,
          modelHash: descriptor.modelHash!,
          configHash: descriptor.configHash!,
          input: LanComputeDataRef(
            kind: LanComputeArtifactKind.image,
            hash: sourceHash,
            sizeBytes: imageBytes.length,
          ),
          deadlineEpochMs: DateTime.now().add(timeout).millisecondsSinceEpoch,
          commitGate: LanComputeCommitGate(
            targetId: sourceHash,
            generation: 1,
            gateId: taskId,
          ),
        );
        cancelSub = cancellationToken?.onCancel.listen(task.cancel);
        final LanComputeDataRef outputRef = await task.future.timeout(
          timeout,
          onTimeout: () {
            task?.cancel('timeout');
            throw TimeoutException('Remote OCR timed out', timeout);
          },
        );
        if (cancellationToken?.isCancelled ?? false) {
          return null;
        }
        final List<int>? outBytes = await artifacts.getComputeArtifact(
          hash: outputRef.hash,
        );
        if (outBytes == null ||
            outBytes.length != outputRef.sizeBytes ||
            sha256.convert(outBytes).toString() != outputRef.hash) {
          continue;
        }
        final Map<String, dynamic> decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(outBytes)) as Map,
        );
        final List<RecognizedTextBlock> blocks =
            (decoded['blocks'] as List? ?? const [])
                .whereType<Map>()
                .map(
                  (m) => RecognizedTextBlock.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .toList(growable: false);
        return (
          blocks: blocks,
          imageWidth: (decoded['imageWidth'] as num?)?.toInt(),
          imageHeight: (decoded['imageHeight'] as num?)?.toInt(),
        );
      } on Object catch (error) {
        if (cancellationToken?.isCancelled ?? false) {
          return null;
        }
        if (error is TimeoutException) {
          lastRemoteOcrTimedOut = true;
        }
        log.warning(
          'LAN remote OCR failed on ${candidate.deviceId}: $error',
        );
      } finally {
        await cancelSub?.cancel();
      }
    }
    return null;
  }

  Future<TranslationResult?> executeRemoteTranslation({
    required TranslationEngineRequest request,
    Duration timeout = const Duration(seconds: 60),
    EngineCancellationToken? cancellationToken,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    if (cancellationToken?.isCancelled ?? false) {
      return null;
    }
    final List<
      ({
        String deviceId,
        LanComputeSession session,
        LanComputeArtifactSession? artifacts,
      })
    >
    candidates = trustService.readyComputeSessions(
      LanComputeCapability.translation,
    );
    if (candidates.isEmpty) {
      return null;
    }
    final List<int> inputBytes = utf8.encode(
      jsonEncode(<String, dynamic>{
        'blocks': request.blocks.map((b) => b.toJson()).toList(),
        'containers': request.containers.map((c) => c.toJson()).toList(),
        'targetLanguage': request.targetLanguage,
        if (request.sourceLanguage != null)
          'sourceLanguage': request.sourceLanguage,
        'mergeTextBlocks': request.mergeTextBlocks,
        'promptVersion': request.promptVersion,
        'configuration': request.configuration,
      }),
    );
    final String inputHash = sha256.convert(inputBytes).toString();
    for (final candidate in candidates) {
      if (cancellationToken?.isCancelled ?? false) {
        return null;
      }
      final LanComputeCapabilityDescriptor? descriptor = candidate.session
          .computeDescriptor(LanComputeCapability.translation);
      final LanComputeArtifactSession? artifacts = candidate.artifacts;
      if (descriptor == null ||
          !descriptor.ready ||
          descriptor.modelHash == null ||
          descriptor.configHash == null ||
          artifacts == null) {
        continue;
      }
      StreamSubscription<String>? cancelSub;
      EngineTask<LanComputeDataRef>? task;
      try {
        final bool uploaded = await artifacts.putComputeArtifact(
          kind: LanComputeArtifactKind.regions,
          hash: inputHash,
          bytes: inputBytes,
        );
        if (!uploaded || (cancellationToken?.isCancelled ?? false)) {
          continue;
        }
        final String taskId =
            'tr-${DateTime.now().microsecondsSinceEpoch}-${_randomBase64Url(6)}';
        task = candidate.session.requestCompute(
          taskId: taskId,
          capability: LanComputeCapability.translation,
          modelHash: descriptor.modelHash!,
          configHash: descriptor.configHash!,
          input: LanComputeDataRef(
            kind: LanComputeArtifactKind.regions,
            hash: inputHash,
            sizeBytes: inputBytes.length,
          ),
          deadlineEpochMs: DateTime.now().add(timeout).millisecondsSinceEpoch,
          commitGate: LanComputeCommitGate(
            targetId: inputHash,
            generation: 1,
            gateId: taskId,
          ),
        );
        cancelSub = cancellationToken?.onCancel.listen(task.cancel);
        final LanComputeDataRef outputRef = await task.future.timeout(
          timeout,
          onTimeout: () {
            task?.cancel('timeout');
            throw TimeoutException('Remote translation timed out', timeout);
          },
        );
        if (cancellationToken?.isCancelled ?? false) {
          return null;
        }
        final List<int>? outBytes = await artifacts.getComputeArtifact(
          hash: outputRef.hash,
        );
        if (outBytes == null ||
            outBytes.length != outputRef.sizeBytes ||
            sha256.convert(outBytes).toString() != outputRef.hash) {
          continue;
        }
        final Map<String, dynamic> decoded = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(outBytes)) as Map,
        );
        return TranslationResult(
          translatedText: decoded['translatedText'] as String? ?? '',
          lines: (decoded['lines'] as List? ?? const [])
              .whereType<String>()
              .toList(growable: false),
          groupTranslations: (decoded['groupTranslations'] as List? ?? const [])
              .whereType<String>()
              .toList(growable: false),
        );
      } on Object catch (error) {
        if (cancellationToken?.isCancelled ?? false) {
          return null;
        }
        log.warning(
          'LAN remote translation failed on ${candidate.deviceId}: $error',
        );
      } finally {
        await cancelSub?.cancel();
      }
    }
    return null;
  }

  Future<LanGalleryManifest?> fetchGalleryManifest({
    required String galleryUrl,
    String? sourceDeviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    return trustService.fetchGalleryManifest(
      galleryUrl: galleryUrl,
      sourceDeviceId: sourceDeviceId,
    );
  }

  int _transientImageSequence = 0;

  Directory get _transientReaderDirectory =>
      Directory(path.join(pathService.tempDir.path, 'lan-reader'));

  /// Fetches a cached image from a LAN peer strictly in memory without writing
  /// any transient file to mobile disk.
  Future<({GalleryImage image, List<int> bytes})?> fetchCachedImageBytes(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    final LanSharedImage? shared = await trustService.requestImageCache(
      imagePageHref,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
    if (shared == null || shared.bytes.isEmpty) {
      return null;
    }
    return (image: GalleryImage.fromJson(shared.image), bytes: shared.bytes);
  }

  Future<GalleryImage?> fetchCachedImage(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    bool returnLocalPath = false,
    bool transient = false,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    final LanSharedImage? shared = await trustService.requestImageCache(
      imagePageHref,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
    if (shared == null || shared.bytes.isEmpty) {
      return null;
    }
    final GalleryImage image = GalleryImage.fromJson(shared.image);
    if (transient) {
      final directory = _transientReaderDirectory;
      await directory.create(recursive: true);
      final extension = path.extension(Uri.tryParse(image.url)?.path ?? '');
      final suffix =
          const {
                '.jpg',
                '.jpeg',
                '.png',
                '.gif',
                '.webp',
                '.avif',
              }.contains(extension.toLowerCase())
              ? extension.toLowerCase()
              : '';
      final File file = File(
        path.join(
          directory.path,
          'lan-reader-${_transientImageSequence++}$suffix',
        ),
      );
      try {
        await file.writeAsBytes(shared.bytes, flush: true);
        return image.copyWith(path: file.path);
      } on Object {
        if (await file.exists()) {
          await file.delete();
        }
        rethrow;
      }
    }
    if (advancedSetting.lanServerMode.value) {
      // Server mode: the host holds the image, so keep THIS device's persistent
      // cache minimal — materialize the LAN bytes to a transient temp file and
      // let the reader load from it instead of bloating the disk cache.
      final String fileName =
          'lan_${normalizedImageCacheKey(effectiveEHImageUrl(image.url))}';
      final File tempFile = File(path.join(pathService.tempDir.path, fileName));
      await tempFile.writeAsBytes(shared.bytes, flush: true);
      return image.copyWith(path: tempFile.path);
    }
    final String cacheKey = normalizedImageCacheKey(
      effectiveEHImageUrl(image.url),
    );
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ??
        extendedImageDiskCacheDirectory ??
        (returnLocalPath ? await getExtendedImageDiskCacheDirectory() : null);
    if (cacheDirectory == null) {
      return null;
    }
    final File target = File(path.join(cacheDirectory, cacheKey));
    if (!await target.exists()) {
      await target.parent.create(recursive: true);
      final File temporary = File(
        '${target.path}.lan-${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        await temporary.writeAsBytes(shared.bytes, flush: true);
        await temporary.rename(target.path);
      } finally {
        if (await temporary.exists()) {
          await temporary.delete();
        }
      }
    }
    if (imagePageHref.isNotEmpty) {
      await recordImagePage(imagePageHref, image);
    }
    return returnLocalPath ? image.copyWith(path: target.path) : image;
  }

  /// Looks up an image previously received via LAN `upload_cache` or recorded
  /// in the local page manifest and still present on disk.
  Future<GalleryImage?> lookupLocalCachedImage(String imagePageHref) async {
    final String canonical = _canonicalImagePageKey(imagePageHref);
    if (canonical.isEmpty) {
      return null;
    }
    final GalleryImage? entry = _imagePageManifest[canonical];
    if (entry == null) {
      return null;
    }
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory;
    if (cacheDirectory == null || cacheDirectory.isEmpty) {
      return null;
    }
    final File? file = await findCompatibleImageCacheFile(
      directory: cacheDirectory,
      url: effectiveEHImageUrl(entry.url),
    );
    if (file == null || !await file.exists()) {
      return null;
    }
    return entry.copyWith(path: file.path);
  }

  Future<void> recordImagePage(
    String imagePageHref,
    GalleryImage image, {
    bool requirePersistence = false,
  }) async {
    if (_imageCacheResolverOverride != null) {
      return;
    }
    _imagePageManifest[_canonicalImagePageKey(imagePageHref)] = image;
    if (!_persistImagePageManifest) {
      return;
    }
    final write = _manifestWrite.then((_) => _saveImagePageManifest());
    _manifestWrite = write.catchError((Object error) {
      log.warning('Save LAN image cache manifest failed: $error');
    });
    await (requirePersistence ? write : _manifestWrite);
  }

  /// Uploads only cache files that have enough metadata to be served by page
  /// URL on the receiving peer. Orphaned bytes are deliberately not counted as
  /// migrated because the host could never look them up.
  Future<int> pushIndexedImageCacheToServer({
    String? sourceDeviceId,
    bool removeUploadedFiles = false,
  }) async {
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory;
    if (cacheDirectory == null || cacheDirectory.isEmpty) {
      return 0;
    }
    final files = <String, List<MapEntry<String, GalleryImage>>>{};
    for (final entry in _imagePageManifest.entries.toList()) {
      final file = await findCompatibleImageCacheFile(
        directory: cacheDirectory,
        url: effectiveEHImageUrl(entry.value.url),
      );
      if (file != null) {
        files.putIfAbsent(file.path, () => []).add(entry);
      }
    }
    int uploaded = 0;
    bool failed = false;
    for (final group in files.entries) {
      try {
        final file = File(group.key);
        if (!await file.exists()) {
          continue;
        }
        final before = await file.stat();
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) {
          continue;
        }
        bool stored = true;
        for (final entry in group.value) {
          final image = entry.value;
          final bool ok = await trustService.pushIndexedCacheFileToServer(
            key: normalizedImageCacheKey(effectiveEHImageUrl(image.url)),
            bytes: bytes,
            imagePageHref: entry.key,
            image: image.toJson()..['path'] = null,
            sourceDeviceId: sourceDeviceId,
          );
          stored = stored && ok;
          if (ok && !removeUploadedFiles) {
            uploaded++;
          }
        }
        if (!stored) {
          failed = true;
        } else if (removeUploadedFiles) {
          final after = await file.stat();
          if (after.type == FileSystemEntityType.file &&
              after.size == before.size &&
              after.modified == before.modified &&
              after.changed == before.changed) {
            await file.delete();
            uploaded++;
          }
        }
      } on Object catch (error) {
        failed = true;
        log.warning('Move indexed cache to LAN server failed: $error');
      }
    }
    if (removeUploadedFiles && failed && uploaded == 0) {
      throw StateError('Host did not acknowledge cache migration');
    }
    return uploaded;
  }

  @override
  Future<void> doAfterBeanReady() async {
    await refreshComputeCapabilities();
  }

  Future<T> _runLifecycleSerialized<T>(Future<T> Function() action) {
    final Future<T> next = _lifecycleTail.then((_) => action());
    _lifecycleTail = next.then((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> refreshComputeCapabilities() async {
    final List<Future<void> Function()> advertisers =
        _activeComputeAdvertisers.toList(growable: false);
    if (advertisers.isEmpty) {
      return;
    }
    await Future.wait(
      advertisers.map((Future<void> Function() fn) async {
        try {
          await fn();
        } on Object {
          // Ignore closing sessions.
        }
      }),
    );
  }

  void _registerComputeSettingsListeners() {
    if (_computeSettingsWorkers.isNotEmpty) {
      return;
    }
    if (!_persistImagePageManifest &&
        _computeExecutors.isEmpty &&
        !_registerDefaultComputeExecutors) {
      return;
    }
    try {
      _computeSettingsWorkers.add(
        everAll(<RxInterface<dynamic>>[
          imageTranslationSetting.ocrEngine,
          imageTranslationSetting.translatorEngine,
          imageTranslationSetting.translatorProvider,
          imageTranslationSetting.translatorModel,
          imageTranslationSetting.localModelId,
          imageTranslationSetting.onnxModelId,
          imageTranslationSetting.targetLanguage,
          imageTranslationSetting.appleLiveTextLanguage,
          imageTranslationSetting.enableThinking,
          OnnxModelStore.instance.installStates,
        ], (_) => unawaited(refreshComputeCapabilities())),
      );
    } on Object {
      // Ignore if GetX workers cannot bind in minimal test setups.
    }
  }

  void _disposeComputeSettingsListeners() {
    for (final Worker worker in _computeSettingsWorkers) {
      worker.dispose();
    }
    _computeSettingsWorkers.clear();
  }

  Future<void> setEnabled(bool value) async {
    if (value) {
      await trustService.setEnabled(true);
      try {
        await start();
      } on Object {
        await trustService.setEnabled(false);
        rethrow;
      }
    } else {
      try {
        await stop();
      } finally {
        await trustService.setEnabled(false);
      }
    }
  }

  Future<void> start() => _runLifecycleSerialized(() async {
    if (_started) {
      return;
    }
    if (!trustService.isEnabled) {
      throw StateError('LAN sharing is disabled');
    }
    // Pairing and authenticated peer sessions are bidirectional. Every device
    // therefore needs a small inbound transport endpoint, including mobile
    // clients. `lanServerMode` only controls the desktop content/compute role;
    // it must not disable the transport required to approve a phone pairing.
    final HttpServer server = await HttpServer.bind(
      bindAddress,
      0,
      shared: false,
    );
    _server = server;
    server.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (Object error, StackTrace stack) {
        log.warning('LAN peer endpoint failed: $error');
        log.trace(stack);
      },
    );
    _started = true;
    _registerComputeSettingsListeners();
    _reconnectKeepaliveTimer?.cancel();
    _reconnectKeepaliveTimer = Timer.periodic(
      const Duration(seconds: 15),
      (_) {
        if (_started && trustService.isEnabled) {
          unawaited(trustService.reconnectTrustedDiscoveredPeers());
        }
      },
    );
    try {
      if (useServiceDiscovery) {
        await _startServiceDiscovery();
      }
    } on Object {
      await _stopInternal();
      rethrow;
    }
  });

  Future<void> stop() => _runLifecycleSerialized(_stopInternal);

  Future<void> _stopInternal() async {
    _started = false;
    _reconnectKeepaliveTimer?.cancel();
    _reconnectKeepaliveTimer = null;
    _disposeComputeSettingsListeners();
    _activeComputeAdvertisers.clear();
    _activeComputeRuntimes.clear();
    _computeArtifacts.clear();
    await _discoverySubscription?.cancel();
    _discoverySubscription = null;
    final BonsoirDiscovery? discovery = _discovery;
    _discovery = null;
    if (discovery != null && !discovery.isStopped) {
      await discovery.stop();
    }
    final BonsoirBroadcast? broadcast = _broadcast;
    _broadcast = null;
    if (broadcast != null && !broadcast.isStopped) {
      await broadcast.stop();
    }
    await _server?.close(force: true);
    _server = null;
  }

  @override
  Future<void> refreshBroadcast() => _runLifecycleSerialized(() async {
    if (!useServiceDiscovery || !_started || _server == null) {
      return;
    }
    final BonsoirBroadcast? previous = _broadcast;
    _broadcast = null;
    if (previous != null && !previous.isStopped) {
      await previous.stop();
    }
    if (!_started || _server == null) {
      return;
    }
    await _startBroadcast();
  });

  Future<void> _startBroadcast() async {
    final HttpServer? server = _server;
    if (!_started || server == null) {
      return;
    }
    final BonsoirService service = BonsoirService(
      name: trustService.localDeviceId,
      type: serviceType,
      port: server.port,
      attributes: {
        'v': '$protocolVersion',
        'id': trustService.localDeviceId,
        'name': trustService.localDisplayName,
        'pk': trustService.localIdentityPublicKey,
        'fp': trustService.localIdentityFingerprint,
        'caps': LanComputeRuntime.sessionCapabilities.join(','),
      },
    );
    final BonsoirBroadcast broadcast = BonsoirBroadcast(
      service: service,
      printLogs: false,
    );
    await broadcast.initialize();
    if (!_started || _server == null) {
      if (!broadcast.isStopped) {
        await broadcast.stop();
      }
      return;
    }
    await broadcast.start();
    if (!_started || _server == null) {
      if (!broadcast.isStopped) {
        await broadcast.stop();
      }
      return;
    }
    _broadcast = broadcast;
  }

  Future<void> _startServiceDiscovery() async {
    await _startBroadcast();
    if (!_started || _server == null) {
      return;
    }

    final BonsoirDiscovery discovery = BonsoirDiscovery(
      type: serviceType,
      printLogs: false,
    );
    await discovery.initialize();
    if (!_started || _server == null) {
      if (!discovery.isStopped) {
        await discovery.stop();
      }
      return;
    }
    _discoverySubscription = discovery.eventStream!.listen(
      (event) => unawaited(_handleDiscoveryEventSafely(discovery, event)),
      onError: (Object error, StackTrace stack) {
        log.warning('LAN mDNS discovery failed: $error');
        log.trace(stack);
      },
    );
    await discovery.start();
    if (!_started || _server == null) {
      await _discoverySubscription?.cancel();
      _discoverySubscription = null;
      if (!discovery.isStopped) {
        await discovery.stop();
      }
      return;
    }
    _discovery = discovery;
  }

  LanComputePlatform get _computePlatform => switch (Platform.operatingSystem) {
    'ios' => LanComputePlatform.ios,
    'android' => LanComputePlatform.android,
    'macos' => LanComputePlatform.macos,
    'windows' => LanComputePlatform.windows,
    'linux' => LanComputePlatform.linux,
    _ => LanComputePlatform.unknown,
  };

  Future<void> _handleDiscoveryEventSafely(
    BonsoirDiscovery discovery,
    BonsoirDiscoveryEvent event,
  ) async {
    try {
      await _handleDiscoveryEvent(discovery, event);
    } on Object catch (error, stack) {
      log.warning('LAN discovery event failed: $error');
      log.trace(stack);
    }
  }

  Future<void> _handleDiscoveryEvent(
    BonsoirDiscovery discovery,
    BonsoirDiscoveryEvent event,
  ) async {
    if (event case BonsoirDiscoveryServiceFoundEvent()) {
      await event.service.resolve(discovery.serviceResolver);
      return;
    }
    if (event case BonsoirDiscoveryServiceLostEvent()) {
      final String? deviceId = event.service.attributes['id'];
      if (deviceId != null) {
        trustService.markPeerLost(deviceId);
      }
      return;
    }
    final BonsoirService? service = switch (event) {
      BonsoirDiscoveryServiceResolvedEvent() => event.service,
      BonsoirDiscoveryServiceUpdatedEvent() => event.service,
      _ => null,
    };
    if (service == null ||
        service.attributes['id'] == trustService.localDeviceId) {
      return;
    }
    final LanDiscoveredPeer? peer = _peerFromService(service);
    if (peer != null) {
      await trustService.handlePeerDiscovered(peer);
    }
  }

  LanDiscoveredPeer? _peerFromService(BonsoirService service) {
    final String? deviceId = service.attributes['id'];
    final String? publicKey = service.attributes['pk'];
    final String? fingerprint = service.attributes['fp'];
    final int? version = int.tryParse(service.attributes['v'] ?? '');
    final List<String> hosts = _selectHosts(service.hostAddresses);
    if (deviceId == null ||
        publicKey == null ||
        fingerprint == null ||
        version == null ||
        hosts.isEmpty ||
        service.port < 1) {
      return null;
    }
    return LanDiscoveredPeer(
      deviceId: deviceId,
      displayName: service.attributes['name'] ?? service.name,
      host: hosts.first,
      candidateHosts: hosts,
      port: service.port,
      identityPublicKey: publicKey,
      identityFingerprint: fingerprint,
      protocolVersion: version,
    );
  }

  List<String> _selectHosts(List<String> addresses) {
    final List<InternetAddress> parsed =
        addresses
            .map((address) {
              try {
                return InternetAddress(address);
              } on ArgumentError {
                return null;
              }
            })
            .whereType<InternetAddress>()
            .where((address) => !address.isLoopback)
            .toList();
    final List<String> primaryIpv4 = <String>[];
    final List<String> linkLocalIpv4 = <String>[];
    final List<String> primaryIpv6 = <String>[];
    final List<String> linkLocalIpv6 = <String>[];
    for (final InternetAddress address in parsed) {
      if (!_isLocalNetworkAddress(address)) {
        continue;
      }
      if (address.type == InternetAddressType.IPv4) {
        if (address.rawAddress[0] == 169 && address.rawAddress[1] == 254) {
          linkLocalIpv4.add(address.address);
        } else {
          primaryIpv4.add(address.address);
        }
      } else {
        if (address.rawAddress[0] == 0xfe &&
            (address.rawAddress[1] & 0xc0) == 0x80) {
          linkLocalIpv6.add(address.address);
        } else {
          primaryIpv6.add(address.address);
        }
      }
    }
    return <String>{
      ...primaryIpv4,
      ...primaryIpv6,
      ...linkLocalIpv4,
      ...linkLocalIpv6,
    }.toList(growable: false);
  }

  @override
  Future<LanPairingExchange> requestPairing({
    required LanDiscoveredPeer peer,
    required String localDeviceId,
    required String localIdentityPublicKey,
    required String localIdentityFingerprint,
  }) async {
    final String localToken = _randomBase64Url(32);
    final String nonce = _randomBase64Url(24);
    final Map<String, dynamic> payload = {
      'deviceId': localDeviceId,
      'displayName': trustService.localDisplayName,
      'identityPublicKey': localIdentityPublicKey,
      'identityFingerprint': localIdentityFingerprint,
      'port': _server?.port ?? 0,
      'protocolVersion': protocolVersion,
      'accessTokenForRemote': localToken,
      'nonce': nonce,
    };
    final String canonical = jsonEncode(payload);
    final List<int> signature = await trustService.signChallenge(
      utf8.encode(canonical),
    );
    final Map<String, dynamic> requestBody = {
      ...payload,
      'signature': _encodeBytes(signature),
    };
    final Map<String, dynamic> response = await _postJson(
      peer,
      '/v1/pair',
      requestBody,
      timeout: const Duration(minutes: 2, seconds: 10),
    );
    if (response['requestNonce'] != nonce ||
        response['deviceId'] != peer.deviceId ||
        response['identityPublicKey'] != peer.identityPublicKey ||
        response['identityFingerprint'] != peer.identityFingerprint) {
      throw const FormatException('LAN pairing identity changed');
    }
    final Map<String, dynamic> signedResponse = {
      'deviceId': response['deviceId'],
      'displayName': response['displayName'],
      'identityPublicKey': response['identityPublicKey'],
      'identityFingerprint': response['identityFingerprint'],
      'accessTokenForRemote': response['accessTokenForRemote'],
      'requestNonce': response['requestNonce'],
    };
    final bool valid = await _verifySignature(
      publicKey: peer.identityPublicKey,
      message: utf8.encode(jsonEncode(signedResponse)),
      signature: _decodeBytes(response['signature'] as String? ?? ''),
    );
    if (!valid) {
      throw const FormatException('Invalid LAN pairing response signature');
    }
    return LanPairingExchange(
      remoteAccessToken: response['accessTokenForRemote'] as String,
      localInboundAccessToken: localToken,
    );
  }

  @override
  Future<LanPeerSession> connect({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    if (peer.protocolVersion != LanProtocolV2.version) {
      throw const FormatException('LAN_PROTOCOL_UPGRADE_REQUIRED');
    }
    return _connectV2(
      peer: peer,
      accessToken: accessToken,
      expectedIdentityPublicKey: expectedIdentityPublicKey,
      expectedIdentityFingerprint: expectedIdentityFingerprint,
    );
  }

  Future<LanPeerSession> _connectV2({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    final List<String> hosts =
        peer.candidateHosts.isNotEmpty
            ? <String>{peer.host, ...peer.candidateHosts}.toList()
            : <String>[peer.host];
    Object? lastError;
    StackTrace? lastStack;
    for (final String host in hosts) {
      try {
        return await _connectV2Host(
          peer: peer,
          host: host,
          accessToken: accessToken,
          expectedIdentityPublicKey: expectedIdentityPublicKey,
          expectedIdentityFingerprint: expectedIdentityFingerprint,
        );
      } on Object catch (error, stack) {
        lastError = error;
        lastStack = stack;
        if (error is FormatException) {
          rethrow;
        }
      }
    }
    Error.throwWithStackTrace(
      lastError ?? const SocketException('Unable to connect to LAN peer'),
      lastStack ?? StackTrace.current,
    );
  }

  Future<LanPeerSession> _connectV2Host({
    required LanDiscoveredPeer peer,
    required String host,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    final Uri uri = Uri(
      scheme: 'ws',
      host: host,
      port: peer.port,
      path: '/v1/session',
    );
    final HttpClient httpClient = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10);
    bool timedOut = false;
    final Future<WebSocket> connectFuture = WebSocket.connect(
      uri.toString(),
      customClient: httpClient,
    );
    unawaited(
      connectFuture.then(
        (WebSocket lateSocket) {
          if (timedOut) {
            unawaited(lateSocket.close().catchError((Object _) {}));
          }
        },
        onError: (Object _) {},
      ),
    );
    final WebSocket socket;
    try {
      socket = await connectFuture.timeout(
        const Duration(seconds: 10),
        onTimeout: () {
          timedOut = true;
          httpClient.close(force: true);
          throw TimeoutException('WebSocket connect timed out');
        },
      );
    } finally {
      if (!timedOut) {
        httpClient.close();
      }
    }
    socket.pingInterval = const Duration(seconds: 20);
    final StreamIterator<dynamic> iterator = StreamIterator(socket);
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    try {
      final SimplePublicKey ephemeralPublic =
          await ephemeral.extractPublicKey();
      final Map<String, dynamic> clientHello = <String, dynamic>{
        'type': 'hello',
        'versions': [LanProtocolV2.version, LanProtocolV2.legacyVersion],
        'deviceId': trustService.localDeviceId,
        'identityFingerprint': trustService.localIdentityFingerprint,
        'ephemeralPublicKey': _encodeBytes(ephemeralPublic.bytes),
        'nonce': _randomBase64Url(32),
        'capabilities': LanComputeRuntime.sessionCapabilities,
      };
      final List<int> clientSignature = await trustService.signChallenge(
        utf8.encode(LanProtocolV2.canonicalJson(clientHello)),
      );
      socket.add(
        jsonEncode(<String, dynamic>{
          ...clientHello,
          'signature': _encodeBytes(clientSignature),
        }),
      );
      final Map<String, dynamic> serverHelloWithSignature =
          await _nextSocketJson(iterator);
      if (serverHelloWithSignature['type'] != 'hello_ack' ||
          serverHelloWithSignature['version'] != LanProtocolV2.version ||
          serverHelloWithSignature['deviceId'] != peer.deviceId ||
          serverHelloWithSignature['identityFingerprint'] !=
              expectedIdentityFingerprint) {
        throw const FormatException(
          'LAN v2 server identity or version mismatch',
        );
      }
      final Map<String, dynamic> serverHello = Map<String, dynamic>.from(
        serverHelloWithSignature,
      )..remove('signature');
      if (!await trustService.verifyPeerChallenge(
        deviceId: peer.deviceId,
        challenge: utf8.encode(LanProtocolV2.canonicalJson(serverHello)),
        signature: _decodeBytes(
          serverHelloWithSignature['signature'] as String? ?? '',
        ),
      )) {
        throw const FormatException('LAN v2 server hello signature invalid');
      }
      final List<int> clientNonce = _decodeBytes(
        clientHello['nonce'] as String,
      );
      final List<int> serverNonce = _decodeBytes(
        serverHello['nonce'] as String? ?? '',
      );
      final List<int> transcript = _v2Transcript(clientHello, serverHello);
      final LanSecureSession secureSession = await LanSecureSession.derive(
        localEphemeralKeyPair: ephemeral,
        remoteEphemeralPublicKey: SimplePublicKey(
          _decodeBytes(serverHello['ephemeralPublicKey'] as String? ?? ''),
          type: KeyPairType.x25519,
        ),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        transcript: transcript,
        isClient: true,
      );
      socket.add(
        jsonEncode(
          await secureSession.encrypt(<String, dynamic>{
            'type': 'auth',
            'deviceId': trustService.localDeviceId,
            'accessToken': accessToken,
            if (_server != null && _server!.port > 0)
              'serverPort': _server!.port,
          }),
        ),
      );
      // The auth exchange is a single small record, never fragmented.
      final Map<String, dynamic> ack = (await secureSession.decrypt(
        await _nextSocketJson(iterator),
      ))!;
      if (ack['type'] != 'auth_ack') {
        throw const FormatException('LAN v2 authentication failed');
      }
      final Set<String> negotiatedCaps =
          (ack['capabilities'] as List? ?? const [])
              .whereType<String>()
              .toSet();
      final bool supportsBinary = negotiatedCaps.contains(
        LanProtocolV2.binaryFramesCapability,
      );
      final bool supportsBidirectional = negotiatedCaps.contains(
        LanProtocolV2.bidirectionalCapability,
      );
      final _LanV2SocketChannel channel = _LanV2SocketChannel(
        socket: socket,
        iterator: iterator,
        secureSession: secureSession,
        supportsBinaryFrames: supportsBinary,
      );
      final _LanComputeSessionArtifacts peerArtifacts =
          _LanComputeSessionArtifacts();
      return _WebSocketLanPeerSession(
        socket,
        iterator,
        onBytesReceived: (int bytes) =>
            trustService.recordTrafficReceived(bytes, deviceId: peer.deviceId),
        supportsImageCache: true,
        capabilities: negotiatedCaps,
        timerScheduler: _timerScheduler,
        secureSession: secureSession,
        secureChannel: channel,
        onIncomingRequest:
            supportsBidirectional
                ? (
                  Map<String, dynamic> message,
                  Uint8List? binaryPayload,
                  _LanV2SocketChannel ch,
                ) => _dispatchV2Request(
                  channel: ch,
                  deviceId: peer.deviceId,
                  message: message,
                  binaryPayload: binaryPayload,
                  sessionArtifacts: peerArtifacts,
                )
                : null,
      );
    } on Object {
      ephemeral.destroy();
      await iterator.cancel();
      await socket.close();
      rethrow;
    }
  }

  Future<void> _handleRequest(HttpRequest request) async {
    try {
      final InternetAddress? remote = request.connectionInfo?.remoteAddress;
      if (remote == null || !_isLocalNetworkAddress(remote)) {
        await _sendJson(request.response, HttpStatus.forbidden, {
          'error': 'local_network_only',
        });
        return;
      }
      if (request.method == 'GET' && request.uri.path == '/v1/status') {
        await _sendJson(request.response, HttpStatus.ok, _localIdentityJson());
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/pair') {
        await _handlePairRequest(request);
        return;
      }
      if (request.uri.path == '/v1/session' &&
          WebSocketTransformer.isUpgradeRequest(request)) {
        await _handleSessionRequest(request);
        return;
      }
      await _sendJson(request.response, HttpStatus.notFound, {
        'error': 'not_found',
      });
    } on Object catch (error, stack) {
      log.warning('LAN request failed: $error');
      log.trace(stack);
      try {
        await _sendJson(request.response, HttpStatus.badRequest, {
          'error': 'invalid_request',
        });
      } on Object {
        await request.response.close();
      }
    }
  }

  Future<void> _handlePairRequest(HttpRequest request) async {
    if (!trustService.isEnabled) {
      await _sendJson(request.response, HttpStatus.serviceUnavailable, {
        'error': 'lan_disabled',
      });
      return;
    }
    final Map<String, dynamic> body = await _readJson(request);
    final Map<String, dynamic> signedPayload = {
      'deviceId': body['deviceId'],
      'displayName': body['displayName'],
      'identityPublicKey': body['identityPublicKey'],
      'identityFingerprint': body['identityFingerprint'],
      'port': body['port'],
      'protocolVersion': body['protocolVersion'],
      'accessTokenForRemote': body['accessTokenForRemote'],
      'nonce': body['nonce'],
    };
    final String publicKey = body['identityPublicKey'] as String? ?? '';
    final String fingerprint = body['identityFingerprint'] as String? ?? '';
    if (TrustedLanDevice.fingerprintForPublicKey(publicKey) != fingerprint ||
        !await _verifySignature(
          publicKey: publicKey,
          message: utf8.encode(jsonEncode(signedPayload)),
          signature: _decodeBytes(body['signature'] as String? ?? ''),
        )) {
      throw const FormatException('Invalid LAN pairing signature');
    }
    final LanDiscoveredPeer peer = LanDiscoveredPeer(
      deviceId: body['deviceId'] as String? ?? '',
      displayName: body['displayName'] as String? ?? '',
      host: request.connectionInfo!.remoteAddress.address,
      port: body['port'] as int? ?? 0,
      identityPublicKey: publicKey,
      identityFingerprint: fingerprint,
      protocolVersion: body['protocolVersion'] as int? ?? 0,
    );
    final LanPairingAcceptance? acceptance = await trustService
        .requestIncomingPairingApproval(
          peer: peer,
          remoteAccessToken: body['accessTokenForRemote'] as String? ?? '',
        );
    if (acceptance == null) {
      await _sendJson(request.response, HttpStatus.forbidden, {
        'error': 'pairing_declined',
      });
      return;
    }
    final Map<String, dynamic> response = {
      'deviceId': trustService.localDeviceId,
      'displayName': trustService.localDisplayName,
      'identityPublicKey': trustService.localIdentityPublicKey,
      'identityFingerprint': trustService.localIdentityFingerprint,
      'accessTokenForRemote': acceptance.accessTokenForRemote,
      'requestNonce': body['nonce'],
    };
    final List<int> signature = await trustService.signChallenge(
      utf8.encode(jsonEncode(response)),
    );
    await _sendJson(request.response, HttpStatus.ok, {
      ...response,
      'signature': _encodeBytes(signature),
    });
  }

  Future<void> _handleSessionRequest(HttpRequest request) async {
    final String? remoteHost = request.connectionInfo?.remoteAddress.address;
    final WebSocket socket = await WebSocketTransformer.upgrade(request);
    socket.pingInterval = const Duration(seconds: 20);
    final StreamIterator<dynamic> iterator = StreamIterator(socket);
    try {
      final Map<String, dynamic> auth = await _nextSocketJson(iterator);
      if (auth['type'] == 'hello' &&
          (auth['versions'] as List? ?? const []).whereType<num>().any(
            (num version) => version.toInt() == LanProtocolV2.version,
          )) {
        await _handleV2Session(
          socket,
          iterator,
          auth,
          remoteHost: remoteHost,
        );
        return;
      }
      throw const FormatException('LAN_PROTOCOL_UPGRADE_REQUIRED');
    } on Object catch (error) {
      await socket.close(WebSocketStatus.protocolError, error.toString());
    } finally {
      await iterator.cancel();
    }
  }

  Future<void> _handleV2Session(
    WebSocket socket,
    StreamIterator<dynamic> iterator,
    Map<String, dynamic> clientHello, {
    String? remoteHost,
  }) async {
    final String deviceId = clientHello['deviceId'] as String? ?? '';
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    final Map<String, dynamic> unsignedClient = Map<String, dynamic>.from(
      clientHello,
    )..remove('signature');
    final String presentedFingerprint =
        clientHello['identityFingerprint'] as String? ?? '';
    final LanProtocolNegotiation? negotiation =
        LanProtocolNegotiation.negotiate(
          offered: (clientHello['versions'] as List? ?? const [])
              .whereType<num>()
              .map((num value) => value.toInt()),
          supported: const [LanProtocolV2.version],
        );
    final bool identityValid =
        device != null &&
        device.identityFingerprint == presentedFingerprint &&
        negotiation != null &&
        await trustService.verifyPeerChallenge(
          deviceId: deviceId,
          challenge: utf8.encode(LanProtocolV2.canonicalJson(unsignedClient)),
          signature: _decodeBytes(clientHello['signature'] as String? ?? ''),
        );
    if (!identityValid) {
      await socket.close(WebSocketStatus.policyViolation, 'auth_failed');
      return;
    }
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    LanComputeHostRuntime? computeRuntime;
    Future<void> Function()? computeAdvertiser;
    bool inboundRegistered = false;
    final _LanComputeSessionArtifacts sessionArtifacts =
        _LanComputeSessionArtifacts();
    try {
      final SimplePublicKey ephemeralPublic =
          await ephemeral.extractPublicKey();
      final List<int> clientNonce = _decodeBytes(
        clientHello['nonce'] as String? ?? '',
      );
      final List<int> serverNonce = _randomBytes(32);
      final Map<String, dynamic> serverHello = <String, dynamic>{
        'type': 'hello_ack',
        'version': negotiation.version,
        'deviceId': trustService.localDeviceId,
        'identityFingerprint': trustService.localIdentityFingerprint,
        'ephemeralPublicKey': _encodeBytes(ephemeralPublic.bytes),
        'nonce': _encodeBytes(serverNonce),
        'cipherSuite': LanProtocolV2.cipherSuite,
        'capabilities': LanProtocolV2.negotiateCapabilities(
          (clientHello['capabilities'] as List? ?? const [])
              .whereType<String>(),
          LanComputeRuntime.sessionCapabilities,
        ),
      };
      final List<int> serverSignature = await trustService.signChallenge(
        utf8.encode(LanProtocolV2.canonicalJson(serverHello)),
      );
      socket.add(
        jsonEncode(<String, dynamic>{
          ...serverHello,
          'signature': _encodeBytes(serverSignature),
        }),
      );
      final List<int> transcript = _v2Transcript(unsignedClient, serverHello);
      final LanSecureSession secureSession = await LanSecureSession.derive(
        localEphemeralKeyPair: ephemeral,
        remoteEphemeralPublicKey: SimplePublicKey(
          _decodeBytes(clientHello['ephemeralPublicKey'] as String? ?? ''),
          type: KeyPairType.x25519,
        ),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        transcript: transcript,
        isClient: false,
      );
      // The auth exchange is a single small record, never fragmented.
      final Map<String, dynamic> auth = (await secureSession.decrypt(
        await _nextSocketJson(iterator),
      ))!;
      final bool accepted = await trustService.authenticateInbound(
        deviceId: deviceId,
        identityFingerprint: presentedFingerprint,
        presentedToken: auth['accessToken'] as String? ?? '',
        challenge: utf8.encode(LanProtocolV2.canonicalJson(unsignedClient)),
        challengeSignature: _decodeBytes(
          clientHello['signature'] as String? ?? '',
        ),
      );
      if (!accepted || auth['type'] != 'auth' || auth['deviceId'] != deviceId) {
        secureSession.close();
        await socket.close(WebSocketStatus.policyViolation, 'auth_failed');
        return;
      }
      final Set<String> negotiatedCaps =
          (serverHello['capabilities'] as List? ?? const [])
              .whereType<String>()
              .toSet();
      final bool supportsBinary = negotiatedCaps.contains(
        LanProtocolV2.binaryFramesCapability,
      );
      final bool supportsBidirectional = negotiatedCaps.contains(
        LanProtocolV2.bidirectionalCapability,
      );
      final _LanV2SocketChannel channel = _LanV2SocketChannel(
        socket: socket,
        iterator: iterator,
        secureSession: secureSession,
        supportsBinaryFrames: supportsBinary,
      );
      await channel.send(<String, dynamic>{
        'type': 'auth_ack',
        'capabilities': serverHello['capabilities'],
      });
      trustService.registerInboundSession(deviceId);
      inboundRegistered = true;
      log.info(
        'LAN server session accepted: $deviceId '
        'version=${negotiation.version} '
        'caps=${(serverHello['capabilities'] as List? ?? const []).join(',')}',
      );
      if (!supportsBidirectional) {
        final int? peerServerPort = (auth['serverPort'] as num?)?.toInt();
        if (remoteHost != null &&
            remoteHost.isNotEmpty &&
            peerServerPort != null &&
            peerServerPort > 0 &&
            !trustService.hasOutboundSession(deviceId)) {
          unawaited(
            trustService.ensureOutboundSessionForInboundPeer(
              deviceId: deviceId,
              host: remoteHost,
              port: peerServerPort,
            ),
          );
        }
      }
      if (negotiatedCaps.contains(LanComputeRuntime.sessionCapability)) {
        final LanComputeExecutorIdentity hostIdentity =
            LanComputeExecutorIdentity(
              deviceId: trustService.localDeviceId,
              executorId: _computeExecutorId,
              platform: _computePlatform,
            );
        computeRuntime = LanComputeHostRuntime(
          executorIdentity: hostIdentity,
          remoteDeviceId: deviceId,
          isAuthorized: (LanComputeCapability capability) {
            final TrustedLanDevice? current = trustService.deviceById(deviceId);
            final LanSharePermission permission = switch (capability) {
              LanComputeCapability.ocr => LanSharePermission.ocrCompute,
              LanComputeCapability.translation =>
                LanSharePermission.translationCompute,
            };
            return current?.permissions.contains(permission) ?? false;
          },
          executors: _effectiveComputeExecutors(hostIdentity),
          timerScheduler: _LanComputeTimerSchedulerAdapter(_timerScheduler),
        );
        Future<void> sendComputeMessage(LanComputeMessage message) async {
          if (message is LanComputeTerminalResult) {
            sessionArtifacts.recordReadable(
              message.output.hash,
              message.output.kind,
              message.output.sizeBytes,
              uploadedByPeer: false,
            );
          }
          await channel.send(LanComputeRuntime.envelope(message));
        }
        Future<void> advertiseNow() =>
            computeRuntime!.advertise(sendComputeMessage);
        computeAdvertiser = advertiseNow;
        _activeComputeAdvertisers.add(advertiseNow);
        _activeComputeRuntimes.add(computeRuntime);
        await advertiseNow();
      }
      if (supportsBidirectional) {
        final _WebSocketLanPeerSession bidirSession = _WebSocketLanPeerSession(
          socket,
          iterator,
          onBytesReceived: (int bytes) =>
              trustService.recordTrafficReceived(bytes, deviceId: deviceId),
          supportsImageCache: true,
          capabilities: negotiatedCaps,
          timerScheduler: _timerScheduler,
          secureSession: secureSession,
          secureChannel: channel,
          onIncomingRequest: (
            Map<String, dynamic> message,
            Uint8List? binaryPayload,
            _LanV2SocketChannel ch,
          ) => _dispatchV2Request(
            channel: ch,
            deviceId: deviceId,
            message: message,
            binaryPayload: binaryPayload,
            sessionArtifacts: sessionArtifacts,
          ),
          onIncomingComputeEnvelope:
              computeRuntime == null
                  ? null
                  : (Map<String, dynamic> message, _LanV2SocketChannel ch) async {
                    await computeRuntime!.handleEnvelope(
                      message,
                      (LanComputeMessage response) async {
                        if (response is LanComputeTerminalResult) {
                          sessionArtifacts.recordReadable(
                            response.output.hash,
                            response.output.kind,
                            response.output.sizeBytes,
                            uploadedByPeer: false,
                          );
                        }
                        await ch.send(LanComputeRuntime.envelope(response));
                      },
                    );
                  },
        );
        trustService.registerBidirectionalSession(deviceId, bidirSession);
        await bidirSession.closed;
      } else {
        while (true) {
          final ({Map<String, dynamic> meta, Uint8List? payload})? frame =
              await channel.receiveFrame();
          if (frame == null) {
            break;
          }
          final Map<String, dynamic> message = frame.meta;
          if (message['type'] == LanComputeRuntime.envelopeType) {
            if (computeRuntime == null) {
              await channel.send(
                LanComputeRuntime.envelope(
                  LanComputeRuntime.unsupportedFor(message),
                ),
              );
            } else {
              await computeRuntime.handleEnvelope(
                message,
                (LanComputeMessage response) async {
                  if (response is LanComputeTerminalResult) {
                    sessionArtifacts.recordReadable(
                      response.output.hash,
                      response.output.kind,
                      response.output.sizeBytes,
                      uploadedByPeer: false,
                    );
                  }
                  await channel.send(LanComputeRuntime.envelope(response));
                },
              );
            }
            continue;
          }
          if (message['type'] != 'request') {
            continue;
          }
          await _dispatchV2Request(
            channel: channel,
            deviceId: deviceId,
            message: message,
            binaryPayload: frame.payload,
            sessionArtifacts: sessionArtifacts,
          );
        }
      }
      log.info('LAN server session closed: $deviceId');
      secureSession.close();
    } finally {
      if (inboundRegistered) {
        onPeerSessionClosed?.call(deviceId);
        trustService.unregisterInboundSession(deviceId);
      }
      if (computeAdvertiser != null) {
        _activeComputeAdvertisers.remove(computeAdvertiser);
      }
      if (computeRuntime != null) {
        _activeComputeRuntimes.remove(computeRuntime);
      }
      await computeRuntime?.close();
      ephemeral.destroy();
    }
  }

  Future<void> _dispatchV2Request({
    required _LanV2SocketChannel channel,
    required String deviceId,
    required Map<String, dynamic> message,
    Uint8List? binaryPayload,
    required _LanComputeSessionArtifacts sessionArtifacts,
  }) async {
    final String requestId = message['id'] as String? ?? '';
    final String operation = message['op'] as String? ?? '';
    if (requestId.isEmpty) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': operation,
        'ok': false,
        'error': 'invalid_request',
      });
      return;
    }
    try {
      if (operation == 'list_galleries') {
        await _handleV2ListGalleries(channel, deviceId, requestId, message);
      } else if (operation == 'gallery_manifest') {
        await _handleV2GalleryManifest(channel, deviceId, requestId, message);
      } else if (operation == 'cache_image') {
        unawaited(
          _imageTasks
              .run(() => _handleV2Image(channel, deviceId, requestId, message))
              .catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'login_state') {
        await _handleV2LoginState(channel, deviceId, requestId);
      } else if (operation == 'application_history') {
        await _handleV2ApplicationHistory(channel, deviceId, requestId);
      } else if (operation == 'application_settings') {
        await _handleV2ApplicationSettings(channel, deviceId, requestId);
      } else if (operation == 'download_gallery') {
        await _handleV2DownloadGallery(channel, deviceId, requestId, message);
      } else if (operation == 'upload_cache') {
        await _handleV2UploadCache(channel, deviceId, requestId, message);
      } else if (operation == 'push_history') {
        await _handleV2PushHistory(channel, deviceId, requestId, message);
      } else if (operation == 'push_login_state') {
        await _handleV2PushLoginState(channel, deviceId, requestId, message);
      } else if (operation == 'translation_result') {
        await _handleV2TranslationResult(
          channel,
          deviceId,
          requestId,
          message,
        );
      } else if (operation == 'upload_translation_result') {
        await _handleV2UploadTranslationResult(
          channel,
          deviceId,
          requestId,
          message,
        );
      } else if (operation == 'fetch_url_image') {
        unawaited(
          _imageTasks
              .run(
                () => _handleV2FetchUrlImage(
                  channel,
                  deviceId,
                  requestId,
                  message,
                ),
              )
              .catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'inpaint_and_embed') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        if (binaryPayload != null && binaryPayload.isNotEmpty) {
          params['imageBytes'] = binaryPayload;
          trustService.recordTrafficReceived(
            binaryPayload.length,
            deviceId: deviceId,
          );
        } else {
          final String incomingEncoded = params['imageData']?.toString() ?? '';
          if (incomingEncoded.isNotEmpty) {
            trustService.recordTrafficReceived(
              incomingEncoded.length,
              deviceId: deviceId,
            );
          }
        }
        unawaited(
          (() async {
            final ({List<int> bytes, bool embedded})? result =
                remoteInpaintEmbedHandler != null
                    ? await remoteInpaintEmbedHandler!(params)
                    : null;
            final bool ok = result != null && result.bytes.isNotEmpty;
            if (ok) {
              trustService.recordTrafficSent(
                result.bytes.length,
                deviceId: deviceId,
              );
            }
            if (ok && channel.supportsBinaryFrames) {
              await channel.sendBinary(
                <String, dynamic>{
                  'type': 'response',
                  'id': requestId,
                  'op': operation,
                  'ok': true,
                  'data': <String, dynamic>{'embedded': result.embedded},
                },
                result.bytes,
              );
            } else {
              await channel.send(<String, dynamic>{
                'type': 'response',
                'id': requestId,
                'op': operation,
                'ok': ok,
                if (ok)
                  'data': <String, dynamic>{
                    'imageData': base64UrlEncode(
                      result.bytes,
                    ).replaceAll('=', ''),
                    'embedded': result.embedded,
                  },
              });
            }
          })().catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'compute_put_artifact') {
        await _handleV2ComputePutArtifact(
          channel,
          deviceId,
          requestId,
          message,
          sessionArtifacts,
          binaryPayload: binaryPayload,
        );
      } else if (operation == 'compute_get_artifact') {
        await _handleV2ComputeGetArtifact(
          channel,
          deviceId,
          requestId,
          message,
          sessionArtifacts,
        );
      } else if (operation == 'list_ai_models') {
        final List<Map<String, dynamic>> models =
            remoteModelListHandler != null
                ? await remoteModelListHandler!()
                : const <Map<String, dynamic>>[];
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': remoteModelListHandler != null,
          'data': <String, dynamic>{'models': models},
        });
      } else if (operation == 'download_ai_model') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final String id = params['id']?.toString() ?? '';
        final String area = params['area']?.toString() ?? '';
        final bool ok =
            remoteModelDownloadHandler != null &&
            id.isNotEmpty &&
            area.isNotEmpty &&
            await remoteModelDownloadHandler!(id, area);
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': ok,
        });
      } else if (operation == 'delete_ai_model') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final String id = params['id']?.toString() ?? '';
        final String? area = params['area']?.toString();
        final bool ok =
            remoteModelDeleteHandler != null &&
            id.isNotEmpty &&
            await remoteModelDeleteHandler!(id, area);
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': ok,
        });
      } else if (operation == 'select_ai_model') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final String id = params['id']?.toString() ?? '';
        final String area = params['area']?.toString() ?? '';
        final bool ok =
            remoteModelSelectHandler != null &&
            id.isNotEmpty &&
            area.isNotEmpty &&
            await remoteModelSelectHandler!(id, area);
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': ok,
        });
      } else if (operation == 'tts_synthesize') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final int reqBytes = utf8.encode(jsonEncode(params)).length;
        if (reqBytes > 0) {
          trustService.recordTrafficReceived(reqBytes, deviceId: deviceId);
        }
        unawaited(
          (() async {
            final List<int>? audioBytes =
                remoteTtsSynthesizeHandler != null
                    ? await remoteTtsSynthesizeHandler!(params)
                    : null;
            final bool ok = audioBytes != null && audioBytes.isNotEmpty;
            if (ok) {
              trustService.recordTrafficSent(
                audioBytes.length,
                deviceId: deviceId,
              );
            }
            if (ok && channel.supportsBinaryFrames) {
              await channel.sendBinary(
                <String, dynamic>{
                  'type': 'response',
                  'id': requestId,
                  'op': operation,
                  'ok': true,
                  'data': <String, dynamic>{},
                },
                audioBytes,
              );
            } else {
              await channel.send(<String, dynamic>{
                'type': 'response',
                'id': requestId,
                'op': operation,
                'ok': ok,
                if (ok)
                  'data': <String, dynamic>{
                    'audio': base64UrlEncode(audioBytes).replaceAll('=', ''),
                  },
              });
            }
          })().catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'cancel_super_resolve') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final String targetRequestId = params['requestId']?.toString() ?? '';
        if (targetRequestId.isNotEmpty) {
          remoteSuperResolveCancelHandler?.call(deviceId, targetRequestId);
        }
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': true,
        });
      } else if (operation == 'super_resolve_image') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        )
          ..['_deviceId'] = deviceId
          ..['_requestId'] = requestId;
        if (binaryPayload != null && binaryPayload.isNotEmpty) {
          params['imageBytes'] = binaryPayload;
          trustService.recordTrafficReceived(
            binaryPayload.length,
            deviceId: deviceId,
          );
        } else {
          final String incomingEncoded = params['imageData']?.toString() ?? '';
          if (incomingEncoded.isNotEmpty) {
            trustService.recordTrafficReceived(
              incomingEncoded.length,
              deviceId: deviceId,
            );
          }
        }
        unawaited(
          (() async {
            final List<int>? imageBytes =
                remoteSuperResolveHandler != null
                    ? await remoteSuperResolveHandler!(params)
                    : null;
            final bool ok = imageBytes != null && imageBytes.isNotEmpty;
            if (ok) {
              trustService.recordTrafficSent(
                imageBytes.length,
                deviceId: deviceId,
              );
            }
            if (ok && channel.supportsBinaryFrames) {
              await channel.sendBinary(
                <String, dynamic>{
                  'type': 'response',
                  'id': requestId,
                  'op': operation,
                  'ok': true,
                  'data': <String, dynamic>{},
                },
                imageBytes,
              );
            } else {
              await channel.send(<String, dynamic>{
                'type': 'response',
                'id': requestId,
                'op': operation,
                'ok': ok,
                if (ok)
                  'data': <String, dynamic>{
                    'imageData': base64UrlEncode(
                      imageBytes,
                    ).replaceAll('=', ''),
                  },
              });
            }
          })().catchError(_logV2HandlerFailure),
        );
      } else {
        log.debug(
          'LAN unknown v2 op from $deviceId: $operation '
          '(type=${message['type']})',
        );
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': false,
          'error': 'unsupported_op',
        });
      }
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      try {
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': false,
          'error': 'handler_failed',
        });
      } on Object {
        // The socket is already gone; the receive loop exits on its own.
      }
    }
  }

  List<LanComputeExecutor> _effectiveComputeExecutors(
    LanComputeExecutorIdentity hostIdentity,
  ) {
    if (_computeExecutors.isNotEmpty) {
      return _computeExecutors;
    }
    if (!_registerDefaultComputeExecutors) {
      return const <LanComputeExecutor>[];
    }
    return <LanComputeExecutor>[
      LanOcrComputeExecutor(
        executorIdentity: hostIdentity,
        artifactStore: _computeArtifacts,
      ),
      LanTranslationComputeExecutor(
        executorIdentity: hostIdentity,
        artifactStore: _computeArtifacts,
      ),
    ];
  }

  Future<void> _handleV2ListGalleries(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.downloads)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'list_galleries',
        'ok': true,
        'data': const <String, dynamic>{
          'revision': '',
          'nextCursor': null,
          'galleries': <dynamic>[],
        },
      });
      return;
    }
    final List<LanSharedGallerySummary> summaries =
        _galleryListOverride?.call() ?? _localGallerySummaries();
    final String revision = summaries
        .map(
          (LanSharedGallerySummary gallery) =>
              '${gallery.gid}:${gallery.pageCount}',
        )
        .join('|');
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final int cursor = max(0, (params['cursor'] as num?)?.toInt() ?? 0);
    final int limit = ((params['limit'] as num?)?.toInt() ?? 50).clamp(1, 100);
    // A peer that already holds the latest revision and is starting a fresh
    // fetch (no cursor) needs nothing new. Mid-pagination (cursor > 0) must
    // keep serving the requested slice even when the revision is unchanged,
    // otherwise a host with more galleries than one page never finishes
    // listing.
    if (cursor == 0 && params['knownRevision'] == revision) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'list_galleries',
        'ok': true,
        'data':
            LanSharedGalleryPage(
              revision: revision,
              nextCursor: null,
              galleries: const [],
              incremental: true,
            ).toJson(),
      });
      return;
    }
    final int end = min(cursor + limit, summaries.length);
    final LanSharedGalleryPage page = LanSharedGalleryPage(
      revision: revision,
      nextCursor: end < summaries.length ? '$end' : null,
      galleries: summaries.sublist(cursor.clamp(0, summaries.length), end),
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'list_galleries',
      'ok': true,
      'data': page.toJson(),
    });
  }

  Future<void> _handleV2GalleryManifest(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    final String galleryUrl =
        (request['params'] as Map?)?['galleryUrl'] as String? ?? '';
    if (device == null ||
        !device.permissions.contains(LanSharePermission.downloads) ||
        galleryUrl.isEmpty) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'gallery_manifest',
        'ok': false,
      });
      return;
    }
    final LanGalleryManifest? manifest = await _buildGalleryManifest(
      galleryUrl,
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'gallery_manifest',
      'ok': manifest != null,
      if (manifest != null) 'data': manifest.toJson(),
    });
  }

  Future<void> _handleV2LoginState(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.loginState)) {
      log.warning(
        'LAN login_state denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'login_state',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final LanLoginStateSnapshot? snapshot = await lanUnifiedStateService
        .exportLoginState(sourceDeviceId: trustService.localDeviceId);
    log.info(
      'LAN login_state served to $deviceId: '
      '${snapshot == null ? 'no snapshot' : 'account ${snapshot.accountId}'}',
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'login_state',
      'ok': snapshot != null,
      if (snapshot != null)
        'data':
            LanUnifiedStatePayload(
              capability: 'loginStateV1',
              sourceDeviceId: trustService.localDeviceId,
              generatedAt: DateTime.now().toUtc(),
              loginState: snapshot,
            ).toJson(),
      if (snapshot == null) 'error': 'source_not_logged_in',
    });
  }

  /// Logs a v2 request-handler failure without letting the logger itself take
  /// down the session — `log.warning` is async and can throw when the log
  /// directory has not been initialized yet.
  void _logV2HandlerFailure(Object error) {
    unawaited(
      log
          .warning('LAN v2 handler failed: $error')
          .catchError((Object _) {}),
    );
  }

  Future<void> _handleV2ApplicationHistory(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.applicationHistory)) {
      log.warning(
        'LAN application_history denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'application_history',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final LanUnifiedStatePayload payload = await lanUnifiedStateService
        .exportHistory(sourceDeviceId: trustService.localDeviceId);
    log.info(
      'LAN application_history served to $deviceId: '
      '${payload.records.length} records',
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'application_history',
      'ok': true,
      'data': payload.toJson(),
    });
  }

  Future<void> _handleV2ApplicationSettings(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.applicationSettings)) {
      log.warning(
        'LAN application_settings denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'application_settings',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final LanApplicationSettingsPayload payload =
        await lanUnifiedStateService.exportApplicationSettings(
          sourceDeviceId: trustService.localDeviceId,
        );
    log.info(
      'LAN application_settings served to $deviceId: '
      '${payload.configs.length} configs',
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'application_settings',
      'ok': true,
      'data': payload.toJson(),
    });
  }

  /// Imports an application-history payload a peer pushed back after pulling,
  /// so both devices end up with both sides' histories.
  Future<void> _handleV2PushHistory(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.applicationHistory)) {
      log.warning(
        'LAN push_history denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_history',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    try {
      final LanUnifiedStatePayload payload = LanUnifiedStatePayload.fromJson(
        Map<String, dynamic>.from(
          request['params'] as Map? ?? const <String, dynamic>{},
        ),
      );
      final int imported = await lanUnifiedStateService.importHistory(payload);
      log.info(
        'LAN push_history imported from $deviceId: $imported records',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_history',
        'ok': true,
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_history',
        'ok': false,
        'error': 'import_failed',
      });
    }
  }

  /// Imports a login-state snapshot a trusted peer pushed so an unlogged
  /// device adopts the account even when the peer initiated the connection.
  Future<void> _handleV2PushLoginState(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.loginState)) {
      log.warning(
        'LAN push_login_state denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_login_state',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    try {
      final LanLoginStateSnapshot snapshot = LanLoginStateSnapshot.fromJson(
        Map<String, dynamic>.from(
          request['params'] as Map? ?? const <String, dynamic>{},
        ),
      );
      final LanLoginImportResult result = await lanUnifiedStateService
          .importLoginState(snapshot, sourceDeviceId: deviceId);
      log.info(
        'LAN push_login_state from $deviceId: ${result.outcome.name}',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_login_state',
        'ok': result.succeeded,
        if (!result.succeeded)
          'error': result.failureReason ?? 'import_failed',
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_login_state',
        'ok': false,
        'error': 'import_failed',
      });
    }
  }

  Future<void> _handleV2TranslationResult(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.translationResults)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'translation_result',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String sourceHash = params['sourceHash'] as String? ?? '';
    final String? persistentKey = params['persistentKey'] as String?;
    final String? targetLanguage = params['targetLanguage'] as String?;
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sourceHash)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'translation_result',
        'ok': false,
        'error': 'invalid_request',
      });
      return;
    }
    final LanSharedTranslationResult? resolved =
        await (_translationResultResolverOverride?.call(
              sourceHash,
              persistentKey,
              targetLanguage,
            ) ??
            _resolveLocalTranslationResult(
              sourceHash: sourceHash,
              persistentKey: persistentKey,
              targetLanguage: targetLanguage,
            ));
    if (resolved == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'translation_result',
        'ok': false,
        'error': 'not_found',
      });
      return;
    }
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'translation_result',
      'ok': true,
      'data': <String, dynamic>{
        'persistentKey': resolved.persistentKey,
        'result': resolved.result,
      },
    });
  }

  Future<void> _handleV2UploadTranslationResult(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.translationResults)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_translation_result',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String persistentKey = params['persistentKey'] as String? ?? '';
    final String sourceHash = params['sourceHash'] as String? ?? '';
    final String? targetLanguage = params['targetLanguage'] as String?;
    final Object? rawResult = params['result'];
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(persistentKey) ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(sourceHash) ||
        rawResult is! Map) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_translation_result',
        'ok': false,
        'error': 'invalid_request',
      });
      return;
    }
    try {
      final ImageTranslationResult parsed =
          ImageTranslationResult.successFromJson(
            Map<String, dynamic>.from(rawResult),
          );
      await imageTranslationService.storeSharedResult(
        persistentKey: persistentKey,
        sourceHash: sourceHash,
        targetLanguage: targetLanguage,
        result: parsed,
      );
      trustService.recordTrafficReceived(
        utf8.encode(jsonEncode(rawResult)).length,
        deviceId: deviceId,
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_translation_result',
        'ok': true,
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_translation_result',
        'ok': false,
        'error': 'store_failed',
      });
    }
  }

  Future<void> _handleV2FetchUrlImage(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        (!device.permissions.contains(LanSharePermission.imageCache) &&
            !device.permissions.contains(LanSharePermission.downloads))) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_url_image',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String rawUrl = params['url'] as String? ?? '';
    final bool forceRefresh = params['forceRefresh'] == true;
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ??
        extendedImageDiskCacheDirectory ??
        await getExtendedImageDiskCacheDirectory();
    if (rawUrl.trim().isEmpty || cacheDirectory == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_url_image',
        'ok': false,
        'error': 'invalid_request',
      });
      return;
    }
    final String effectiveUrl = effectiveEHImageUrl(rawUrl.trim());
    try {
      List<int>? bytes;
      if (!forceRefresh) {
        final File? existing = await findCompatibleImageCacheFile(
          directory: cacheDirectory,
          url: effectiveUrl,
        );
        if (existing != null && await existing.length() > 0) {
          bytes = await existing.readAsBytes();
        }
      }
      if (bytes == null || bytes.isEmpty) {
        bytes = await _downloadImageBytes(effectiveUrl);
        if (bytes != null && bytes.isNotEmpty) {
          final String cacheKey = normalizedImageCacheKey(effectiveUrl);
          final File target = File(path.join(cacheDirectory, cacheKey));
          await target.parent.create(recursive: true);
          final File temp = File(
            '${target.path}.lan-${DateTime.now().microsecondsSinceEpoch}',
          );
          try {
            await temp.writeAsBytes(bytes, flush: true);
            await temp.rename(target.path);
          } finally {
            if (await temp.exists()) {
              await temp.delete();
            }
          }
        }
      }
      if (bytes == null || bytes.isEmpty) {
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': 'fetch_url_image',
          'ok': false,
          'error': 'not_found',
        });
        return;
      }
      final String lower = effectiveUrl.toLowerCase();
      final String? mimeType =
          lower.contains('.png')
              ? 'image/png'
              : lower.contains('.webp')
              ? 'image/webp'
              : lower.contains('.gif')
              ? 'image/gif'
              : lower.contains('.avif')
              ? 'image/avif'
              : (lower.contains('.jpg') || lower.contains('.jpeg'))
              ? 'image/jpeg'
              : null;
      trustService.recordTrafficSent(bytes.length, deviceId: deviceId);
      if (channel.supportsBinaryFrames) {
        await channel.sendBinary(
          <String, dynamic>{
            'type': 'response',
            'id': requestId,
            'op': 'fetch_url_image',
            'ok': true,
            'data': <String, dynamic>{
              if (mimeType != null) 'mimeType': mimeType,
            },
          },
          bytes,
        );
      } else {
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': 'fetch_url_image',
          'ok': true,
          'data': <String, dynamic>{
            'imageData': base64UrlEncode(bytes).replaceAll('=', ''),
            if (mimeType != null) 'mimeType': mimeType,
          },
        });
      }
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_url_image',
        'ok': false,
        'error': 'fetch_failed',
      });
    }
  }

  Future<LanSharedTranslationResult?> _resolveLocalTranslationResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
  }) async {
    final ({String persistentKey, ImageTranslationResult result})? found =
        await imageTranslationService.findSharedResult(
          sourceHash: sourceHash,
          persistentKey: persistentKey,
          targetLanguage: targetLanguage,
        );
    if (found == null) {
      return null;
    }
    return LanSharedTranslationResult(
      persistentKey: found.persistentKey,
      result: found.result.toJson(),
    );
  }

  Future<void> _handleV2ComputePutArtifact(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
    _LanComputeSessionArtifacts sessionArtifacts, {
    Uint8List? binaryPayload,
  }) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String kindWire = params['kind'] as String? ?? '';
    final String hash = params['hash'] as String? ?? '';
    final String encoded = params['data'] as String? ?? '';
    final bool hasBinary = binaryPayload != null && binaryPayload.isNotEmpty;
    final LanComputeArtifactKind? kind = LanComputeArtifactKind.values
        .where((LanComputeArtifactKind item) => item.wireName == kindWire)
        .firstOrNull;
    if (kind == null ||
        !RegExp(r'^[0-9a-f]{64}$').hasMatch(hash) ||
        (!hasBinary && encoded.isEmpty)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_put_artifact',
        'ok': false,
        'error': 'invalid_artifact',
      });
      return;
    }
    final LanSharePermission requiredPermission =
        kind == LanComputeArtifactKind.image
            ? LanSharePermission.ocrCompute
            : LanSharePermission.translationCompute;
    if (device == null || !device.permissions.contains(requiredPermission)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_put_artifact',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final List<int> bytes = hasBinary ? binaryPayload : _decodeBytes(encoded);
    if (!sessionArtifacts.canUpload(hash, bytes.length)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_put_artifact',
        'ok': false,
        'error': 'quota_exceeded',
      });
      return;
    }
    final bool stored = _computeArtifacts.put(
      kind: kind,
      expectedHash: hash,
      bytes: bytes,
    );
    if (stored) {
      sessionArtifacts.recordReadable(
        hash,
        kind,
        bytes.length,
        uploadedByPeer: true,
      );
      trustService.recordTrafficReceived(bytes.length, deviceId: deviceId);
    }
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'compute_put_artifact',
      'ok': stored,
      if (!stored) 'error': 'hash_or_size_invalid',
    });
  }

  Future<void> _handleV2ComputeGetArtifact(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
    _LanComputeSessionArtifacts sessionArtifacts,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String hash = params['hash'] as String? ?? '';
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_get_artifact',
        'ok': false,
        'error': 'invalid_artifact',
      });
      return;
    }
    final LanSharePermission? requiredPermission = sessionArtifacts
        .requiredPermissionFor(hash);
    if (requiredPermission == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_get_artifact',
        'ok': false,
        'error': 'not_found',
      });
      return;
    }
    if (device == null || !device.permissions.contains(requiredPermission)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_get_artifact',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Uint8List? bytes = _computeArtifacts.get(hash);
    if (bytes == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_get_artifact',
        'ok': false,
        'error': 'not_found',
      });
      return;
    }
    if (channel.supportsBinaryFrames) {
      await channel.sendBinary(
        <String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': 'compute_get_artifact',
          'ok': true,
          'data': <String, dynamic>{'hash': hash},
        },
        bytes,
      );
    } else {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'compute_get_artifact',
        'ok': true,
        'data': <String, dynamic>{
          'hash': hash,
          'data': _encodeBytes(bytes),
        },
      });
    }
    trustService.recordTrafficSent(bytes.length, deviceId: deviceId);
  }

  /// Commands this device to download a gallery on behalf of a trusted peer —
  /// the LAN "remote download" path, so an offline phone can queue a download
  /// that runs on the logged-in desktop host.
  Future<void> _handleV2DownloadGallery(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.downloads)) {
      log.warning(
        'LAN download_gallery denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'download_gallery',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final int? gid = (params['gid'] as num?)?.toInt();
    final String galleryUrl = params['galleryUrl'] as String? ?? '';
    if (gid == null || galleryUrl.isEmpty) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'download_gallery',
        'ok': false,
        'error': 'invalid_gallery',
      });
      return;
    }
    try {
      final detail =
          ((params['pageCount'] as num?)?.toInt() ?? 0) <= 0
              ? await ehRequest.requestDetailPage(
                galleryUrl: galleryUrl,
                thumbnailsPageIndex: 0,
                parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
              )
              : null;
      final GalleryDownloadRequest gallery = GalleryDownloadRequest(
        gid: gid,
        token: params['token'] as String? ?? '',
        title: params['title'] as String? ?? 'Gallery $gid',
        category: params['category'] as String? ?? '',
        pageCount:
            detail?.galleryDetails.pageCount ??
            (params['pageCount'] as num).toInt(),
        galleryUrl: galleryUrl,
        uploader: params['uploader'] as String?,
        publishTime: params['publishTime'] as String? ?? '',
        downloadOriginalImage:
            params['downloadOriginalImage'] as bool? ??
            downloadSetting.downloadOriginalImageByDefault.value,
        sortOrder: 0,
        group: downloadSetting.defaultGalleryGroup.value ?? '',
        priority: GalleryDownloadService.defaultDownloadGalleryPriority,
        tags:
            (params['tags'] as List? ?? const <dynamic>[])
                .whereType<String>()
                .join(', '),
        tagRefreshTime: DateTime.now().toString(),
      );
      await galleryDownloadService.downloadGallery(gallery);
      galleryDownloadService.remoteDownloadSources[gid] =
          trustService.deviceById(deviceId)?.displayName ?? deviceId;
      log.info(
        'LAN remote download started for $deviceId: gid $gid '
        '"${gallery.title}"',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'download_gallery',
        'ok': true,
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'download_gallery',
        'ok': false,
        'error': 'download_failed',
      });
    }
  }

  /// Stores a cache file a peer pushed so this device can serve it later
  /// (the "move cache to server" flow). The peer sends the cache key and the
  /// file bytes; the host writes them into its own image cache directory.
  Future<void> _handleV2UploadCache(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.imageCache)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String key = params['key'] as String? ?? '';
    final List<int> bytes = _decodeBytes(params['data'] as String? ?? '');
    final String imagePageHref = params['imagePageHref'] as String? ?? '';
    final Object? rawImage = params['image'];
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ??
        extendedImageDiskCacheDirectory ??
        await getExtendedImageDiskCacheDirectory();
    if (key.isEmpty ||
        key.contains('/') ||
        key.contains('..') ||
        bytes.isEmpty ||
        cacheDirectory == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': false,
        'error': 'invalid_cache',
      });
      return;
    }
    GalleryImage? indexedImage;
    if (imagePageHref.isNotEmpty || rawImage != null) {
      try {
        if (imagePageHref.isEmpty || rawImage is! Map) {
          throw const FormatException('Incomplete cache index');
        }
        final Map<String, dynamic> safeImage = Map<String, dynamic>.from(
          rawImage,
        )..['path'] = null;
        indexedImage = GalleryImage.fromJson(safeImage);
        final String canonicalPage = _canonicalImagePageKey(imagePageHref);
        final String expectedKey = normalizedImageCacheKey(
          effectiveEHImageUrl(indexedImage.url),
        );
        if (canonicalPage.isEmpty || expectedKey != key) {
          throw const FormatException('Cache index does not match key');
        }
      } on Object {
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': 'upload_cache',
          'ok': false,
          'error': 'invalid_cache',
        });
        return;
      }
    }
    try {
      final File target = File(path.join(cacheDirectory, key));
      await target.parent.create(recursive: true);
      final File temporary = File(
        '${target.path}.lan-${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        await temporary.writeAsBytes(bytes, flush: true);
        await temporary.rename(target.path);
      } finally {
        if (await temporary.exists()) {
          await temporary.delete();
        }
      }
      if (indexedImage != null) {
        await recordImagePage(
          imagePageHref,
          indexedImage,
          requirePersistence: true,
        );
      }
      log.info('LAN cache uploaded from $deviceId: $key ${bytes.length} bytes');
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': true,
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': false,
        'error': 'upload_failed',
      });
    }
  }

  Future<void> _handleV2Image(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null) {
      await channel.send(<String, dynamic>{
        'type': 'image_miss',
        'id': requestId,
      });
      return;
    }
    final bool allowCache = device.permissions.contains(
      LanSharePermission.imageCache,
    );
    final bool allowDownloads = device.permissions.contains(
      LanSharePermission.downloads,
    );
    if (!allowCache && !allowDownloads) {
      await channel.send(<String, dynamic>{
        'type': 'image_miss',
        'id': requestId,
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String href = params['href'] as String? ?? '';
    final String galleryUrl = params['galleryUrl'] as String? ?? '';
    final int? pageIndex = (params['pageIndex'] as num?)?.toInt();
    LanSharedImage? shared;
    if (allowCache) {
      try {
        shared =
            await (_imageCacheResolverOverride?.call(href) ??
                _resolveLocalImageCache(href));
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    if ((shared == null || shared.bytes.isEmpty) &&
        allowDownloads &&
        galleryUrl.isNotEmpty &&
        pageIndex != null) {
      shared =
          await (_downloadResolverOverride?.call(galleryUrl, pageIndex) ??
              _resolveLocalDownload(galleryUrl, pageIndex));
    }
    if (shared == null || shared.bytes.isEmpty) {
      log.debug(
        'LAN image miss for $deviceId: $href '
        '(gallery=$galleryUrl page=$pageIndex)',
      );
      await channel.send(<String, dynamic>{
        'type': 'image_miss',
        'id': requestId,
      });
      return;
    }
    await channel.send(<String, dynamic>{
      'type': 'image_begin',
      'id': requestId,
      'image': shared.image,
      'byteLength': shared.bytes.length,
    });
    for (
      int offset = 0, chunkIndex = 0;
      offset < shared.bytes.length;
      offset += LanProtocolV2.maxImageChunkBytes, chunkIndex++
    ) {
      final int end = min(
        offset + LanProtocolV2.maxImageChunkBytes,
        shared.bytes.length,
      );
      await channel.send(<String, dynamic>{
        'type': 'image_chunk',
        'id': requestId,
        'index': chunkIndex,
        'final': end == shared.bytes.length,
        'data': _encodeBytes(shared.bytes.sublist(offset, end)),
      });
    }
    trustService.recordTrafficSent(shared.bytes.length, deviceId: deviceId);
    log.debug(
      'LAN image served to $deviceId: $href ${shared.bytes.length} bytes',
    );
  }

  Future<LanGalleryManifest?> _buildGalleryManifest(String galleryUrl) async {
    final GalleryDownloadedData? gallery = _findDownloadedGallery(galleryUrl);
    if (gallery == null) {
      return null;
    }
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gallery.gid];
    if (info == null) {
      return null;
    }
    final List<LanGalleryManifestPage> pages = [];
    for (int index = 0; index < info.imageHrefs.length; index++) {
      final GalleryThumbnail? thumbnail = info.imageHrefs[index];
      if (thumbnail != null) {
        pages.add(
          LanGalleryManifestPage(pageIndex: index, thumbnail: thumbnail),
        );
      }
    }
    return LanGalleryManifest(
      galleryUrl: gallery.galleryUrl,
      pageCount: gallery.pageCount,
      thumbnailsCountPerPage: info.thumbnailsCountPerPage,
      pages: pages,
    );
  }

  /// Builds gallery summaries from this device's downloaded-gallery catalog.
  List<LanSharedGallerySummary> _localGallerySummaries() => [
    for (final GalleryDownloadInfo gallery in galleryDownloadService.galleries)
      LanSharedGallerySummary(
        deviceId: trustService.localDeviceId,
        deviceName: trustService.localDisplayName,
        gid: gallery.gid,
        token: gallery.token,
        title: gallery.title,
        galleryUrl: gallery.galleryUrl,
        pageCount: gallery.pageCount,
        category: gallery.category,
        publishTime: gallery.publishTime,
        coverUrl: _coverUrlFor(gallery.gid),
      ),
  ];

  /// The URL of a downloaded gallery's first image, used as a cover hint.
  String? _coverUrlFor(int gid) {
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gid];
    if (info == null) {
      return null;
    }
    final GalleryImage? image = info.coverImage;
    if (image != null && image.downloadStatus == DownloadStatus.downloaded) {
      return image.url;
    }
    return null;
  }

  Future<LanSharedImage?> _resolveLocalImageCache(String href) async {
    GalleryImage? image = _imagePageManifest[_canonicalImagePageKey(href)];
    if (image == null) {
      final pageUrl = GalleryImagePageUrl.tryParse(href);
      final bool isHost =
          advancedSetting.lanServerMode.value ||
          advancedSetting.lanActAsServer.value;
      if (pageUrl == null ||
          (!isHost && !await ehRequest.hasCachedImagePage(pageUrl.url))) {
        return null;
      }
      image = await ehRequest.requestImagePage<GalleryImage>(
        pageUrl.url,
        parser: EHSpiderParser.imagePage2GalleryImage,
      );
      await recordImagePage(href, image);
    }
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory;
    if (cacheDirectory == null) {
      return null;
    }
    final String effectiveUrl = effectiveEHImageUrl(image.url);
    final File? file = await findCompatibleImageCacheFile(
      directory: cacheDirectory,
      url: effectiveUrl,
    );
    if (file != null) {
      log.debug('LAN image cache hit: ${_canonicalImagePageKey(href)}');
      return LanSharedImage(
        image: image.toJson(),
        bytes: await file.readAsBytes(),
      );
    }
    // Host mode: this device is the storage for browsing peers. Download the
    // missing image and cache it HERE, so the peer keeps no cache of its own
    // and later requests for the same page hit without the network.
    if (advancedSetting.lanServerMode.value ||
        advancedSetting.lanActAsServer.value) {
      final List<int>? bytes = await _downloadImageBytes(effectiveUrl);
      if (bytes != null && bytes.isNotEmpty) {
        final String cacheKey = normalizedImageCacheKey(effectiveUrl);
        final File target = File(path.join(cacheDirectory, cacheKey));
        try {
          await target.parent.create(recursive: true);
          // Write atomically (temp + rename) so a concurrent reader of the
          // same cache file — e.g. the host's own extended_image while it
          // renders the same page — never observes a torn file.
          final File temporary = File(
            '${target.path}.lan-${DateTime.now().microsecondsSinceEpoch}',
          );
          try {
            await temporary.writeAsBytes(bytes, flush: true);
            await temporary.rename(target.path);
          } finally {
            if (await temporary.exists()) {
              await temporary.delete();
            }
          }
          log.debug('LAN server mode cached: ${_canonicalImagePageKey(href)}');
          return LanSharedImage(image: image.toJson(), bytes: bytes);
        } on Object catch (error, stack) {
          log.warning('LAN server mode cache write failed: $error');
          log.trace(stack);
        }
      }
    }
    log.debug('LAN image cache miss: ${_canonicalImagePageKey(href)}');
    return null;
  }

  /// Fetches an image's bytes over the network (used by server mode to pull a
  /// missing image into this device's cache).
  Future<List<int>?> _downloadImageBytes(String url) async {
    try {
      final ExtendedNetworkImageProvider provider =
          ExtendedNetworkImageProvider(
            url,
            cache: false,
            retries: 1,
            printError: false,
          );
      return await provider.getNetworkImageData();
    } on Object catch (error, stack) {
      log.warning('LAN server mode image download failed: $error');
      log.trace(stack);
      return null;
    }
  }

  /// Serves a page from the host's downloaded gallery: locates the gallery by
  /// its URL, reads the downloaded file for [pageIndex], and returns it with
  /// the host's private download path stripped.
  Future<LanSharedImage?> _resolveLocalDownload(
    String galleryUrl,
    int pageIndex,
  ) async {
    final GalleryDownloadedData? gallery = _findDownloadedGallery(galleryUrl);
    if (gallery == null) {
      return null;
    }
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gallery.gid];
    if (info == null || pageIndex < 0 || pageIndex >= info.pageCount) {
      return null;
    }
    final GalleryImage? image = await info.imageAt(pageIndex);
    if (image == null ||
        image.downloadStatus != DownloadStatus.downloaded ||
        image.path == null ||
        image.path!.isEmpty) {
      return null;
    }
    final File file = File(
      DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
        image.path!,
      ),
    );
    if (!await file.exists()) {
      log.debug('LAN download miss: $galleryUrl #$pageIndex');
      return null;
    }
    log.debug('LAN download hit: $galleryUrl #$pageIndex');
    return LanSharedImage(
      // The peer must treat the image as a plain online image, not inherit the
      // host's on-disk path. `copyWith(path: null)` keeps the old path
      // (`path ?? this.path`), so strip it from the serialized map explicitly.
      image:
          image
              .copyWith(downloadStatus: DownloadStatus.none)
              .toJson()
            ..['path'] = null,
      bytes: await file.readAsBytes(),
    );
  }

  GalleryDownloadedData? _findDownloadedGallery(String galleryUrl) {
    final String normalized = _normalizeGalleryUrl(galleryUrl);
    for (final GalleryDownloadInfo info in galleryDownloadService.galleries) {
      final GalleryDownloadedData gallery = info.toGalleryDownloadedData();
      if (_normalizeGalleryUrl(gallery.galleryUrl) == normalized ||
          (gallery.oldVersionGalleryUrl != null &&
              _normalizeGalleryUrl(gallery.oldVersionGalleryUrl!) ==
                  normalized)) {
        return gallery;
      }
    }
    return null;
  }

  String _normalizeGalleryUrl(String value) =>
      value.trim().replaceFirst(RegExp(r'/+$'), '');

  String _canonicalImagePageKey(String href) {
    final Uri uri = Uri.parse(href);
    return uri.path;
  }

  File get _imagePageManifestFile =>
      File(path.join(pathService.jhLanDir.path, 'image-cache-manifest.json'));

  Future<void> _loadImagePageManifest() async {
    final File file = _imagePageManifestFile;
    if (!await file.exists()) {
      return;
    }
    try {
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is Map) {
        for (final MapEntry<dynamic, dynamic> entry in decoded.entries) {
          if (entry.key is String && entry.value is Map) {
            _imagePageManifest[entry.key as String] = GalleryImage.fromJson(
              Map<String, dynamic>.from(entry.value as Map),
            );
          }
        }
      }
    } on Object catch (error) {
      log.warning('Load LAN image cache manifest failed: $error');
    }
  }

  Future<void> _saveImagePageManifest() async {
    final File file = _imagePageManifestFile;
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode(
        _imagePageManifest.map((key, value) => MapEntry(key, value.toJson())),
      ),
      flush: true,
    );
  }

  Future<Map<String, dynamic>> _postJson(
    LanDiscoveredPeer peer,
    String path,
    Map<String, dynamic> body, {
    required Duration timeout,
  }) async {
    final List<String> hosts =
        peer.candidateHosts.isNotEmpty
            ? <String>{peer.host, ...peer.candidateHosts}.toList()
            : <String>[peer.host];
    Object? lastError;
    StackTrace? lastStack;
    for (final String host in hosts) {
      final HttpClient client =
          HttpClient()..connectionTimeout = const Duration(seconds: 10);
      try {
        final Uri uri = Uri(
          scheme: 'http',
          host: host,
          port: peer.port,
          path: path,
        );
        final HttpClientRequest request = await client
            .postUrl(uri)
            .timeout(const Duration(seconds: 10));
        request.headers.contentType = ContentType.json;
        request.write(jsonEncode(body));
        final HttpClientResponse response = await request.close().timeout(
          timeout,
        );
        final dynamic decoded = await _readClientJson(response);
        if (response.statusCode != HttpStatus.ok || decoded is! Map) {
          throw HttpException(
            'LAN request failed with ${response.statusCode}',
            uri: uri,
          );
        }
        return Map<String, dynamic>.from(decoded);
      } on Object catch (error, stack) {
        lastError = error;
        lastStack = stack;
        if (error is HttpException || error is FormatException) {
          rethrow;
        }
      } finally {
        client.close(force: true);
      }
    }
    Error.throwWithStackTrace(
      lastError ?? const HttpException('LAN request failed'),
      lastStack ?? StackTrace.current,
    );
  }

  Future<Map<String, dynamic>> _readJson(HttpRequest request) async {
    if (request.contentLength > _maxRequestBytes) {
      throw const HttpException('LAN request is too large');
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in request) {
      bytes.add(chunk);
      if (bytes.length > _maxRequestBytes) {
        throw const HttpException('LAN request is too large');
      }
    }
    final dynamic decoded = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (decoded is! Map) {
      throw const FormatException('LAN request must be a JSON object');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<dynamic> _readClientJson(HttpClientResponse response) async {
    final BytesBuilder bytes = BytesBuilder(copy: false);
    await for (final List<int> chunk in response) {
      bytes.add(chunk);
      if (bytes.length > _maxRequestBytes) {
        throw const HttpException('LAN response is too large');
      }
    }
    return jsonDecode(utf8.decode(bytes.takeBytes()));
  }

  Future<Map<String, dynamic>> _nextSocketJson(
    StreamIterator<dynamic> iterator,
  ) async {
    final bool hasNext = await iterator.moveNext().timeout(
      const Duration(seconds: 10),
    );
    if (!hasNext || iterator.current is! String) {
      throw const FormatException('Invalid LAN socket message');
    }
    final String message = iterator.current as String;
    if (utf8.encode(message).length > _maxRequestBytes) {
      throw const FormatException('LAN socket message is too large');
    }
    final dynamic decoded = jsonDecode(message);
    if (decoded is! Map) {
      throw const FormatException('Invalid LAN socket message');
    }
    return Map<String, dynamic>.from(decoded);
  }

  Future<void> _sendJson(
    HttpResponse response,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.contentType = ContentType.json;
    response.write(jsonEncode(body));
    await response.close();
  }

  Map<String, dynamic> _localIdentityJson() => {
    'deviceId': trustService.localDeviceId,
    'displayName': trustService.localDisplayName,
    'identityPublicKey': trustService.localIdentityPublicKey,
    'identityFingerprint': trustService.localIdentityFingerprint,
    'protocolVersion': protocolVersion,
  };

  Future<bool> _verifySignature({
    required String publicKey,
    required List<int> message,
    required List<int> signature,
  }) async {
    try {
      if (signature.length != 64) {
        return false;
      }
      final SimplePublicKey key = SimplePublicKey(
        _decodeBytes(publicKey),
        type: KeyPairType.ed25519,
      );
      return await Ed25519().verify(
        message,
        signature: Signature(signature, publicKey: key),
      );
    } on Object {
      return false;
    }
  }

  bool _isLocalNetworkAddress(InternetAddress address) {
    if (address.isLoopback) {
      return true;
    }
    final Uint8List raw = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      return raw[0] == 10 ||
          (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31) ||
          (raw[0] == 192 && raw[1] == 168) ||
          (raw[0] == 169 && raw[1] == 254);
    }
    return (raw[0] & 0xfe) == 0xfc ||
        (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80);
  }

  String _randomBase64Url(int byteCount) => _encodeBytes(
    List<int>.generate(
      byteCount,
      (_) => _secureRandom.nextInt(256),
      growable: false,
    ),
  );

  List<int> _randomBytes(int byteCount) => List<int>.generate(
    byteCount,
    (_) => _secureRandom.nextInt(256),
    growable: false,
  );

  String _encodeBytes(List<int> bytes) =>
      base64UrlEncode(bytes).replaceAll('=', '');

  List<int> _decodeBytes(String value) =>
      base64Url.decode(base64Url.normalize(value));

  List<int> _v2Transcript(
    Map<String, dynamic> clientHello,
    Map<String, dynamic> serverHello,
  ) => utf8.encode(
    LanProtocolV2.canonicalJson(<String, dynamic>{
      'client': clientHello,
      'server': serverHello,
    }),
  );
}

class _LanV2SocketChannel {
  final WebSocket socket;
  final StreamIterator<dynamic> iterator;
  final LanSecureSession secureSession;
  final bool supportsBinaryFrames;
  Future<void> _sendTail = Future<void>.value();

  _LanV2SocketChannel({
    required this.socket,
    required this.iterator,
    required this.secureSession,
    this.supportsBinaryFrames = false,
  });

  Future<void> send(Map<String, dynamic> payload) {
    final Future<void> next = _sendTail.then((_) async {
      final List<Map<String, dynamic>> records =
          await secureSession.encryptChunked(payload);
      for (final Map<String, dynamic> record in records) {
        socket.add(jsonEncode(record));
      }
    });
    _sendTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> sendBinary(Map<String, dynamic> meta, List<int> payload) {
    final Future<void> next = _sendTail.then((_) async {
      final List<Uint8List> frames = await secureSession.encryptBinaryChunked(
        meta,
        payload,
      );
      for (final Uint8List frame in frames) {
        socket.add(frame);
      }
    });
    _sendTail = next.catchError((Object _) {});
    return next;
  }

  Future<({Map<String, dynamic> meta, Uint8List? payload})?>
  receiveFrame() async {
    while (true) {
      if (!await iterator.moveNext()) {
        return null;
      }
      final dynamic current = iterator.current;
      if (current is List<int>) {
        final LanBinaryEnvelope? env = await secureSession.decryptBinaryFrame(
          current is Uint8List ? current : Uint8List.fromList(current),
        );
        if (env != null) {
          return (meta: env.meta, payload: env.payload);
        }
        continue;
      }
      if (current is! String) {
        throw const FormatException('LAN v2 record must be JSON text or binary');
      }
      final dynamic decoded = jsonDecode(current);
      if (decoded is! Map) {
        throw const FormatException('LAN v2 record must be an object');
      }
      final Map<String, dynamic>? payload = await secureSession.decrypt(
        Map<String, dynamic>.from(decoded),
      );
      if (payload != null) {
        return (meta: payload, payload: null);
      }
    }
  }

  Future<Map<String, dynamic>?> receive() async {
    final ({Map<String, dynamic> meta, Uint8List? payload})? frame =
        await receiveFrame();
    return frame?.meta;
  }
}

class _WebSocketLanPeerSession
    implements
        LanPeerSession,
        LanGalleryManifestSession,
        LanIndexedCacheSession,
        LanUnifiedStateSession,
        LanApplicationSettingsSession,
        LanTranslationResultsSession,
        LanComputeArtifactSession,
        LanComputeSession,
        LanModelManagementSession {
  final WebSocket _socket;
  final StreamIterator<dynamic> _iterator;
  final bool _supportsImageCache;
  final Set<String> _capabilities;
  final void Function(int bytes) _onBytesReceived;
  final Completer<void> _closed = Completer<void>();
  final LanPendingRequestRegistry<LanSharedImage?> _pending;
  final LanPendingRequestRegistry<List<LanSharedGallerySummary>>
  _pendingListGalleries;
  final LanPendingRequestRegistry<LanSharedGalleryPage> _pendingGalleryPages;
  final LanPendingRequestRegistry<LanGalleryManifest?> _pendingManifests;
  final LanPendingRequestRegistry<LanUnifiedStatePayload?> _pendingUnifiedState;
  final LanPendingRequestRegistry<LanApplicationSettingsPayload?>
      _pendingApplicationSettings;
  final LanPendingRequestRegistry<LanSharedTranslationResult?>
      _pendingTranslationResults;
  final LanPendingRequestRegistry<List<int>?> _pendingComputeArtifacts;
  final LanPendingRequestRegistry<List<Map<String, dynamic>>?>
      _pendingRemoteModels;
  final LanPendingRequestRegistry<List<int>?> _pendingRemoteTts;
  final LanPendingRequestRegistry<List<int>?> _pendingRemoteSuperResolve;
  final LanPendingRequestRegistry<({List<int> bytes, String? mimeType})?>
      _pendingUrlImages;
  final LanPendingRequestRegistry<({List<int> bytes, bool embedded})?>
      _pendingRemoteInpaint;
  final LanPendingRequestRegistry<bool> _pendingDownloads;
  final LanPendingRequestRegistry<bool> _pendingUploads;
  final LanSecureSession? _secureSession;
  final _LanV2SocketChannel? _secureChannel;
  final Future<void> Function(
    Map<String, dynamic> message,
    Uint8List? binaryPayload,
    _LanV2SocketChannel channel,
  )?
  _onIncomingRequest;
  final Future<void> Function(
    Map<String, dynamic> message,
    _LanV2SocketChannel channel,
  )?
  _onIncomingComputeEnvelope;
  late final LanComputeClientRuntime _computeRuntime;
  int _nextRequestId = 0;
  String? _pendingBinaryRequestId;
  Map<String, dynamic>? _pendingBinaryImage;
  final Map<String, _LanImageAssembly> _pendingSecureImages = {};
  Future<void> _secureSendTail = Future<void>.value();

  _WebSocketLanPeerSession(
    this._socket,
    this._iterator, {
    required void Function(int bytes) onBytesReceived,
    required bool supportsImageCache,
    required Set<String> capabilities,
    required LanTimerScheduler timerScheduler,
    LanSecureSession? secureSession,
    _LanV2SocketChannel? secureChannel,
    Future<void> Function(
      Map<String, dynamic> message,
      Uint8List? binaryPayload,
      _LanV2SocketChannel channel,
    )?
    onIncomingRequest,
    Future<void> Function(
      Map<String, dynamic> message,
      _LanV2SocketChannel channel,
    )?
    onIncomingComputeEnvelope,
  }) : _supportsImageCache = supportsImageCache,
       _capabilities = Set.unmodifiable(capabilities),
       _onBytesReceived = onBytesReceived,
       _secureSession = secureSession,
       _secureChannel = secureChannel,
       _onIncomingRequest = onIncomingRequest,
       _onIncomingComputeEnvelope = onIncomingComputeEnvelope,
       _pending = LanPendingRequestRegistry<LanSharedImage?>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.pendingRequestTimeout,
       ),
       _pendingListGalleries =
           LanPendingRequestRegistry<List<LanSharedGallerySummary>>(
             timerScheduler: timerScheduler,
             timeout: LanSharingRuntime.pendingRequestTimeout,
           ),
       _pendingGalleryPages = LanPendingRequestRegistry<LanSharedGalleryPage>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.pendingRequestTimeout,
       ),
       _pendingManifests = LanPendingRequestRegistry<LanGalleryManifest?>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.pendingRequestTimeout,
       ),
       _pendingUnifiedState =
           LanPendingRequestRegistry<LanUnifiedStatePayload?>(
             timerScheduler: timerScheduler,
             timeout: LanSharingRuntime.pendingRequestTimeout,
           ),
       _pendingApplicationSettings =
           LanPendingRequestRegistry<LanApplicationSettingsPayload?>(
             timerScheduler: timerScheduler,
             timeout: LanSharingRuntime.pendingRequestTimeout,
           ),
       _pendingTranslationResults =
           LanPendingRequestRegistry<LanSharedTranslationResult?>(
             timerScheduler: timerScheduler,
             timeout: LanSharingRuntime.pendingRequestTimeout,
           ),
       _pendingComputeArtifacts = LanPendingRequestRegistry<List<int>?>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.uploadRequestTimeout,
       ),
       _pendingRemoteModels =
           LanPendingRequestRegistry<List<Map<String, dynamic>>?>(
             timerScheduler: timerScheduler,
             timeout: const Duration(seconds: 10),
           ),
       _pendingRemoteTts = LanPendingRequestRegistry<List<int>?>(
         timerScheduler: timerScheduler,
         timeout: const Duration(seconds: 180),
       ),
       _pendingRemoteSuperResolve = LanPendingRequestRegistry<List<int>?>(
         timerScheduler: timerScheduler,
         timeout: const Duration(seconds: 60),
       ),
       _pendingUrlImages = LanPendingRequestRegistry<
         ({List<int> bytes, String? mimeType})?
       >(
         timerScheduler: timerScheduler,
         timeout: const Duration(seconds: 30),
       ),
       _pendingRemoteInpaint = LanPendingRequestRegistry<
         ({List<int> bytes, bool embedded})?
       >(
         timerScheduler: timerScheduler,
         timeout: const Duration(seconds: 120),
       ),
       _pendingDownloads = LanPendingRequestRegistry<bool>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.pendingRequestTimeout,
       ),
       _pendingUploads = LanPendingRequestRegistry<bool>(
         timerScheduler: timerScheduler,
         timeout: LanSharingRuntime.uploadRequestTimeout,
       ) {
    _computeRuntime = LanComputeClientRuntime(
      peerSupportsCompute: _capabilities.contains(
        LanComputeRuntime.sessionCapability,
      ),
      send:
          (LanComputeMessage message) =>
              _sendSecure(LanComputeRuntime.envelope(message)),
      timerScheduler: _LanComputeTimerSchedulerAdapter(timerScheduler),
    );
    unawaited(_drain());
  }

  @override
  Future<void> get closed => _closed.future;

  Future<void> _drain() async {
    Object? failure;
    try {
      while (await _iterator.moveNext()) {
        final dynamic message = _iterator.current;
        if (_secureSession != null) {
          if (message is List<int>) {
            final LanBinaryEnvelope? env = await _secureSession
                .decryptBinaryFrame(
                  message is Uint8List ? message : Uint8List.fromList(message),
                );
            if (env != null) {
              await _handleSecureMessage(env.meta, binaryPayload: env.payload);
            }
            continue;
          }
          if (message is! String) {
            throw const FormatException(
              'LAN v2 response must be JSON text or binary',
            );
          }
          final dynamic decoded = jsonDecode(message);
          if (decoded is! Map) {
            throw const FormatException('LAN v2 response record is invalid');
          }
          final Map<String, dynamic>? payload = await _secureSession.decrypt(
            Map<String, dynamic>.from(decoded),
          );
          if (payload != null) {
            await _handleSecureMessage(payload);
          }
          continue;
        }
        if (message is List<int>) {
          final String? id = _pendingBinaryRequestId;
          final Map<String, dynamic>? image = _pendingBinaryImage;
          _pendingBinaryRequestId = null;
          _pendingBinaryImage = null;
          if (id != null && image != null) {
            final bool completed = _pending.complete(
              id,
              LanSharedImage(image: image, bytes: message),
            );
            if (completed) {
              _onBytesReceived(message.length);
            }
          }
          continue;
        }
        if (message is! String) {
          continue;
        }
        final dynamic decoded = jsonDecode(message);
        if (decoded is! Map) {
          continue;
        }
        final String id = decoded['id'] as String? ?? '';
        if (decoded['type'] == 'cache_image_miss') {
          _pending.complete(id, null);
        } else if (decoded['type'] == 'cache_image_hit' &&
            decoded['image'] is Map) {
          _pendingBinaryRequestId = id;
          _pendingBinaryImage = Map<String, dynamic>.from(
            decoded['image'] as Map,
          );
        } else if (decoded['type'] == 'list_galleries_result' &&
            decoded['galleries'] is List) {
          _pendingListGalleries.complete(
            id,
            (decoded['galleries'] as List)
                .whereType<Map>()
                .map(
                  (dynamic gallery) => LanSharedGallerySummary.fromJson(
                    Map<String, dynamic>.from(gallery as Map),
                  ),
                )
                .toList(),
          );
        }
      }
    } on Object catch (error, stack) {
      failure = error;
      _logWarningSafe('LAN client session read ended with error: $error');
      unawaited(log.trace(stack).catchError((Object _) {}));
    } finally {
      await _iterator.cancel();
      _pending.completeAll(null);
      _pendingListGalleries.completeAll(const <LanSharedGallerySummary>[]);
      _pendingGalleryPages.completeAll(
        const LanSharedGalleryPage(
          revision: '',
          nextCursor: null,
          galleries: <LanSharedGallerySummary>[],
        ),
      );
      _pendingManifests.completeAll(null);
      _pendingUnifiedState.completeAll(null);
      _pendingApplicationSettings.completeAll(null);
      _pendingTranslationResults.completeAll(null);
      _pendingComputeArtifacts.completeAll(null);
      _pendingRemoteModels.completeAll(null);
      _pendingRemoteTts.completeAll(null);
      _pendingRemoteSuperResolve.completeAll(null);
      _pendingUrlImages.completeAll(null);
      _pendingRemoteInpaint.completeAll(null);
      _pendingDownloads.completeAll(false);
      _pendingUploads.completeAll(false);
      await _computeRuntime.close();
      _secureSession?.close();
      _logWarningSafe(
        failure == null
            ? 'LAN client session read loop ended'
            : 'LAN client session closed after error: $failure',
      );
      if (!_closed.isCompleted) {
        _closed.complete();
      }
    }
  }

  /// Logs a warning without letting the logger take down the receive loop —
  /// `log.warning` is async and can throw before the log directory is ready.
  void _logWarningSafe(String message) {
    unawaited(log.warning(message).catchError((Object _) {}));
  }

  @override
  Future<LanSharedImage?> requestImageCache(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
  }) {
    if (!_supportsImageCache) {
      return Future<LanSharedImage?>.value();
    }
    final String id = '${++_nextRequestId}';
    final Future<LanSharedImage?> future = _pending.register(
      id,
      timeoutValue: null,
      onTimeout: () {
        if (_pendingBinaryRequestId == id) {
          _pendingBinaryRequestId = null;
          _pendingBinaryImage = null;
        }
        // The secure assembly buffers every late chunk until the final one;
        // drop it on timeout so a slow transfer the caller already gave up on
        // does not keep buffering the whole image in RAM.
        _pendingSecureImages.remove(id);
      },
    );
    if (_secureSession != null) {
      _sendSecureRequest(
        <String, dynamic>{
          'type': 'request',
          'id': id,
          'op': 'cache_image',
          'params': <String, dynamic>{
            'href': imagePageHref,
            if (galleryUrl != null) 'galleryUrl': galleryUrl,
            if (pageIndex != null) 'pageIndex': pageIndex,
          },
        },
        onError: () {
          _pendingSecureImages.remove(id);
          _pending.complete(id, null);
        },
      );
    } else {
      _socket.add(
        jsonEncode({
          'type': 'cache_image',
          'id': id,
          'href': imagePageHref,
          if (galleryUrl != null) 'galleryUrl': galleryUrl,
          if (pageIndex != null) 'pageIndex': pageIndex,
        }),
      );
    }
    return future;
  }

  @override
  Future<List<LanSharedGallerySummary>> listDownloadedGalleries() {
    if (_secureSession != null) {
      return listDownloadedGalleriesPage().then(
        (LanSharedGalleryPage page) => page.galleries,
      );
    }
    final String id = 'g${++_nextRequestId}';
    final Future<List<LanSharedGallerySummary>> future = _pendingListGalleries
        .register(id, timeoutValue: const <LanSharedGallerySummary>[]);
    _socket.add(jsonEncode({'type': 'list_galleries', 'id': id}));
    return future;
  }

  @override
  Future<LanSharedGalleryPage> listDownloadedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) {
    if (_secureSession == null) {
      return listDownloadedGalleries().then(
        (List<LanSharedGallerySummary> galleries) => LanSharedGalleryPage(
          revision: '',
          nextCursor: null,
          galleries: galleries,
        ),
      );
    }
    final String id = 'g${++_nextRequestId}';
    final Future<LanSharedGalleryPage> future = _pendingGalleryPages.register(
      id,
      timeoutValue: const LanSharedGalleryPage(
        revision: '',
        nextCursor: null,
        galleries: <LanSharedGallerySummary>[],
      ),
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'list_galleries',
        'params': <String, dynamic>{
          if (cursor != null) 'cursor': int.tryParse(cursor) ?? 0,
          'limit': limit,
          if (knownRevision != null) 'knownRevision': knownRevision,
        },
      },
      onError:
          () => _pendingGalleryPages.complete(
            id,
            const LanSharedGalleryPage(
              revision: '',
              nextCursor: null,
              galleries: <LanSharedGallerySummary>[],
            ),
          ),
    );
    return future;
  }

  @override
  Future<LanGalleryManifest?> fetchGalleryManifest(String galleryUrl) {
    if (_secureSession == null) {
      return Future<LanGalleryManifest?>.value();
    }
    final String id = 'm${++_nextRequestId}';
    final Future<LanGalleryManifest?> future = _pendingManifests.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'gallery_manifest',
        'params': <String, dynamic>{'galleryUrl': galleryUrl},
      },
      onError: () => _pendingManifests.complete(id, null),
    );
    return future;
  }

  @override
  Future<bool> requestDownloadGallery(LanRemoteDownloadRequest request) async {
    if (_secureSession == null) {
      return false;
    }
    final String id = 'd${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'download_gallery',
        'params': request.toJson(),
      },
      onError: () => _pendingDownloads.complete(id, false),
    );
    return future;
  }

  @override
  Future<List<Map<String, dynamic>>?> listRemoteModels() async {
    if (_secureSession == null) {
      return null;
    }
    final String id = 'm${++_nextRequestId}';
    final Future<List<Map<String, dynamic>>?> future = _pendingRemoteModels
        .register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'list_ai_models',
      },
      onError: () => _pendingRemoteModels.complete(id, null),
    );
    return future;
  }

  @override
  Future<bool> requestDownloadModel({
    required String id,
    required String area,
  }) async {
    if (_secureSession == null || id.isEmpty || area.isEmpty) {
      return false;
    }
    final String reqId = 'md${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      reqId,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'download_ai_model',
        'params': <String, dynamic>{'id': id, 'area': area},
      },
      onError: () => _pendingDownloads.complete(reqId, false),
    );
    return future;
  }

  @override
  Future<bool> requestDeleteModel({required String id, String? area}) async {
    if (_secureSession == null || id.isEmpty) {
      return false;
    }
    final String reqId = 'mx${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      reqId,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'delete_ai_model',
        'params': <String, dynamic>{'id': id, 'area': area},
      },
      onError: () => _pendingDownloads.complete(reqId, false),
    );
    return future;
  }

  @override
  Future<bool> requestSelectModel({
    required String id,
    required String area,
  }) async {
    if (_secureSession == null || id.isEmpty || area.isEmpty) {
      return false;
    }
    final String reqId = 'ms${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      reqId,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'select_ai_model',
        'params': <String, dynamic>{'id': id, 'area': area},
      },
      onError: () => _pendingDownloads.complete(reqId, false),
    );
    return future;
  }

  @override
  Future<List<int>?> requestRemoteTts(Map<String, dynamic> params) async {
    if (_secureSession == null) {
      return null;
    }
    final String reqId = 'tts${++_nextRequestId}';
    final Future<List<int>?> future = _pendingRemoteTts.register(
      reqId,
      timeoutValue: null,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'tts_synthesize',
        'params': params,
      },
      onSent: () => _pendingRemoteTts.touch(reqId),
      onError: () => _pendingRemoteTts.complete(reqId, null),
    );
    return future;
  }

  @override
  Future<List<int>?> requestRemoteSuperResolve(
    Map<String, dynamic> params,
  ) async {
    if (_secureSession == null) {
      return null;
    }
    final String reqId = 'sr${++_nextRequestId}';
    final Future<List<int>?> future = _pendingRemoteSuperResolve.register(
      reqId,
      timeoutValue: null,
      onTimeout: () => _sendCancelSuperResolve(reqId),
    );
    final bool useBinary = _capabilities.contains(
      LanProtocolV2.binaryFramesCapability,
    );
    List<int>? rawBytes;
    final Object? providedBytes = params['imageBytes'];
    if (providedBytes is List<int> && providedBytes.isNotEmpty) {
      rawBytes = providedBytes;
    } else if (useBinary) {
      final String encoded = params['imageData']?.toString() ?? '';
      if (encoded.isNotEmpty) {
        try {
          rawBytes = _decodeBytes(encoded);
        } on FormatException {
          rawBytes = null;
        }
      }
    }
    if (useBinary && rawBytes != null && rawBytes.isNotEmpty) {
      final Map<String, dynamic> metaParams = Map<String, dynamic>.from(params)
        ..remove('imageBytes')
        ..remove('imageData');
      _sendSecureBinaryRequest(
        <String, dynamic>{
          'type': 'request',
          'id': reqId,
          'op': 'super_resolve_image',
          'params': metaParams,
        },
        rawBytes,
        onSent: () => _pendingRemoteSuperResolve.touch(reqId),
        onError: () => _pendingRemoteSuperResolve.complete(reqId, null),
      );
      return future;
    }
    final Map<String, dynamic> jsonParams = Map<String, dynamic>.from(params);
    if (providedBytes is List<int> && providedBytes.isNotEmpty) {
      jsonParams
        ..remove('imageBytes')
        ..['imageData'] = base64UrlEncode(providedBytes).replaceAll('=', '');
    }
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'super_resolve_image',
        'params': jsonParams,
      },
      onSent: () => _pendingRemoteSuperResolve.touch(reqId),
      onError: () => _pendingRemoteSuperResolve.complete(reqId, null),
    );
    return future;
  }

  @override
  Future<({List<int> bytes, String? mimeType})?> requestUrlImage({
    required String url,
    bool forceRefresh = false,
  }) async {
    if (_secureSession == null) {
      return null;
    }
    final String reqId = 'ui${++_nextRequestId}';
    final Future<({List<int> bytes, String? mimeType})?> future =
        _pendingUrlImages.register(reqId, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'fetch_url_image',
        'params': <String, dynamic>{
          'url': url,
          'forceRefresh': forceRefresh,
        },
      },
      onSent: () => _pendingUrlImages.touch(reqId),
      onError: () => _pendingUrlImages.complete(reqId, null),
    );
    return future;
  }

  @override
  Future<({List<int> bytes, bool embedded})?> requestRemoteInpaintEmbed(
    Map<String, dynamic> params,
  ) async {
    if (_secureSession == null) {
      return null;
    }
    final String reqId = 'ie${++_nextRequestId}';
    final Future<({List<int> bytes, bool embedded})?> future =
        _pendingRemoteInpaint.register(reqId, timeoutValue: null);
    final bool useBinary = _capabilities.contains(
      LanProtocolV2.binaryFramesCapability,
    );
    List<int>? rawBytes;
    final Object? providedBytes = params['imageBytes'];
    if (providedBytes is List<int> && providedBytes.isNotEmpty) {
      rawBytes = providedBytes;
    } else if (useBinary) {
      final String encoded = params['imageData']?.toString() ?? '';
      if (encoded.isNotEmpty) {
        try {
          rawBytes = _decodeBytes(encoded);
        } on FormatException {
          rawBytes = null;
        }
      }
    }
    if (useBinary && rawBytes != null && rawBytes.isNotEmpty) {
      final Map<String, dynamic> metaParams = Map<String, dynamic>.from(params)
        ..remove('imageBytes')
        ..remove('imageData');
      _sendSecureBinaryRequest(
        <String, dynamic>{
          'type': 'request',
          'id': reqId,
          'op': 'inpaint_and_embed',
          'params': metaParams,
        },
        rawBytes,
        onSent: () => _pendingRemoteInpaint.touch(reqId),
        onError: () => _pendingRemoteInpaint.complete(reqId, null),
      );
      return future;
    }
    final Map<String, dynamic> jsonParams = Map<String, dynamic>.from(params);
    if (providedBytes is List<int> && providedBytes.isNotEmpty) {
      jsonParams
        ..remove('imageBytes')
        ..['imageData'] = base64UrlEncode(providedBytes).replaceAll('=', '');
    }
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'inpaint_and_embed',
        'params': jsonParams,
      },
      onSent: () => _pendingRemoteInpaint.touch(reqId),
      onError: () => _pendingRemoteInpaint.complete(reqId, null),
    );
    return future;
  }

  @override
  Future<bool> pushTranslationResult({
    required String persistentKey,
    required String sourceHash,
    String? targetLanguage,
    required Map<String, dynamic> result,
  }) async {
    if (_secureSession == null) {
      return false;
    }
    final String reqId = 'ut${++_nextRequestId}';
    final Future<bool> future = _pendingUploads.register(
      reqId,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'upload_translation_result',
        'params': <String, dynamic>{
          'persistentKey': persistentKey,
          'sourceHash': sourceHash,
          if (targetLanguage != null && targetLanguage.isNotEmpty)
            'targetLanguage': targetLanguage,
          'result': result,
        },
      },
      onSent: () => _pendingUploads.touch(reqId),
      onError: () => _pendingUploads.complete(reqId, false),
    );
    return future;
  }

  @override
  Future<bool> pushCacheFile(String key, List<int> bytes) async {
    if (_secureSession == null || bytes.isEmpty) {
      return false;
    }
    final String id = 'u${++_nextRequestId}';
    final Future<bool> future = _pendingUploads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'upload_cache',
        'params': <String, dynamic>{
          'key': key,
          'data': base64UrlEncode(bytes).replaceAll('=', ''),
        },
      },
      onSent: () => _pendingUploads.touch(id),
      onError: () => _pendingUploads.complete(id, false),
    );
    return future;
  }

  @override
  Future<bool> pushIndexedCacheFile({
    required String key,
    required List<int> bytes,
    required String imagePageHref,
    required Map<String, dynamic> image,
  }) async {
    if (_secureSession == null ||
        bytes.isEmpty ||
        !_capabilities.contains('indexedCacheUploadV1')) {
      return false;
    }
    final String id = 'u${++_nextRequestId}';
    final Future<bool> future = _pendingUploads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'upload_cache',
        'params': <String, dynamic>{
          'key': key,
          'data': base64UrlEncode(bytes).replaceAll('=', ''),
          'imagePageHref': imagePageHref,
          'image': image,
        },
      },
      onSent: () => _pendingUploads.touch(id),
      onError: () => _pendingUploads.complete(id, false),
    );
    return future;
  }

  @override
  Future<bool> pushHistory(LanUnifiedStatePayload payload) async {
    if (_secureSession == null) {
      return false;
    }
    final String id = 'p${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'push_history',
        'params': payload.toJson(),
      },
      onError: () => _pendingDownloads.complete(id, false),
    );
    return future;
  }

  @override
  Future<bool> pushLoginState(LanLoginStateSnapshot snapshot) async {
    if (_secureSession == null) {
      return false;
    }
    final String id = 'l${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'push_login_state',
        'params': snapshot.toJson(),
      },
      onError: () => _pendingDownloads.complete(id, false),
    );
    return future;
  }

  @override
  Future<LanLoginStateSnapshot?> requestLoginState() async {
    if (_secureSession == null || !_capabilities.contains('loginStateV1')) {
      return null;
    }
    final String id = 'l${++_nextRequestId}';
    final Future<LanUnifiedStatePayload?> future = _pendingUnifiedState
        .register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'login_state',
        'params': const <String, dynamic>{},
      },
      onError: () => _pendingUnifiedState.complete(id, null),
    );
    return (await future)?.loginState;
  }

  @override
  Future<LanUnifiedStatePayload?> requestApplicationHistory() {
    if (_secureSession == null ||
        !_capabilities.contains('applicationHistoryV1')) {
      return Future<LanUnifiedStatePayload?>.value();
    }
    final String id = 'h${++_nextRequestId}';
    final Future<LanUnifiedStatePayload?> future = _pendingUnifiedState
        .register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'application_history',
        'params': const <String, dynamic>{},
      },
      onError: () => _pendingUnifiedState.complete(id, null),
    );
    return future;
  }

  @override
  Future<LanApplicationSettingsPayload?> requestApplicationSettings() {
    if (_secureSession == null ||
        !_capabilities.contains('applicationSettingsV1')) {
      return Future<LanApplicationSettingsPayload?>.value();
    }
    final String id = 's${++_nextRequestId}';
    final Future<LanApplicationSettingsPayload?> future =
        _pendingApplicationSettings.register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'application_settings',
        'params': const <String, dynamic>{},
      },
      onError: () => _pendingApplicationSettings.complete(id, null),
    );
    return future;
  }

  @override
  Future<LanSharedTranslationResult?> requestTranslationResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
  }) {
    if (_secureSession == null ||
        !_capabilities.contains('translationResultsV1')) {
      return Future<LanSharedTranslationResult?>.value();
    }
    final String id = 't${++_nextRequestId}';
    final Future<LanSharedTranslationResult?> future =
        _pendingTranslationResults.register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'translation_result',
        'params': <String, dynamic>{
          'sourceHash': sourceHash,
          if (persistentKey != null) 'persistentKey': persistentKey,
          if (targetLanguage != null) 'targetLanguage': targetLanguage,
        },
      },
      onError: () => _pendingTranslationResults.complete(id, null),
    );
    return future;
  }

  @override
  Future<bool> putComputeArtifact({
    required LanComputeArtifactKind kind,
    required String hash,
    required List<int> bytes,
  }) async {
    if (_secureSession == null || bytes.isEmpty) {
      return false;
    }
    final String id = 'ca${++_nextRequestId}';
    final Future<bool> future = _pendingUploads.register(
      id,
      timeoutValue: false,
    );
    if (_capabilities.contains(LanProtocolV2.binaryFramesCapability)) {
      _sendSecureBinaryRequest(
        <String, dynamic>{
          'type': 'request',
          'id': id,
          'op': 'compute_put_artifact',
          'params': <String, dynamic>{'kind': kind.wireName, 'hash': hash},
        },
        bytes,
        onSent: () => _pendingUploads.touch(id),
        onError: () => _pendingUploads.complete(id, false),
      );
      return future;
    }
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'compute_put_artifact',
        'params': <String, dynamic>{
          'kind': kind.wireName,
          'hash': hash,
          'data': base64UrlEncode(bytes).replaceAll('=', ''),
        },
      },
      onSent: () => _pendingUploads.touch(id),
      onError: () => _pendingUploads.complete(id, false),
    );
    return future;
  }

  @override
  Future<List<int>?> getComputeArtifact({required String hash}) {
    if (_secureSession == null) {
      return Future<List<int>?>.value();
    }
    final String id = 'cg${++_nextRequestId}';
    final Future<List<int>?> future = _pendingComputeArtifacts.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'compute_get_artifact',
        'params': <String, dynamic>{'hash': hash},
      },
      onSent: () => _pendingComputeArtifacts.touch(id),
      onError: () => _pendingComputeArtifacts.complete(id, null),
    );
    return future;
  }

  void _sendCancelSuperResolve(String targetRequestId) {
    if (_secureSession == null || targetRequestId.isEmpty) {
      return;
    }
    unawaited(
      _sendSecure(<String, dynamic>{
        'type': 'request',
        'id': 'csr${++_nextRequestId}',
        'op': 'cancel_super_resolve',
        'params': <String, dynamic>{'requestId': targetRequestId},
      }).catchError((Object _) {}),
    );
  }

  void _sendSecureRequest(
    Map<String, dynamic> payload, {
    VoidCallback? onSent,
    required VoidCallback onError,
  }) {
    unawaited(
      _sendSecure(payload).then(
        (_) => onSent?.call(),
        onError: (Object _) {
          try {
            onError();
          } on Object {
            // Ignore duplicate completion on already-settled pending requests.
          }
        },
      ),
    );
  }

  void _sendSecureBinaryRequest(
    Map<String, dynamic> meta,
    List<int> payload, {
    VoidCallback? onSent,
    required VoidCallback onError,
  }) {
    unawaited(
      _sendSecureBinary(meta, payload).then(
        (_) => onSent?.call(),
        onError: (Object _) {
          try {
            onError();
          } on Object {
            // Ignore duplicate completion on already-settled pending requests.
          }
        },
      ),
    );
  }

  Future<void> _sendSecure(Map<String, dynamic> payload) {
    final _LanV2SocketChannel? channel = _secureChannel;
    if (channel != null) {
      return channel.send(payload);
    }
    final Future<void> next = _secureSendTail.then((_) async {
      final List<Map<String, dynamic>> records = await _secureSession!
          .encryptChunked(payload);
      for (final Map<String, dynamic> record in records) {
        _socket.add(jsonEncode(record));
      }
    });
    _secureSendTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _sendSecureBinary(Map<String, dynamic> meta, List<int> payload) {
    final _LanV2SocketChannel? channel = _secureChannel;
    if (channel != null) {
      return channel.sendBinary(meta, payload);
    }
    final Future<void> next = _secureSendTail.then((_) async {
      final List<Uint8List> frames = await _secureSession!.encryptBinaryChunked(
        meta,
        payload,
      );
      for (final Uint8List frame in frames) {
        _socket.add(frame);
      }
    });
    _secureSendTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _handleSecureMessage(
    Map<String, dynamic> message, {
    Uint8List? binaryPayload,
  }) async {
    if (message['type'] == 'request') {
      final _LanV2SocketChannel? channel = _secureChannel;
      if (_onIncomingRequest != null && channel != null) {
        await _onIncomingRequest(message, binaryPayload, channel);
      }
      return;
    }
    if (message['type'] == LanComputeRuntime.envelopeType) {
      final _LanV2SocketChannel? channel = _secureChannel;
      if (_onIncomingComputeEnvelope != null && channel != null) {
        final Map<String, dynamic>? inner =
            message['message'] is Map
                ? Map<String, dynamic>.from(message['message'] as Map)
                : null;
        final String? innerType = inner?['type'] as String?;
        if (innerType == 'taskRequest' || innerType == 'cancel') {
          await _onIncomingComputeEnvelope(message, channel);
          return;
        }
      }
      await _computeRuntime.handleEnvelope(message);
      return;
    }
    final String type = message['type'] as String? ?? '';
    final String id = message['id'] as String? ?? '';
    if (type == 'image_miss') {
      _pendingSecureImages.remove(id);
      _pending.complete(id, null);
      return;
    }
    if (type == 'image_begin') {
      _pendingSecureImages[id] = _LanImageAssembly(
        image: Map<String, dynamic>.from(message['image'] as Map? ?? const {}),
        byteLength: (message['byteLength'] as num?)?.toInt() ?? 0,
      );
      // The transfer is alive; drop the fixed no-activity deadline.
      _pending.touch(id);
      return;
    }
    if (type == 'image_chunk') {
      final _LanImageAssembly? assembly = _pendingSecureImages[id];
      if (assembly == null) {
        throw const FormatException('LAN v2 image chunk has no begin record');
      }
      final int index = (message['index'] as num?)?.toInt() ?? -1;
      if (index != assembly.nextIndex) {
        throw const FormatException('LAN v2 image chunks are out of order');
      }
      // Keep extending the deadline while chunks keep arriving, so a large or
      // slow image is not spuriously reported as a cache miss.
      _pending.touch(id);
      assembly.bytes.addAll(_decodeBytes(message['data'] as String? ?? ''));
      assembly.nextIndex++;
      if (message['final'] == true) {
        if (assembly.bytes.length != assembly.byteLength) {
          throw const FormatException('LAN v2 image byte length mismatch');
        }
        _pendingSecureImages.remove(id);
        final bool completed = _pending.complete(
          id,
          LanSharedImage(image: assembly.image, bytes: assembly.bytes),
        );
        if (completed) {
          _onBytesReceived(assembly.bytes.length);
        }
      }
      return;
    }
    if (type != 'response') {
      return;
    }
    final String op = message['op'] as String? ?? '';
    if (message['ok'] != true) {
      // An explicit error response (permission denied, unknown gallery) should
      // complete the pending request as a miss instead of leaving it to sit
      // until its timeout fires.
      if (op == 'gallery_manifest') {
        _pendingManifests.complete(id, null);
      } else if (op == 'login_state' || op == 'application_history') {
        _pendingUnifiedState.complete(id, null);
      } else if (op == 'application_settings') {
        _pendingApplicationSettings.complete(id, null);
      } else if (op == 'translation_result') {
        _pendingTranslationResults.complete(id, null);
      } else if (op == 'compute_get_artifact') {
        _pendingComputeArtifacts.complete(id, null);
      } else if (op == 'list_ai_models') {
        _pendingRemoteModels.complete(id, null);
      } else if (op == 'tts_synthesize') {
        _pendingRemoteTts.complete(id, null);
      } else if (op == 'super_resolve_image') {
        _pendingRemoteSuperResolve.complete(id, null);
      } else if (op == 'fetch_url_image') {
        _pendingUrlImages.complete(id, null);
      } else if (op == 'inpaint_and_embed') {
        _pendingRemoteInpaint.complete(id, null);
      } else if (op == 'upload_cache' ||
          op == 'compute_put_artifact' ||
          op == 'upload_translation_result') {
        _pendingUploads.complete(id, false);
      } else if (op == 'download_gallery' ||
          op == 'push_history' ||
          op == 'push_login_state' ||
          op == 'download_ai_model' ||
          op == 'delete_ai_model' ||
          op == 'select_ai_model') {
        _pendingDownloads.complete(id, false);
      }
      return;
    }
    if (op == 'list_galleries') {
      final LanSharedGalleryPage page = LanSharedGalleryPage.fromJson(
        Map<String, dynamic>.from(message['data'] as Map? ?? const {}),
      );
      _pendingGalleryPages.complete(id, page);
    } else if (op == 'gallery_manifest') {
      _pendingManifests.complete(
        id,
        LanGalleryManifest.fromJson(
          Map<String, dynamic>.from(message['data'] as Map? ?? const {}),
        ),
      );
    } else if (op == 'login_state' || op == 'application_history') {
      _pendingUnifiedState.complete(
        id,
        message['data'] is Map
            ? LanUnifiedStatePayload.fromJson(
              Map<String, dynamic>.from(message['data'] as Map),
            )
            : null,
      );
    } else if (op == 'application_settings') {
      _pendingApplicationSettings.complete(
        id,
        message['data'] is Map
            ? LanApplicationSettingsPayload.fromJson(
              Map<String, dynamic>.from(message['data'] as Map),
            )
            : null,
      );
    } else if (op == 'translation_result') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final LanSharedTranslationResult? parsed =
          data != null && data['result'] is Map
              ? LanSharedTranslationResult(
                persistentKey: data['persistentKey'] as String? ?? '',
                result: Map<String, dynamic>.from(data['result'] as Map),
              )
              : null;
      _pendingTranslationResults.complete(id, parsed);
    } else if (op == 'compute_get_artifact') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['data'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      if (bytes != null) {
        _onBytesReceived(bytes.length);
      }
      _pendingComputeArtifacts.complete(id, bytes);
    } else if (op == 'upload_cache' ||
        op == 'compute_put_artifact' ||
        op == 'upload_translation_result') {
      _pendingUploads.complete(id, true);
    } else if (op == 'list_ai_models') {
      final Map<String, dynamic> data = Map<String, dynamic>.from(
        message['data'] as Map? ?? const {},
      );
      final List<Map<String, dynamic>> models =
          (data['models'] as List? ?? const [])
              .whereType<Map>()
              .map((m) => Map<String, dynamic>.from(m))
              .toList(growable: false);
      _pendingRemoteModels.complete(id, models);
    } else if (op == 'tts_synthesize') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['audio'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      if (bytes != null) {
        _onBytesReceived(bytes.length);
      }
      _pendingRemoteTts.complete(id, bytes);
    } else if (op == 'super_resolve_image') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['imageData'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      if (bytes != null) {
        _onBytesReceived(bytes.length);
      }
      _pendingRemoteSuperResolve.complete(id, bytes);
    } else if (op == 'fetch_url_image') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['imageData'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      if (bytes != null) {
        _onBytesReceived(bytes.length);
      }
      _pendingUrlImages.complete(
        id,
        bytes != null && bytes.isNotEmpty
            ? (bytes: bytes, mimeType: data?['mimeType'] as String?)
            : null,
      );
    } else if (op == 'inpaint_and_embed') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['imageData'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      if (bytes != null) {
        _onBytesReceived(bytes.length);
      }
      _pendingRemoteInpaint.complete(
        id,
        bytes != null && bytes.isNotEmpty
            ? (bytes: bytes, embedded: data?['embedded'] == true)
            : null,
      );
    } else if (op == 'download_gallery' ||
        op == 'push_history' ||
        op == 'push_login_state' ||
        op == 'download_ai_model' ||
        op == 'delete_ai_model' ||
        op == 'select_ai_model') {
      _pendingDownloads.complete(id, true);
    }
  }

  @override
  Future<void> close() async {
    await _socket.close(WebSocketStatus.normalClosure);
    if (!_closed.isCompleted) {
      await closed;
    }
  }

  @override
  LanComputeCapabilityDescriptor? computeDescriptor(
    LanComputeCapability capability,
  ) => _computeRuntime.computeDescriptor(capability);

  @override
  EngineTask<LanComputeDataRef> requestCompute({
    required String taskId,
    required LanComputeCapability capability,
    required String modelHash,
    required String configHash,
    String? promptHash,
    required LanComputeDataRef input,
    required int deadlineEpochMs,
    required LanComputeCommitGate commitGate,
  }) => _computeRuntime.requestCompute(
    taskId: taskId,
    capability: capability,
    modelHash: modelHash,
    configHash: configHash,
    promptHash: promptHash,
    input: input,
    deadlineEpochMs: deadlineEpochMs,
    commitGate: commitGate,
  );

  List<int> _decodeBytes(String value) =>
      base64Url.decode(base64Url.normalize(value));
}

class _LanImageAssembly {
  final Map<String, dynamic> image;
  final int byteLength;
  final List<int> bytes = <int>[];
  int nextIndex = 0;

  _LanImageAssembly({required this.image, required this.byteLength});
}

class _LanComputeSessionArtifacts {
  final Map<String, ({LanSharePermission permission, int sizeBytes})> _entries =
      <String, ({LanSharePermission permission, int sizeBytes})>{};
  int _uploadedBytes = 0;

  bool canUpload(String hash, int sizeBytes) {
    if (sizeBytes <= 0 || sizeBytes > LanComputeProtocol.maxArtifactBytes) {
      return false;
    }
    final int existing = _entries[hash]?.sizeBytes ?? 0;
    return _uploadedBytes - existing + sizeBytes <=
        LanComputeProtocol.maxArtifactBytes;
  }

  void recordReadable(
    String hash,
    LanComputeArtifactKind kind,
    int sizeBytes, {
    required bool uploadedByPeer,
  }) {
    final LanSharePermission permission =
        uploadedByPeer
            ? (kind == LanComputeArtifactKind.image
                ? LanSharePermission.ocrCompute
                : LanSharePermission.translationCompute)
            : (kind == LanComputeArtifactKind.regions ||
                    kind == LanComputeArtifactKind.image
                ? LanSharePermission.ocrCompute
                : LanSharePermission.translationCompute);
    final int previous = _entries[hash]?.sizeBytes ?? 0;
    if (uploadedByPeer) {
      _uploadedBytes += sizeBytes - previous;
    }
    _entries[hash] = (permission: permission, sizeBytes: sizeBytes);
  }

  LanSharePermission? requiredPermissionFor(String hash) =>
      _entries[hash]?.permission;
}
