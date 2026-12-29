import 'dart:async';
import 'dart:collection';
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
import 'package:flutter/foundation.dart' show VoidCallback, visibleForTesting;
import 'package:flutter/widgets.dart'
    show AppLifecycleState, WidgetsBinding, WidgetsBindingObserver;
import 'package:get/get.dart' show RxInterface, Worker, everAll;
import 'package:jhentai/src/config/edition_config.dart';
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
import '../setting/network_setting.dart';
import '../setting/performance_setting.dart';
import '../setting/preference_setting.dart';
import '../setting/read_setting.dart';
import '../setting/site_setting.dart';
import '../setting/style_setting.dart';
import '../utils/eh_spider_parser.dart';
import '../utils/proxy_util.dart';
import '../utils/image_cache_util.dart';
import 'gallery_download/download_path_resolver.dart';
import 'gallery_download/gallery_download_service.dart';
import 'cached_gallery_service.dart';
import 'image_translation_service.dart';
import 'inference_service.dart';
import 'jh_service.dart';
import 'lan_android_host.dart';
import 'lan_compute_executors.dart';
import 'lan_compute_protocol.dart';
import 'lan_compute_runtime.dart';
import 'lan_device_trust_service.dart';
import 'lan_page_thumbnail.dart';
import 'lan_protocol_v2.dart';
import 'lan_secure_pairing.dart';
import 'lan_send_scheduler.dart';
import 'lan_shared_fetch.dart';
import 'lan_tls_cert.dart';
import 'lan_trust_repository.dart' show LanEndpoint;
import 'lan_unified_state_service.dart';
import 'log.dart';
import 'path_service.dart';
import 'smart_cache_service.dart';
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
  final Map<String, void Function()> _onTimeouts = {};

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
    if (onTimeout != null) {
      _onTimeouts[id] = onTimeout;
    }
    _arm(id);
    return completer.future;
  }

  bool contains(String id) => _pending.containsKey(id);

  void _arm(String id) {
    _timers[id] = _timerScheduler.schedule(_timeout, () {
      final Completer<T>? current = _pending.remove(id);
      _timers.remove(id);
      final T? timeoutValue = _timeoutValues.remove(id);
      _onTimeouts.remove(id)?.call();
      if (current != null && !current.isCompleted) {
        current.complete(timeoutValue as T);
      }
    });
  }

  bool complete(String id, T value) {
    final Completer<T>? completer = _pending.remove(id);
    if (completer == null) {
      return false;
    }
    _timers.remove(id)?.cancel();
    _timeoutValues.remove(id);
    _onTimeouts.remove(id);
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
    current.cancel();
    _arm(id);
  }

  void completeAll(T value) {
    for (final LanScheduledTask timer in _timers.values) {
      timer.cancel();
    }
    _timers.clear();
    _timeoutValues.clear();
    _onTimeouts.clear();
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

/// Transport timings and switches. The defaults are the production values.
class LanTransportOptions {
  /// Capabilities neither offered nor accepted; makes this runtime behave like
  /// an older peer.
  final Set<String> disabledCapabilities;
  final Duration progressInterval;

  /// Longest time keepalives alone can hold an image request open.
  final Duration requestOverallTimeout;
  final Duration connectStagger;
  final Duration maintenanceInterval;
  final Duration networkChangeDebounce;
  final Duration sessionProbeTimeout;

  /// Per address. A reachable LAN host answers in milliseconds, so a stale
  /// address must not hold up the next candidate for long.
  final Duration connectTimeout;

  /// A peer that vanished is noticed after one to two intervals.
  final Duration pingInterval;
  final int? imageConcurrency;

  /// Lets tests corrupt an outgoing binary image chunk's metadata.
  @visibleForTesting
  final void Function(Map<String, dynamic> meta)? tamperImageChunk;

  const LanTransportOptions({
    this.tamperImageChunk,
    this.disabledCapabilities = const <String>{},
    this.progressInterval = const Duration(seconds: 1),
    this.requestOverallTimeout = const Duration(seconds: 120),
    this.connectStagger = const Duration(milliseconds: 250),
    this.maintenanceInterval = const Duration(seconds: 15),
    this.networkChangeDebounce = const Duration(milliseconds: 500),
    this.sessionProbeTimeout = const Duration(seconds: 3),
    this.connectTimeout = const Duration(seconds: 4),
    this.pingInterval = const Duration(seconds: 10),
    this.imageConcurrency,
  });
}

class _LanHttpStatusException extends HttpException {
  final int statusCode;

  _LanHttpStatusException(this.statusCode, Uri uri)
    : super('LAN request failed with $statusCode', uri: uri);
}

/// Responder state of one secure pairing, from `start` to `confirm`.
class _LanPairingHandshake {
  final String pairingId;
  final Map<String, dynamic> start;
  final SimpleKeyPair ephemeral;
  final LanPairingParty responder;
  final Completer<String?> remoteToken = Completer<String?>();
  LanScheduledTask? expiry;
  bool revealed = false;
  LanSecureSession? session;
  Future<LanPairingAcceptance?>? approval;

  _LanPairingHandshake({
    required this.pairingId,
    required this.start,
    required this.ephemeral,
    required this.responder,
  });

  void dispose() {
    expiry?.cancel();
    if (!remoteToken.isCompleted) {
      remoteToken.complete(null);
    }
    session?.close();
    ephemeral.destroy();
  }
}

/// Calls [onResume] when the app returns from the background.
class _LanLifecycleObserver with WidgetsBindingObserver {
  final void Function() onResume;
  bool _wasInBackground = false;

  _LanLifecycleObserver(this.onResume);

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _wasInBackground = true;
    } else if (state == AppLifecycleState.resumed && _wasInBackground) {
      _wasInBackground = false;
      onResume();
    }
  }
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
  final Map<
    String,
    ({
      String filePath,
      String deviceId,
      LanSharePermission requiredPermission,
      String? peerIp,
      int size,
      String contentType,
      DateTime expiresAt,
    })
  >
  _streamTokens =
      <
        String,
        ({
          String filePath,
          String deviceId,
          LanSharePermission requiredPermission,
          String? peerIp,
          int size,
          String contentType,
          DateTime expiresAt,
        })
      >{};
  static const Duration _streamTokenTtl = Duration(minutes: 5);
  static const int _maxStreamTokens = 512;
  static const Duration _tlsBlobTtl = Duration(minutes: 2);
  static const int _maxTlsBlobs = 64;
  static const int _maxTlsBlobBytes = 256 * 1024 * 1024;
  static const int _tlsBlobThresholdBytes = 32 * 1024;
  final Map<
    String,
    ({
      Uint8List bytes,
      String deviceId,
      String? peerIp,
      String contentType,
      DateTime expiresAt,
    })
  >
  _tlsBlobs =
      <
        String,
        ({
          Uint8List bytes,
          String deviceId,
          String? peerIp,
          String contentType,
          DateTime expiresAt,
        })
      >{};
  static const Duration _httpStreamIdleTimeout = Duration(seconds: 15);
  static const int _maxPinnedHttpClients = 8;
  HttpServer? _tlsStreamServer;
  LanEphemeralTlsIdentity? _tlsIdentity;
  final Map<String, HttpClient> _pinnedFastHttpClients =
      <String, HttpClient>{};
  final Map<String, HttpClient> _pinnedPrefetchHttpClients =
      <String, HttpClient>{};
  HttpClient? _lanFastHttpClient;
  HttpClient? _lanPrefetchHttpClient;
  final LanTaskQueue _heavyRemoteTasks = LanTaskQueue(maxConcurrent: 2);
  final LanTaskQueue _ttsRemoteTasks = LanTaskQueue(maxConcurrent: 1);

  /// Previews have their own lane: a queue of full pages must not delay them.
  late final LanTaskQueue _pageThumbnailTasks = LanTaskQueue(
    maxConcurrent: isMobilePlatform ? 2 : 4,
  );
  final LanPageThumbnailCache _pageThumbnails = LanPageThumbnailCache();

  /// Every reader path that wants a page from a peer goes through these, so a
  /// page is transferred once however many ask for it.
  final LanSharedFetches<({GalleryImage image, List<int> bytes})> _byteFetches =
      LanSharedFetches<({GalleryImage image, List<int> bytes})>();
  final LanSharedFetches<GalleryImage> _fileFetches =
      LanSharedFetches<GalleryImage>();
  final LanRecentBytes<GalleryImage> _recentPageBytes =
      LanRecentBytes<GalleryImage>();
  static const int _maxRecentPageFiles = 1000;
  final Map<String, ({GalleryImage image, String path})> _recentPageFiles =
      <String, ({GalleryImage image, String path})>{};
  Timer? _manifestDebounceTimer;
  int _tempFileSeq = 0;

  HttpClient _buildPinnedStreamHttpClient({
    required int maxConnectionsPerHost,
    required String certSha256,
  }) =>
      createLanHttpClient(
          connectionTimeout: const Duration(seconds: 4),
          context: SecurityContext(withTrustedRoots: false),
        )
        ..idleTimeout = const Duration(seconds: 90)
        ..autoUncompress = false
        ..maxConnectionsPerHost = maxConnectionsPerHost
        ..badCertificateCallback = (
          X509Certificate cert,
          String host,
          int port,
        ) => LanEphemeralTlsIdentity.verifyPinnedCertificate(cert, certSha256);

  HttpClient _pinnedHttpClientFor({
    required String certSha256,
    required LanImageRequestPriority priority,
  }) {
    final bool isPrefetch = priority == LanImageRequestPriority.prefetch;
    final Map<String, HttpClient> pool =
        isPrefetch ? _pinnedPrefetchHttpClients : _pinnedFastHttpClients;
    final HttpClient? existing = pool.remove(certSha256);
    if (existing != null) {
      pool[certSha256] = existing;
      return existing;
    }
    if (pool.length >= _maxPinnedHttpClients) {
      final String oldestKey = pool.keys.first;
      pool.remove(oldestKey)?.close(force: true);
    }
    final HttpClient client = _buildPinnedStreamHttpClient(
      maxConnectionsPerHost: isPrefetch ? 3 : 4,
      certSha256: certSha256,
    );
    pool[certSha256] = client;
    return client;
  }

  static String? _normalizeIp(String? ip) {
    if (ip == null) {
      return null;
    }
    final String trimmed = ip.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (trimmed.toLowerCase().startsWith('::ffff:')) {
      return trimmed.substring(7);
    }
    return trimmed;
  }

  bool _hasAnyPermission(String deviceId, Set<LanSharePermission> allowed) {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null) {
      return false;
    }
    return allowed.any(device.permissions.contains);
  }

  Future<void> _sendPermissionDenied(
    _LanV2SocketChannel channel,
    String requestId,
    String operation,
  ) => channel.send(<String, dynamic>{
    'type': 'response',
    'id': requestId,
    'op': operation,
    'ok': false,
    'error': 'permission_denied',
  });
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
  /// Called with the `_sessionKey` that the session's requests carried.
  void Function(String sessionKey)? onPeerSessionClosed;
  Future<({List<int> bytes, bool embedded})?> Function(
    Map<String, dynamic> params,
  )?
  remoteInpaintEmbedHandler;
  bool? _mobileZeroStorageOverride;
  bool lastRemoteOcrTimedOut = false;
  bool lastRemoteTranslationTimedOut = false;

  bool get isMobilePlatform => Platform.isIOS || Platform.isAndroid;

  /// True when the user asked for it and a host is connected: new images,
  /// translation results and voice files then stay off this phone's storage.
  bool get isMobileZeroStorageActive =>
      _mobileZeroStorageOverride ??
      (advancedSetting.lanZeroStorage.value && isMobileOffloadActive);

  /// True when this phone is connected to a LAN host that can fetch images and
  /// run downloads for it.
  bool get isMobileOffloadActive {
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

  final Set<String> _cancelledRemoteSrKeys = <String>{};
  final Set<String> _cancelledRemoteTtsKeys = <String>{};

  /// Queued work by [_LanV2SocketChannel.sessionKey]. A peer that reconnects
  /// has its old and new session open side by side, so the end of one must not
  /// touch work requested over the other.
  final Map<String, Set<String>> _pendingRemoteSrKeysBySession =
      <String, Set<String>>{};
  final Map<String, Set<String>> _pendingRemoteTtsKeysBySession =
      <String, Set<String>>{};

  /// Cancels everything one session asked for. Other sessions of the same
  /// device keep their work.
  void _endServedSession(String sessionKey) {
    final Set<String>? queuedSr = _pendingRemoteSrKeysBySession.remove(
      sessionKey,
    );
    if (queuedSr != null) {
      _cancelledRemoteSrKeys.addAll(queuedSr);
    }
    final Set<String>? queuedTts = _pendingRemoteTtsKeysBySession.remove(
      sessionKey,
    );
    if (queuedTts != null) {
      _cancelledRemoteTtsKeys.addAll(queuedTts);
    }
    onPeerSessionClosed?.call(sessionKey);
  }

  /// Resolves a local image file on the host for zero-upload remote SR,
  /// enforcing the peer's downloads / imageCache permissions.
  Future<File?> resolveLocalImageFileForRemoteSr({
    required String deviceId,
    String? galleryUrl,
    int? pageIndex,
    String? imagePageHref,
  }) async {
    if (galleryUrl != null &&
        galleryUrl.isNotEmpty &&
        pageIndex != null &&
        pageIndex >= 0 &&
        _hasAnyPermission(deviceId, const {LanSharePermission.downloads})) {
      final ({File file, Map<String, dynamic> image})? resolved =
          await _resolveLocalDownloadFile(galleryUrl, pageIndex);
      if (resolved != null && await resolved.file.exists()) {
        return resolved.file;
      }
    }
    if (imagePageHref != null &&
        imagePageHref.isNotEmpty &&
        _hasAnyPermission(deviceId, const {LanSharePermission.imageCache})) {
      final ({File file, Map<String, dynamic> image})? resolved =
          await _resolveLocalImageCacheFile(imagePageHref);
      if (resolved != null && await resolved.file.exists()) {
        return resolved.file;
      }
    }
    return null;
  }

  /// Immediately cancels a single host compute task across active runtimes.
  bool cancelComputeTask(
    String taskId, {
    String reason = 'cancelled_by_host',
  }) {
    for (final LanComputeHostRuntime runtime in _activeComputeRuntimes) {
      if (runtime.cancelTaskById(taskId, reason: reason)) {
        return true;
      }
    }
    return false;
  }

  /// Immediately cancels all active/queued compute tasks belonging to [deviceId].
  int cancelComputeTasksForDevice(
    String deviceId, {
    String reason = 'peer_disconnected',
  }) {
    int count = 0;
    for (final LanComputeHostRuntime runtime in _activeComputeRuntimes.toList()) {
      if (runtime.remoteDeviceId != deviceId) {
        continue;
      }
      for (final LanComputeHostTaskSnapshot snap in runtime.taskSnapshots) {
        if (runtime.cancelTaskById(snap.taskId, reason: reason)) {
          count++;
        }
      }
    }
    return count;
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

  /// Immutable snapshot of locally indexed image-page URLs -> [GalleryImage].
  Map<String, GalleryImage> get imagePageManifestSnapshot =>
      Map<String, GalleryImage>.unmodifiable(_imagePageManifest);
  Future<void> _manifestWrite = Future<void>.value();
  late final LanTaskQueue _imageTasks = LanTaskQueue(
    maxConcurrent:
        transportOptions.imageConcurrency ??
        LanTaskQueue.concurrencyFor(
          processors: Platform.numberOfProcessors,
          mobile: isMobilePlatform,
        ),
  );
  final LanTransportOptions transportOptions;
  final Future<List<String>> Function()? _networkAddressesOverride;
  late final _LanLifecycleObserver _lifecycleObserver = _LanLifecycleObserver(
    () {
      // A foreground service may only be started from the foreground.
      if (_started) {
        unawaited(androidHost.start());
      }
      unawaited(notifyNetworkChanged());
    },
  );
  Set<String>? _networkAddresses;
  LanScheduledTask? _refreshDebounce;
  Completer<void>? _refreshCompleter;
  bool _refreshRunning = false;
  bool _refreshAgain = false;
  bool _discoveryFailed = false;

  final Map<String, _LanPairingHandshake> _pairingHandshakes = {};
  final LanAndroidHost androidHost = LanAndroidHost();

  /// Accepted peer sockets. Closing the HTTP server does not close upgraded
  /// connections, so `stop` closes them explicitly.
  final Set<WebSocket> _acceptedSockets = <WebSocket>{};

  /// Number of connection refreshes that actually ran.
  int connectionRefreshCount = 0;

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
    this.transportOptions = const LanTransportOptions(),
    Future<List<String>> Function()? networkAddresses,
  }) : trustService = trustService ?? lanDeviceTrustService,
       _networkAddressesOverride = networkAddresses,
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
    androidHost.onStopRequested = () async {
      await advancedSetting.saveEnableLanSharing(false);
      await setEnabled(false);
    };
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
    Map<String, dynamic>? configuration,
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
          configuration: configuration,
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
    // Covers the host's queue and a cold model load.
    Duration timeout = const Duration(minutes: 2),
    EngineCancellationToken? cancellationToken,
  }) async {
    lastRemoteTranslationTimedOut = false;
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
        if (error is TimeoutException ||
            (error is EngineException &&
                error.code == LanComputeErrorCode.deadlineExceeded.wireName)) {
          lastRemoteTranslationTimedOut = true;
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

  /// A small JPEG of one page the peer has downloaded, never the full page.
  Future<List<int>?> fetchPageThumbnail({
    required String galleryUrl,
    required int pageIndex,
    required String sourceDeviceId,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    return trustService.requestPageThumbnail(
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
  }

  /// Written by earlier versions; only cleaned up now.
  Directory get _transientReaderDirectory =>
      Directory(path.join(pathService.tempDir.path, 'lan-reader'));

  /// Fetches a cached image from a LAN peer strictly in memory without writing
  /// any transient file to mobile disk.
  ///
  /// When [cacheOnly] is true, skips the fallback RPC (`requestImageCache`)
  /// so a server-mode peer can never download missing pages from the internet.
  Future<({GalleryImage image, List<int> bytes})?> fetchCachedImageBytes(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    bool cacheOnly = false,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    final String key = _lanPageKey(
      imagePageHref,
      galleryUrl,
      pageIndex,
      sourceDeviceId,
    );
    if (!LanRequestOptions.current.refresh) {
      final ({GalleryImage value, Uint8List bytes})? recent =
          _recentPageBytes.get(key);
      if (recent != null) {
        return (image: recent.value.copyWith(), bytes: recent.bytes);
      }
    }
    return _byteFetches.run(key, (LanFetchProgress onProgress) async {
      final ({GalleryImage image, List<int> bytes})? fetched =
          await _fetchCachedImageBytes(
            imagePageHref,
            galleryUrl: galleryUrl,
            pageIndex: pageIndex,
            sourceDeviceId: sourceDeviceId,
            onProgress: onProgress,
            cacheOnly: cacheOnly,
          );
      if (fetched == null || !_started) {
        return fetched;
      }
      final List<int> received = fetched.bytes;
      final Uint8List bytes =
          received is Uint8List ? received : Uint8List.fromList(received);
      _recentPageBytes.put(key, fetched.image, bytes);
      return (image: fetched.image, bytes: bytes);
    });
  }

  static String _lanPageKey(
    String imagePageHref,
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
  ) => '${sourceDeviceId ?? ''}|${galleryUrl ?? ''}|$pageIndex|$imagePageHref';

  Future<({GalleryImage image, List<int> bytes})?> _fetchCachedImageBytes(
    String imagePageHref, {
    required String? galleryUrl,
    required int? pageIndex,
    required String? sourceDeviceId,
    required LanFetchProgress onProgress,
    bool cacheOnly = false,
  }) async {
    final streamResult = await _fetchImageStreamBytes(
      imagePageHref,
      onProgress: onProgress,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
    if (streamResult != null || cacheOnly) {
      return streamResult;
    }
    if (LanRequestOptions.current.cancellation?.isCancelled ?? false) {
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

  Uri _streamUriFor(String host, int port, String rawPath) => Uri(
    scheme: 'https',
    host: host,
    port: port,
    path: rawPath.split('?').first,
  );

  String? _extractStreamToken(String rawPath) {
    final int q = rawPath.indexOf('?');
    if (q < 0) {
      return null;
    }
    return Uri.splitQueryString(rawPath.substring(q + 1))['token'];
  }

  Future<void> _readStreamWithTimeout({
    required HttpClientResponse res,
    required LanRequestCancellation? cancellation,
    required void Function(List<int> chunk) onChunk,
  }) async {
    final Completer<void> done = Completer<void>();
    Timer? idleTimer;
    StreamSubscription<List<int>>? sub;

    void resetIdleTimer() {
      idleTimer?.cancel();
      idleTimer = Timer(_httpStreamIdleTimeout, () {
        if (!done.isCompleted) {
          done.completeError(
            TimeoutException(
              'LAN HTTP stream stalled for ${_httpStreamIdleTimeout.inSeconds}s',
            ),
          );
        }
        unawaited(sub?.cancel());
      });
    }

    final void Function()? detach = cancellation?.addListener(() {
      if (!done.isCompleted) {
        done.complete();
      }
      unawaited(sub?.cancel());
    });

    try {
      if (cancellation?.isCancelled ?? false) {
        return;
      }
      resetIdleTimer();
      sub = res.listen(
        (List<int> chunk) {
          if (cancellation?.isCancelled ?? false) {
            if (!done.isCompleted) {
              done.complete();
            }
            unawaited(sub?.cancel());
            return;
          }
          resetIdleTimer();
          try {
            onChunk(chunk);
          } on Object catch (error, stack) {
            if (!done.isCompleted) {
              done.completeError(error, stack);
            }
            unawaited(sub?.cancel());
          }
        },
        onError: (Object error, StackTrace stack) {
          if (!done.isCompleted) {
            done.completeError(error, stack);
          }
        },
        onDone: () {
          if (!done.isCompleted) {
            done.complete();
          }
        },
        cancelOnError: true,
      );
      await done.future;
    } finally {
      idleTimer?.cancel();
      detach?.call();
      await sub?.cancel();
    }
  }

  Future<({GalleryImage image, List<int> bytes})?> _fetchImageStreamBytes(
    String imagePageHref, {
    required LanFetchProgress onProgress,
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
  }) async {
    final descriptor = await trustService.requestImageStreamUrl(
      imagePageHref,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
    if (descriptor == null) {
      return null;
    }
    if (descriptor.size > LanProtocolV2.maxImageBytes) {
      log.warning(
        'LAN HTTP stream (mem) rejected oversized image: ${descriptor.size} bytes',
      );
      return null;
    }
    final String? token =
        (descriptor.token != null && descriptor.token!.isNotEmpty)
            ? descriptor.token
            : _extractStreamToken(descriptor.path);
    final String? certSha256 = descriptor.certSha256?.trim();
    if (token == null ||
        token.isEmpty ||
        certSha256 == null ||
        certSha256.length != 64) {
      log.warning(
        'LAN HTTPS stream (mem) missing token or certSha256, falling back to WS',
      );
      return null;
    }
    final LanRequestOptions options = LanRequestOptions.current;
    final LanRequestCancellation? cancellation = options.cancellation;
    if (cancellation?.isCancelled ?? false) {
      return null;
    }
    final Stopwatch sw = Stopwatch()..start();
    HttpClientRequest? req;
    void cancelRequest() {
      req?.abort();
    }
    final void Function()? detach = cancellation?.addListener(cancelRequest);
    try {
      final Uri uri = _streamUriFor(
        descriptor.host,
        descriptor.port,
        descriptor.path,
      );
      req = await _pinnedHttpClientFor(
        certSha256: certSha256,
        priority: options.priority,
      ).getUrl(uri).timeout(_httpStreamIdleTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      if (cancellation?.isCancelled ?? false) {
        req.abort();
        return null;
      }
      final HttpClientResponse res = await req.close().timeout(
        _httpStreamIdleTimeout,
      );
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        log.warning(
          'LAN HTTPS stream returned ${res.statusCode} for ${galleryUrl ?? imagePageHref} #$pageIndex',
        );
        return null;
      }
      final BytesBuilder builder = BytesBuilder(copy: false);
      int totalBytes = 0;
      await _readStreamWithTimeout(
        res: res,
        cancellation: cancellation,
        onChunk: (List<int> chunk) {
          trustService.recordTrafficReceived(
            chunk.length,
            deviceId: descriptor.deviceId,
          );
          totalBytes += chunk.length;
          onProgress(totalBytes, descriptor.size);
          if (totalBytes > LanProtocolV2.maxImageBytes) {
            throw const FormatException('LAN HTTPS stream exceeded maxImageBytes');
          }
          builder.add(chunk);
        },
      );
      if (cancellation?.isCancelled ?? false) {
        return null;
      }
      final Uint8List bytes = builder.takeBytes();
      if (bytes.isEmpty ||
          (descriptor.size > 0 && bytes.length != descriptor.size)) {
        log.warning(
          'LAN HTTPS stream (mem) truncated/mismatched: got=${bytes.length} expected=${descriptor.size}',
        );
        return null;
      }
      log.debug(
        'LAN HTTPS stream received (mem, TLS 1.3, ${options.priority.name}): ${bytes.length} bytes in ${sw.elapsedMilliseconds}ms',
      );
      return (image: GalleryImage.fromJson(descriptor.image), bytes: bytes);
    } on Object catch (error) {
      if (cancellation?.isCancelled ?? false) {
        return null;
      }
      log.warning('LAN HTTPS stream (mem) failed, falling back to WS: $error');
      return null;
    } finally {
      detach?.call();
    }
  }

  Future<GalleryImage?> _fetchImageStreamToFile(
    String imagePageHref, {
    required LanFetchProgress onProgress,
    required void Function(GalleryImage image, String path) onStored,
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    required bool returnLocalPath,
  }) async {
    final descriptor = await trustService.requestImageStreamUrl(
      imagePageHref,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
    );
    if (descriptor == null) {
      return null;
    }
    if (descriptor.size > LanProtocolV2.maxImageBytes) {
      log.warning(
        'LAN HTTP stream (file) rejected oversized image: ${descriptor.size} bytes',
      );
      return null;
    }
    final String? streamToken =
        (descriptor.token != null && descriptor.token!.isNotEmpty)
            ? descriptor.token
            : _extractStreamToken(descriptor.path);
    final String? certSha256 = descriptor.certSha256?.trim();
    if (streamToken == null ||
        streamToken.isEmpty ||
        certSha256 == null ||
        certSha256.length != 64) {
      log.warning(
        'LAN HTTPS stream (file) missing token or certSha256, falling back to WS',
      );
      return null;
    }
    final GalleryImage image = GalleryImage.fromJson(descriptor.image);
    final String cacheKey = normalizedImageCacheKey(
      image.url.isEmpty
          ? 'lan:$imagePageHref|$galleryUrl|$pageIndex'
          : effectiveEHImageUrl(image.url),
    );
    final File target;
    if (advancedSetting.lanServerMode.value) {
      target = File(path.join(pathService.tempDir.path, 'lan_$cacheKey'));
    } else {
      final String? cacheDirectory =
          _imageCacheDirectoryOverride ??
          extendedImageDiskCacheDirectory ??
          (returnLocalPath ? await getExtendedImageDiskCacheDirectory() : null);
      if (cacheDirectory == null) {
        return null;
      }
      target = File(path.join(cacheDirectory, cacheKey));
    }
    final LanRequestOptions options = LanRequestOptions.current;
    final LanRequestCancellation? cancellation = options.cancellation;
    if (cancellation?.isCancelled ?? false) {
      return null;
    }
    if (!options.refresh &&
        await target.exists() &&
        await target.length() > 0) {
      if (!advancedSetting.lanServerMode.value &&
          imagePageHref.isNotEmpty &&
          image.url.isNotEmpty) {
        unawaited(
          recordImagePage(imagePageHref, image).catchError((Object _) {}),
        );
      }
      final GalleryImage stored =
          returnLocalPath || advancedSetting.lanServerMode.value
              ? image.copyWith(path: target.path)
              : image;
      onStored(stored, target.path);
      return stored;
    }
    final Stopwatch sw = Stopwatch()..start();
    HttpClientRequest? req;
    void cancelRequest() {
      req?.abort();
    }
    final void Function()? detach = cancellation?.addListener(cancelRequest);
    try {
      final Uri uri = _streamUriFor(
        descriptor.host,
        descriptor.port,
        descriptor.path,
      );
      req = await _pinnedHttpClientFor(
        certSha256: certSha256,
        priority: options.priority,
      ).getUrl(uri).timeout(_httpStreamIdleTimeout);
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $streamToken');
      if (cancellation?.isCancelled ?? false) {
        req.abort();
        return null;
      }
      final HttpClientResponse res = await req.close().timeout(
        _httpStreamIdleTimeout,
      );
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        log.warning(
          'LAN HTTPS stream returned ${res.statusCode} for ${galleryUrl ?? imagePageHref} #$pageIndex',
        );
        return null;
      }
      await target.parent.create(recursive: true);
      final File temporary = File(
        '${target.path}.lan-${DateTime.now().microsecondsSinceEpoch}-${++_tempFileSeq}',
      );
      try {
        final IOSink sink = temporary.openWrite();
        int totalBytes = 0;
        try {
          await _readStreamWithTimeout(
            res: res,
            cancellation: cancellation,
            onChunk: (List<int> chunk) {
              trustService.recordTrafficReceived(
                chunk.length,
                deviceId: descriptor.deviceId,
              );
              totalBytes += chunk.length;
              onProgress(totalBytes, descriptor.size);
              if (totalBytes > LanProtocolV2.maxImageBytes) {
                throw const FormatException(
                  'LAN HTTPS stream exceeded maxImageBytes',
                );
              }
              sink.add(chunk);
            },
          );
        } finally {
          await sink.close();
        }
        if (cancellation?.isCancelled ?? false) {
          return null;
        }
        if (totalBytes == 0 ||
            (descriptor.size > 0 && totalBytes != descriptor.size)) {
          log.warning(
            'LAN HTTPS stream (file) truncated/mismatched: got=$totalBytes expected=${descriptor.size}',
          );
          return null;
        }
        await temporary.rename(target.path);
        log.debug(
          'LAN HTTP stream received (file, ${options.priority.name}): $totalBytes bytes in ${sw.elapsedMilliseconds}ms',
        );
      } finally {
        if (await temporary.exists()) {
          await temporary.delete();
        }
      }
      if (!advancedSetting.lanServerMode.value &&
          imagePageHref.isNotEmpty &&
          image.url.isNotEmpty) {
        unawaited(
          recordImagePage(imagePageHref, image).catchError((Object _) {}),
        );
      }
      final GalleryImage stored =
          returnLocalPath || advancedSetting.lanServerMode.value
              ? image.copyWith(path: target.path)
              : image;
      onStored(stored, target.path);
      return stored;
    } on Object catch (error) {
      if (cancellation?.isCancelled ?? false) {
        return null;
      }
      log.warning('LAN HTTP stream (file) failed, falling back to WS: $error');
      return null;
    } finally {
      detach?.call();
    }
  }

  Future<GalleryImage?> fetchCachedImage(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    bool returnLocalPath = false,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return null;
    }
    final String key =
        '$returnLocalPath|${_lanPageKey(imagePageHref, galleryUrl, pageIndex, sourceDeviceId)}';
    final ({GalleryImage image, String path})? recent = _recentPageFiles[key];
    if (recent != null) {
      // Asking the host first would cost a round trip for a file that is here.
      if (!LanRequestOptions.current.refresh &&
          await File(recent.path).exists()) {
        return recent.image.copyWith();
      }
      _recentPageFiles.remove(key);
    }
    return _fileFetches.run(
      key,
      (LanFetchProgress onProgress) => _fetchCachedImage(
        imagePageHref,
        galleryUrl: galleryUrl,
        pageIndex: pageIndex,
        sourceDeviceId: sourceDeviceId,
        returnLocalPath: returnLocalPath,
        onProgress: onProgress,
        onStored: (GalleryImage image, String storedPath) {
          if (_recentPageFiles.length >= _maxRecentPageFiles) {
            _recentPageFiles.remove(_recentPageFiles.keys.first);
          }
          _recentPageFiles[key] = (image: image, path: storedPath);
        },
      ),
    );
  }

  Future<GalleryImage?> _fetchCachedImage(
    String imagePageHref, {
    required String? galleryUrl,
    required int? pageIndex,
    required String? sourceDeviceId,
    required bool returnLocalPath,
    required LanFetchProgress onProgress,
    required void Function(GalleryImage image, String path) onStored,
  }) async {
    final GalleryImage? streamed = await _fetchImageStreamToFile(
      imagePageHref,
      onProgress: onProgress,
      onStored: onStored,
      galleryUrl: galleryUrl,
      pageIndex: pageIndex,
      sourceDeviceId: sourceDeviceId,
      returnLocalPath: returnLocalPath,
    );
    if (streamed != null) {
      return streamed;
    }
    if (LanRequestOptions.current.cancellation?.isCancelled ?? false) {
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
    if (advancedSetting.lanServerMode.value) {
      // Server mode: the host holds the image, so keep THIS device's persistent
      // cache minimal — materialize the LAN bytes to a transient temp file and
      // let the reader load from it instead of bloating the disk cache.
      final String serverCacheKey = normalizedImageCacheKey(
        image.url.isEmpty
            ? 'lan:$imagePageHref|$galleryUrl|$pageIndex'
            : effectiveEHImageUrl(image.url),
      );
      final File tempFile = File(
        path.join(pathService.tempDir.path, 'lan_$serverCacheKey'),
      );
      await tempFile.writeAsBytes(shared.bytes, flush: true);
      return image.copyWith(path: tempFile.path);
    }
    // Without a URL every such image would share one cache entry.
    final String cacheKey = normalizedImageCacheKey(
      image.url.isEmpty
          ? 'lan:$imagePageHref|$galleryUrl|$pageIndex'
          : effectiveEHImageUrl(image.url),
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
    if (imagePageHref.isNotEmpty && image.url.isNotEmpty) {
      await recordImagePage(imagePageHref, image);
    }
    return returnLocalPath ? image.copyWith(path: target.path) : image;
  }

  /// Looks up an image previously received via LAN `upload_cache` or recorded
  /// in the local page manifest and still present on disk. Without
  /// [includePath] the image is loaded by URL like any online image.
  Future<GalleryImage?> lookupLocalCachedImage(
    String imagePageHref, {
    bool includePath = true,
  }) async {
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
    if (_imageCacheDirectoryOverride == null) {
      smartCacheService.recordImageAccess(path.basename(file.path));
    }
    return includePath ? entry.copyWith(path: file.path) : entry;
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
    if (requirePersistence) {
      _manifestDebounceTimer?.cancel();
      _manifestDebounceTimer = null;
      final write = _manifestWrite.then((_) => _saveImagePageManifest());
      _manifestWrite = write.catchError((Object error) {
        log.warning('Save LAN image cache manifest failed: $error');
      });
      await write;
      return;
    }
    _manifestDebounceTimer?.cancel();
    _manifestDebounceTimer = Timer(const Duration(seconds: 1), () {
      _manifestDebounceTimer = null;
      final write = _manifestWrite.then((_) => _saveImagePageManifest());
      _manifestWrite = write.catchError((Object error) {
        log.warning('Save LAN image cache manifest failed: $error');
      });
    });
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
    await _openServer();
    _started = true;
    _registerComputeSettingsListeners();
    _reconnectKeepaliveTimer?.cancel();
    _reconnectKeepaliveTimer = Timer.periodic(
      transportOptions.maintenanceInterval,
      (_) => _runMaintenance(),
    );
    // Cached endpoints of trusted devices do not need to wait for mDNS.
    _reconnectInBackground();
    if (useServiceDiscovery) {
      try {
        await _startServiceDiscovery();
      } on Object catch (error) {
        // Paired devices stay reachable without mDNS; maintenance retries it.
        _discoveryFailed = true;
        _logV2HandlerFailure(error);
      }
    }
    try {
      WidgetsBinding.instance.addObserver(_lifecycleObserver);
    } on Object {
      // No widget binding (plain Dart tests).
    }
    unawaited(androidHost.start());
    _networkAddresses = null;
    unawaited(checkNetworkAddresses());
  });

  Future<void> _openServer() async {
    final HttpServer server = await _bindServer();
    _server = server;
    server.listen(
      (request) => unawaited(_handleRequest(request)),
      onError: (Object error, StackTrace stack) {
        log.warning('LAN peer endpoint failed: $error');
        log.trace(stack);
      },
    );
    await _openTlsStreamServer();
  }

  Future<void> _openTlsStreamServer() async {
    if (_tlsStreamServer != null) {
      return;
    }
    try {
      final LanEphemeralTlsIdentity identity =
          _tlsIdentity ??= await LanEphemeralTlsIdentity.generate(
            random: _secureRandom,
          );
      final HttpServer tlsServer = await HttpServer.bindSecure(
        bindAddress,
        0,
        identity.createServerSecurityContext(),
        shared: false,
      );
      _tlsStreamServer = tlsServer;
      tlsServer.listen(
        (HttpRequest request) {
          final InternetAddress? remote = request.connectionInfo?.remoteAddress;
          if (remote == null || !_isLocalNetworkAddress(remote)) {
            request.response.statusCode = HttpStatus.forbidden;
            unawaited(request.response.close());
            return;
          }
          if (request.uri.path == '/v2/image') {
            unawaited(_handleV2ImageStreamRequest(request));
          } else if (request.uri.path == '/v2/blob') {
            unawaited(_handleV2TlsBlobRequest(request));
          } else {
            request.response.statusCode = HttpStatus.notFound;
            unawaited(request.response.close());
          }
        },
        onError: (Object error, StackTrace stack) {
          log.warning('LAN TLS stream endpoint failed: $error');
          log.trace(stack);
        },
      );
    } on Object catch (error) {
      log.warning('LAN TLS stream server unavailable, using WS fallback: $error');
    }
  }

  /// iOS may reclaim the listening socket of a suspended app without telling
  /// it; every peer that dials this device would then fail until a restart.
  Future<void> _reviveServer() => _runLifecycleSerialized(() async {
    if (!_started) {
      return;
    }
    bool serverAlive = false;
    final HttpServer? server = _server;
    if (server != null) {
      try {
        final Socket socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          server.port,
          timeout: const Duration(seconds: 1),
        );
        socket.destroy();
        serverAlive = true;
      } on Object {
        // Not listening any more.
      }
      if (!serverAlive) {
        // Upgraded peer sockets are detached from the server and stay open.
        _server = null;
        try {
          await server.close(force: true).timeout(const Duration(seconds: 1));
        } on Object {
          // Already gone.
        }
      }
    }
    if (!serverAlive) {
      final HttpServer? oldTls = _tlsStreamServer;
      if (oldTls != null) {
        _tlsStreamServer = null;
        try {
          await oldTls.close(force: true).timeout(const Duration(seconds: 1));
        } on Object {
          // Already gone.
        }
      }
      await _openServer();
      return;
    }
    bool tlsAlive = false;
    final HttpServer? tlsServer = _tlsStreamServer;
    if (tlsServer != null) {
      try {
        final Socket socket = await Socket.connect(
          InternetAddress.loopbackIPv4,
          tlsServer.port,
          timeout: const Duration(seconds: 1),
        );
        socket.destroy();
        tlsAlive = true;
      } on Object {
        // TLS stream listener was reclaimed.
      }
      if (!tlsAlive) {
        _tlsStreamServer = null;
        try {
          await tlsServer
              .close(force: true)
              .timeout(const Duration(seconds: 1));
        } on Object {
          // Already gone.
        }
      }
    }
    if (!tlsAlive) {
      await _openTlsStreamServer();
    }
  });

  /// Prefers the previous port so peers can reach us at a cached endpoint.
  Future<HttpServer> _bindServer() async {
    final int? previous = await trustService.readListenPort();
    if (previous != null) {
      try {
        return await HttpServer.bind(bindAddress, previous, shared: false);
      } on SocketException {
        // The port is taken; fall back to any free one.
      }
    }
    final HttpServer server = await HttpServer.bind(
      bindAddress,
      0,
      shared: false,
    );
    await trustService.saveListenPort(server.port);
    return server;
  }

  void _reconnectInBackground() {
    unawaited(
      trustService.reconnectTrustedDiscoveredPeers().catchError((Object error) {
        _logV2HandlerFailure(error);
      }),
    );
  }

  void _runMaintenance() {
    if (!_started || !trustService.isEnabled) {
      return;
    }
    if (_discoveryFailed) {
      unawaited(_restartServiceDiscovery());
    }
    unawaited(checkNetworkAddresses());
    _reconnectInBackground();
  }

  /// Compares the device's addresses with the previous check.
  Future<void> checkNetworkAddresses() async {
    final Set<String> current;
    try {
      current = (await (_networkAddressesOverride ?? _listAddresses)()).toSet();
    } on Object {
      return;
    }
    final Set<String>? previous = _networkAddresses;
    _networkAddresses = current;
    if (previous != null &&
        (previous.length != current.length || !previous.containsAll(current))) {
      unawaited(notifyNetworkChanged());
    }
  }

  static Future<List<String>> _listAddresses() async => <String>[
    for (final NetworkInterface interface in await NetworkInterface.list())
      for (final InternetAddress address in interface.addresses)
        address.address,
  ];

  /// Restarts discovery, resets the reconnect backoff and reconnects at once.
  Future<void> notifyNetworkChanged() => refreshConnections();

  /// Debounced and single-flight: calls made close together share one refresh,
  /// and calls during a refresh cause exactly one more afterwards.
  Future<void> refreshConnections() {
    if (!_started || !trustService.isEnabled) {
      return Future<void>.value();
    }
    final Completer<void> completer = _refreshCompleter ??= Completer<void>();
    if (_refreshRunning) {
      _refreshAgain = true;
    } else {
      _refreshDebounce?.cancel();
      _refreshDebounce = _timerScheduler.schedule(
        transportOptions.networkChangeDebounce,
        () => unawaited(_runRefresh()),
      );
    }
    return completer.future;
  }

  Future<void> _runRefresh() async {
    _refreshDebounce = null;
    _refreshRunning = true;
    try {
      do {
        _refreshAgain = false;
        if (!_started || !trustService.isEnabled) {
          break;
        }
        connectionRefreshCount++;
        // Known addresses first: restarting mDNS can take seconds.
        final Future<void> peers = trustService
            .refreshConnections(
              probeTimeout: transportOptions.sessionProbeTimeout,
            )
            .catchError(_logV2HandlerFailure);
        try {
          if (Platform.isIOS) {
            await _reviveServer();
          }
          await _restartServiceDiscovery();
        } finally {
          await peers;
        }
      } while (_refreshAgain);
    } on Object catch (error) {
      _logV2HandlerFailure(error);
    } finally {
      _refreshRunning = false;
      _completeRefresh();
    }
  }

  /// Connects one paired device now, at the user's request. Returns whether it
  /// is connected.
  Future<bool> reconnect(String deviceId) async {
    if (!_started || !trustService.isEnabled) {
      return false;
    }
    if (await trustService.reconnect(deviceId)) {
      return true;
    }
    // The address may have changed: look for the device again.
    await refreshConnections();
    return trustService.connectionFor(deviceId).state ==
        LanPeerConnectionState.connected;
  }

  void _completeRefresh() {
    final Completer<void>? completer = _refreshCompleter;
    _refreshCompleter = null;
    completer?.complete();
  }

  @visibleForTesting
  WidgetsBindingObserver get lifecycleObserver => _lifecycleObserver;

  Future<void> _restartServiceDiscovery() => _runLifecycleSerialized(() async {
    if (!useServiceDiscovery || !_started || _server == null) {
      return;
    }
    _discoveryFailed = false;
    try {
      await _stopServiceDiscovery();
      await _startServiceDiscovery();
    } on Object catch (error) {
      _discoveryFailed = true;
      _logV2HandlerFailure(error);
    }
  });

  Future<void> _stopServiceDiscovery() async {
    await _discoverySubscription?.cancel();
    _discoverySubscription = null;
    final BonsoirDiscovery? discovery = _discovery;
    _discovery = null;
    if (discovery != null && !discovery.isStopped) {
      await _stopQuietly(discovery.stop);
    }
    final BonsoirBroadcast? broadcast = _broadcast;
    _broadcast = null;
    if (broadcast != null && !broadcast.isStopped) {
      await _stopQuietly(broadcast.stop);
    }
  }

  /// A platform call that never returns must not block every later start, stop
  /// and refresh.
  Future<void> _stopQuietly(Future<void> Function() stop) async {
    try {
      await stop().timeout(const Duration(seconds: 5));
    } on Object catch (error) {
      _logV2HandlerFailure(error);
    }
  }

  Future<void> stop() => _runLifecycleSerialized(_stopInternal);

  Future<void> _stopInternal() async {
    _started = false;
    _reconnectKeepaliveTimer?.cancel();
    _reconnectKeepaliveTimer = null;
    _disposeComputeSettingsListeners();
    _activeComputeAdvertisers.clear();
    _activeComputeRuntimes.clear();
    _computeArtifacts.clear();
    _streamTokens.clear();
    _tlsBlobs.clear();
    _pageThumbnails.clear();
    _byteFetches.cancelAll();
    _fileFetches.cancelAll();
    _recentPageBytes.clear();
    _recentPageFiles.clear();
    if (_manifestDebounceTimer != null) {
      _manifestDebounceTimer?.cancel();
      _manifestDebounceTimer = null;
      if (_persistImagePageManifest) {
        await _manifestWrite
            .then((_) => _saveImagePageManifest())
            .catchError((Object _) {});
      }
    }
    _lanFastHttpClient?.close(force: true);
    _lanFastHttpClient = null;
    _lanPrefetchHttpClient?.close(force: true);
    _lanPrefetchHttpClient = null;
    for (final HttpClient client in _pinnedFastHttpClients.values) {
      client.close(force: true);
    }
    _pinnedFastHttpClients.clear();
    for (final HttpClient client in _pinnedPrefetchHttpClients.values) {
      client.close(force: true);
    }
    _pinnedPrefetchHttpClients.clear();
    _refreshDebounce?.cancel();
    _refreshDebounce = null;
    if (!_refreshRunning) {
      _completeRefresh();
    }
    try {
      WidgetsBinding.instance.removeObserver(_lifecycleObserver);
    } on Object {
      // No widget binding (plain Dart tests).
    }
    trustService.cancelRetries();
    for (final _LanPairingHandshake handshake
        in _pairingHandshakes.values.toList()) {
      handshake.dispose();
    }
    _pairingHandshakes.clear();
    await androidHost.stop();
    await _stopServiceDiscovery();
    await _tlsStreamServer?.close(force: true);
    _tlsStreamServer = null;
    await _server?.close(force: true);
    _server = null;
    for (final WebSocket socket in _acceptedSockets.toList()) {
      // Not awaited: an unresponsive peer must not delay stopping.
      unawaited(
        socket.close(WebSocketStatus.goingAway).catchError((Object _) {}),
      );
    }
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
        if (isLiteEdition) 'lite': '1',
        // Kept short: Android rejects TXT entries of 255 bytes or more, and
        // the session capabilities are negotiated in `hello` anyway.
        'caps': <String>[
          if (_securePairingEnabled) LanSecurePairing.capability,
          if (_sessionCapabilities.contains(
            LanProtocolV2.tokenRotationCapability,
          ))
            LanProtocolV2.tokenRotationCapability,
        ].join(','),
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

  List<String> get _sessionCapabilities => <String>[
    for (final String capability in LanComputeRuntime.sessionCapabilities)
      if (!transportOptions.disabledCapabilities.contains(capability))
        capability,
  ];

  bool get _securePairingEnabled =>
      !transportOptions.disabledCapabilities.contains(
        LanSecurePairing.capability,
      );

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
      capabilities:
          (service.attributes['caps'] ?? '')
              .split(',')
              .where((String capability) => capability.isNotEmpty)
              .toSet(),
      isLiteEdition: service.attributes['lite'] == '1',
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
    if (_server == null && trustService.isEnabled) {
      await _reviveServer();
    }
    Future<LanPairingExchange> legacy() => _requestLegacyPairing(
      peer: peer,
      localDeviceId: localDeviceId,
      localIdentityPublicKey: localIdentityPublicKey,
      localIdentityFingerprint: localIdentityFingerprint,
    );
    try {
      if (!_securePairingEnabled) {
        return await legacy();
      }
      final LanPairingExchange? secure = await _requestSecurePairing(
        peer: peer,
        localDeviceId: localDeviceId,
        localIdentityPublicKey: localIdentityPublicKey,
      );
      if (secure != null) {
        return secure;
      }
      // The peer has no secure endpoint. Only a genuinely old peer may use the
      // plaintext path, and only after an explicit warning.
      if (trustService.peerSupportsSecurePairing(peer)) {
        throw const LanPairingDowngradeException();
      }
      if (!await trustService.confirmOutgoingPairing(
        peer: peer,
        verificationCode: null,
        legacy: true,
      )) {
        throw const LanPairingRejectedException();
      }
      return await legacy();
    } on FormatException catch (error) {
      // A decoder error quotes its input, which can contain a token.
      if (error.source == null) {
        rethrow;
      }
      throw const FormatException('Invalid LAN pairing message');
    }
  }

  /// Null when the peer does not serve secure pairing.
  Future<LanPairingExchange?> _requestSecurePairing({
    required LanDiscoveredPeer peer,
    required String localDeviceId,
    required String localIdentityPublicKey,
  }) async {
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    LanSecureSession? session;
    try {
      final String ephemeralPublic = _encodeBytes(
        (await ephemeral.extractPublicKey()).bytes,
      );
      final LanPairingParty initiator = LanPairingParty(
        deviceId: localDeviceId,
        displayName: trustService.localDisplayName,
        identityPublicKey: localIdentityPublicKey,
        port: _server?.port ?? 0,
        protocolVersion: protocolVersion,
        capabilities: const <String>[LanSecurePairing.capability],
        ephemeralPublicKey: ephemeralPublic,
        nonce: _randomBase64Url(32),
      );
      final String commitment = LanSecurePairing.commitment(
        identityPublicKey: initiator.identityPublicKey,
        ephemeralPublicKey: initiator.ephemeralPublicKey,
        nonce: initiator.nonce,
      );
      final Map<String, dynamic> hello;
      try {
        hello = await _postJson(peer, LanSecurePairing.startPath, {
          'v': LanSecurePairing.version,
          'deviceId': initiator.deviceId,
          'displayName': initiator.displayName,
          'identityPublicKey': initiator.identityPublicKey,
          'identityFingerprint': trustService.localIdentityFingerprint,
          'port': initiator.port,
          'protocolVersion': initiator.protocolVersion,
          'capabilities': initiator.capabilities,
          'commitment': commitment,
        }, timeout: const Duration(seconds: 10));
      } on _LanHttpStatusException catch (error) {
        if (error.statusCode == HttpStatus.notFound) {
          return null;
        }
        rethrow;
      }
      if (hello['deviceId'] != peer.deviceId ||
          hello['identityPublicKey'] != peer.identityPublicKey ||
          hello['identityFingerprint'] != peer.identityFingerprint) {
        throw const FormatException('LAN pairing identity changed');
      }
      final String pairingId = _requireString(hello, 'pairingId');
      final LanPairingParty responder = LanPairingParty(
        deviceId: peer.deviceId,
        displayName: _requireString(hello, 'displayName'),
        identityPublicKey: peer.identityPublicKey,
        protocolVersion: hello['protocolVersion'] as int? ?? 0,
        capabilities: _pairingCapabilities(hello),
        ephemeralPublicKey: _require32Bytes(hello, 'ephemeralPublicKey'),
        nonce: _require32Bytes(hello, 'nonce'),
      );
      final List<int> transcript = LanSecurePairing.transcript(
        pairingId: pairingId,
        commitment: commitment,
        initiator: initiator,
        responder: responder,
      );
      final Map<String, dynamic> revealed = await _postJson(
        peer,
        LanSecurePairing.revealPath,
        {
          'pairingId': pairingId,
          'ephemeralPublicKey': initiator.ephemeralPublicKey,
          'nonce': initiator.nonce,
          'signature': _encodeBytes(
            await trustService.signChallenge(
              LanSecurePairing.signedMessage(
                transcript,
                LanSecurePairing.initiatorRole,
              ),
            ),
          ),
        },
        timeout: const Duration(seconds: 10),
      );
      if (!await LanSecurePairing.verify(
        identityPublicKey: peer.identityPublicKey,
        message: LanSecurePairing.signedMessage(
          transcript,
          LanSecurePairing.responderRole,
        ),
        signature: revealed['signature'] as String? ?? '',
      )) {
        throw const FormatException('Invalid LAN pairing response signature');
      }
      session = await LanSecurePairing.deriveSession(
        localEphemeralKeyPair: ephemeral,
        initiator: initiator,
        responder: responder,
        transcript: transcript,
        isInitiator: true,
      );
      final bool confirmed = await trustService.confirmOutgoingPairing(
        peer: peer,
        verificationCode: LanSecurePairing.verificationCode(transcript),
        legacy: false,
      );
      final String localToken = _randomBase64Url(32);
      final Future<Map<String, dynamic>> sent = _postJson(
        peer,
        LanSecurePairing.confirmPath,
        {
          'pairingId': pairingId,
          'record': await session.encrypt(<String, dynamic>{
            'type': confirmed ? 'pair_token' : 'pair_cancel',
            if (confirmed) 'accessToken': localToken,
          }),
        },
        timeout: const Duration(minutes: 2, seconds: 10),
      );
      if (!confirmed) {
        // Telling the peer to drop its prompt is best effort.
        await sent.then<void>((_) {}, onError: (Object _) {});
        throw const LanPairingRejectedException();
      }
      final Map<String, dynamic> response = await sent;
      final Map<String, dynamic>? accepted = await session.decrypt(
        Map<String, dynamic>.from(response['record'] as Map? ?? const {}),
      );
      if (accepted == null || accepted['type'] != 'pair_accept') {
        throw const FormatException('Invalid LAN pairing response');
      }
      return LanPairingExchange(
        remoteAccessToken: _requireString(accepted, 'accessToken'),
        localInboundAccessToken: localToken,
        secure: true,
      );
    } finally {
      session?.close();
      ephemeral.destroy();
    }
  }

  String _requireString(Map<String, dynamic> body, String key) {
    final Object? value = body[key];
    if (value is! String || value.isEmpty || value.length > 512) {
      throw const FormatException('Invalid LAN pairing message');
    }
    return value;
  }

  String _require32Bytes(Map<String, dynamic> body, String key) {
    final String value = _requireString(body, key);
    if (_decodeBytes(value).length != 32) {
      throw const FormatException('Invalid LAN pairing message');
    }
    return value;
  }

  List<String> _pairingCapabilities(Map<String, dynamic> body) {
    final List<String> capabilities =
        (body['capabilities'] as List? ?? const []).whereType<String>().toList();
    if (!capabilities.contains(LanSecurePairing.capability)) {
      throw const FormatException('LAN pairing capability missing');
    }
    return capabilities;
  }

  Future<LanPairingExchange> _requestLegacyPairing({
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
    final _LanConnectRace race = _LanConnectRace();
    final Completer<LanPeerSession> result = Completer<LanPeerSession>();
    Timer? stagger;
    int next = 0;
    int running = 0;
    (Object, StackTrace)? failure;

    void startNext() {
      stagger?.cancel();
      stagger = null;
      if (result.isCompleted || next >= hosts.length) {
        return;
      }
      final int attempt = next;
      final String host = hosts[next++];
      running++;
      if (next < hosts.length) {
        stagger = Timer(transportOptions.connectStagger, startNext);
      }
      _connectV2Host(
        peer: peer,
        host: host,
        accessToken: accessToken,
        expectedIdentityPublicKey: expectedIdentityPublicKey,
        expectedIdentityFingerprint: expectedIdentityFingerprint,
        race: race,
        attempt: attempt,
      ).then(
        (LanPeerSession session) {
          running--;
          stagger?.cancel();
          result.complete(session);
          race.abortAllExcept(attempt);
        },
        onError: (Object error, StackTrace stack) {
          running--;
          if (result.isCompleted) {
            return;
          }
          // An identity or protocol error says more than "unreachable".
          if (failure == null || failure!.$1 is! FormatException) {
            failure = (error, stack);
          }
          if (next < hosts.length) {
            startNext();
          } else if (running == 0) {
            result.completeError(failure!.$1, failure!.$2);
          }
        },
      );
    }

    startNext();
    return result.future;
  }

  Future<LanPeerSession> _connectV2Host({
    required LanDiscoveredPeer peer,
    required String host,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
    required _LanConnectRace race,
    required int attempt,
  }) async {
    final Uri uri = Uri(
      scheme: 'ws',
      host: host,
      port: peer.port,
      path: '/v1/session',
    );
    final HttpClient httpClient = createLanHttpClient();
    race.onAbort(attempt, () => httpClient.close(force: true));
    bool timedOut = false;
    final Future<WebSocket> connectFuture = WebSocket.connect(
      uri.toString(),
      customClient: httpClient,
      // Records are encrypted, so deflate only costs CPU time.
      compression: CompressionOptions.compressionOff,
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
        transportOptions.connectTimeout,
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
    socket.pingInterval = transportOptions.pingInterval;
    final StreamIterator<dynamic> iterator = StreamIterator(socket);
    race.onAbort(attempt, () => unawaited(socket.close()));
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    bool claimed = false;
    try {
      if (race.isAborted(attempt)) {
        throw const SocketException('LAN connection attempt superseded');
      }
      final SimplePublicKey ephemeralPublic =
          await ephemeral.extractPublicKey();
      final Map<String, dynamic> clientHello = <String, dynamic>{
        'type': 'hello',
        'versions': [LanProtocolV2.version, LanProtocolV2.legacyVersion],
        'deviceId': trustService.localDeviceId,
        'identityFingerprint': trustService.localIdentityFingerprint,
        'ephemeralPublicKey': _encodeBytes(ephemeralPublic.bytes),
        'nonce': _randomBase64Url(32),
        'capabilities': _sessionCapabilities,
        'isLiteEdition': isLiteEdition,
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
      trustService.recordPeerEdition(
        peer.deviceId,
        isLiteEdition: serverHello['isLiteEdition'] == true,
      );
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
      // Only one attempt at a time may authenticate, and none after a winner:
      // the host registers a session on `auth`, so losers never create one.
      if (!await race.claim()) {
        throw const SocketException('LAN connection attempt superseded');
      }
      claimed = true;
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
      final bool supportsBidirectional = negotiatedCaps.contains(
        LanProtocolV2.bidirectionalCapability,
      );
      final _LanV2SocketChannel channel = _LanV2SocketChannel(
        socket: socket,
        iterator: iterator,
        secureSession: secureSession,
        capabilities: negotiatedCaps,
        timerScheduler: _timerScheduler,
        remoteHost: _normalizeIp(host),
        onSent:
            (int bytes) =>
                trustService.recordTrafficSent(bytes, deviceId: peer.deviceId),
        onReceived:
            (int bytes) =>
                trustService.recordTrafficReceived(bytes, deviceId: peer.deviceId),
      );
      race.settle(success: true);
      final _LanComputeSessionArtifacts peerArtifacts =
          _LanComputeSessionArtifacts();
      LanComputeHostRuntime? outboundComputeRuntime;
      Future<void> Function()? outboundComputeAdvertiser;
      if (supportsBidirectional &&
          negotiatedCaps.contains(LanComputeRuntime.sessionCapability)) {
        final LanComputeExecutorIdentity hostIdentity =
            LanComputeExecutorIdentity(
              deviceId: trustService.localDeviceId,
              executorId: _computeExecutorId,
              platform: _computePlatform,
            );
        outboundComputeRuntime = LanComputeHostRuntime(
          executorIdentity: hostIdentity,
          remoteDeviceId: peer.deviceId,
          isAuthorized: (LanComputeCapability capability) {
            final TrustedLanDevice? current = trustService.deviceById(
              peer.deviceId,
            );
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
            peerArtifacts.recordReadable(
              message.output.hash,
              message.output.kind,
              message.output.sizeBytes,
              uploadedByPeer: false,
            );
          }
          await channel.send(LanComputeRuntime.envelope(message));
        }
        Future<void> advertiseNow() =>
            outboundComputeRuntime!.advertise(sendComputeMessage);
        outboundComputeAdvertiser = advertiseNow;
        _activeComputeAdvertisers.add(advertiseNow);
        _activeComputeRuntimes.add(outboundComputeRuntime);
        unawaited(advertiseNow().catchError(_logV2HandlerFailure));
      }
      final _WebSocketLanPeerSession session = _WebSocketLanPeerSession(
        socket,
        iterator,
        onBytesReceived: (int bytes) =>
            trustService.recordTrafficReceived(bytes, deviceId: peer.deviceId),
        supportsImageCache: true,
        capabilities: negotiatedCaps,
        timerScheduler: _timerScheduler,
        secureSession: secureSession,
        secureChannel: channel,
        requestOverallTimeout: transportOptions.requestOverallTimeout,
        remoteEndpoint: LanEndpoint(host: host, port: peer.port),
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
        onIncomingComputeEnvelope:
            outboundComputeRuntime == null
                ? null
                : (Map<String, dynamic> message, _LanV2SocketChannel ch) async {
                  await outboundComputeRuntime!.handleEnvelope(
                    message,
                    (LanComputeMessage response) async {
                      if (response is LanComputeTerminalResult) {
                        peerArtifacts.recordReadable(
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
      final LanComputeHostRuntime? runtimeToClose = outboundComputeRuntime;
      final Future<void> Function()? advertiserToRemove =
          outboundComputeAdvertiser;
      unawaited(
        session.closed
            .then((_) async {
              _endServedSession(channel.sessionKey);
              if (advertiserToRemove != null) {
                _activeComputeAdvertisers.remove(advertiserToRemove);
              }
              if (runtimeToClose != null) {
                _activeComputeRuntimes.remove(runtimeToClose);
                await runtimeToClose.close();
              }
            })
            .catchError(_logV2HandlerFailure),
      );
      return session;
    } on Object {
      if (claimed) {
        race.settle(success: false);
      }
      ephemeral.destroy();
      final bool rejected =
          socket.closeCode == WebSocketStatus.policyViolation &&
          socket.closeReason == 'auth_failed';
      // Do not hold up the next candidate on the closing handshake.
      unawaited(iterator.cancel());
      unawaited(socket.close());
      if (rejected) {
        throw const FormatException(LanConnectionSnapshot.authFailedError);
      }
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
        if (!trustService.isEnabled) {
          await _sendJson(request.response, HttpStatus.serviceUnavailable, {
            'error': 'lan_disabled',
          });
          return;
        }
        await _sendJson(request.response, HttpStatus.ok, _localIdentityJson());
        return;
      }
      if (request.method == 'POST' && request.uri.path == '/v1/pair') {
        await _handlePairRequest(request);
        return;
      }
      if (request.method == 'POST' &&
          _securePairingEnabled &&
          request.uri.path.startsWith('/v1/pair/secure/')) {
        await _handleSecurePairing(request);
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
      // Pairing errors can quote request bodies; log only their type.
      log.warning(
        'LAN request failed: '
        '${request.uri.path.startsWith('/v1/pair') ? error.runtimeType : error}',
      );
      log.trace(stack);
      try {
        await _sendJson(request.response, HttpStatus.badRequest, {
          'error': 'invalid_request',
        });
      } on Object {
        try {
          await request.response.close();
        } on Object {
          // Response already closed or headers already sent.
        }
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
    if (_securePairingEnabled && trustService.peerSupportsSecurePairing(peer)) {
      await _sendJson(request.response, HttpStatus.forbidden, {
        'error': 'secure_pairing_required',
      });
      return;
    }
    final LanPairingAcceptance? acceptance = await trustService
        .requestIncomingPairingApproval(
          peer: peer,
          remoteAccessToken: body['accessTokenForRemote'] as String? ?? '',
          legacy: _securePairingEnabled,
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

  Future<void> _handleSecurePairing(HttpRequest request) async {
    if (!trustService.isEnabled) {
      await _sendJson(request.response, HttpStatus.serviceUnavailable, {
        'error': 'lan_disabled',
      });
      return;
    }
    final Map<String, dynamic> body = await _readJson(request);
    switch (request.uri.path) {
      case LanSecurePairing.startPath:
        await _handlePairingStart(request, body);
      case LanSecurePairing.revealPath:
        await _handlePairingReveal(request, body);
      case LanSecurePairing.confirmPath:
        await _handlePairingConfirm(request, body);
      default:
        await _sendJson(request.response, HttpStatus.notFound, {
          'error': 'not_found',
        });
    }
  }

  Future<void> _handlePairingStart(
    HttpRequest request,
    Map<String, dynamic> body,
  ) async {
    final String deviceId = _requireString(body, 'deviceId');
    final String publicKey = _require32Bytes(body, 'identityPublicKey');
    _require32Bytes(body, 'commitment');
    _requireString(body, 'displayName');
    _pairingCapabilities(body);
    if (body['v'] != LanSecurePairing.version ||
        TrustedLanDevice.fingerprintForPublicKey(publicKey) !=
            body['identityFingerprint']) {
      throw const FormatException('Invalid LAN pairing request');
    }
    // Both sides dialing at once: the smaller id keeps its own attempt.
    if (trustService.isPairingWith(deviceId) &&
        trustService.localDeviceId.compareTo(deviceId) < 0) {
      await _sendJson(request.response, HttpStatus.conflict, {
        'error': 'pairing_busy',
      });
      return;
    }
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    final LanPairingParty responder = LanPairingParty(
      deviceId: trustService.localDeviceId,
      displayName: trustService.localDisplayName,
      identityPublicKey: trustService.localIdentityPublicKey,
      protocolVersion: protocolVersion,
      capabilities: const <String>[LanSecurePairing.capability],
      ephemeralPublicKey: _encodeBytes(
        (await ephemeral.extractPublicKey()).bytes,
      ),
      nonce: _randomBase64Url(32),
    );
    final _LanPairingHandshake handshake = _LanPairingHandshake(
      pairingId: _randomBase64Url(18),
      start: body,
      ephemeral: ephemeral,
      responder: responder,
    );
    while (_pairingHandshakes.length >= 16) {
      _pairingHandshakes.remove(_pairingHandshakes.keys.first)!.dispose();
    }
    _pairingHandshakes[handshake.pairingId] = handshake;
    handshake.expiry = _timerScheduler.schedule(
      const Duration(minutes: 5),
      () => _pairingHandshakes.remove(handshake.pairingId)?.dispose(),
    );
    await _sendJson(request.response, HttpStatus.ok, {
      'pairingId': handshake.pairingId,
      'deviceId': responder.deviceId,
      'displayName': responder.displayName,
      'identityPublicKey': responder.identityPublicKey,
      'identityFingerprint': trustService.localIdentityFingerprint,
      'protocolVersion': responder.protocolVersion,
      'capabilities': responder.capabilities,
      'ephemeralPublicKey': responder.ephemeralPublicKey,
      'nonce': responder.nonce,
    });
  }

  Future<void> _handlePairingReveal(
    HttpRequest request,
    Map<String, dynamic> body,
  ) async {
    final _LanPairingHandshake? handshake =
        _pairingHandshakes[body['pairingId']];
    if (handshake == null || handshake.revealed) {
      throw const FormatException('Unknown LAN pairing');
    }
    handshake.revealed = true;
    try {
      final Map<String, dynamic> start = handshake.start;
      final LanPairingParty initiator = LanPairingParty(
        deviceId: start['deviceId'] as String,
        displayName: start['displayName'] as String,
        identityPublicKey: start['identityPublicKey'] as String,
        port: start['port'] as int? ?? 0,
        protocolVersion: start['protocolVersion'] as int? ?? 0,
        capabilities: _pairingCapabilities(start),
        ephemeralPublicKey: _require32Bytes(body, 'ephemeralPublicKey'),
        nonce: _require32Bytes(body, 'nonce'),
      );
      final String commitment = start['commitment'] as String;
      if (LanSecurePairing.commitment(
            identityPublicKey: initiator.identityPublicKey,
            ephemeralPublicKey: initiator.ephemeralPublicKey,
            nonce: initiator.nonce,
          ) !=
          commitment) {
        throw const FormatException('LAN pairing commitment mismatch');
      }
      final List<int> transcript = LanSecurePairing.transcript(
        pairingId: handshake.pairingId,
        commitment: commitment,
        initiator: initiator,
        responder: handshake.responder,
      );
      if (!await LanSecurePairing.verify(
        identityPublicKey: initiator.identityPublicKey,
        message: LanSecurePairing.signedMessage(
          transcript,
          LanSecurePairing.initiatorRole,
        ),
        signature: body['signature'] as String? ?? '',
      )) {
        throw const FormatException('Invalid LAN pairing signature');
      }
      handshake.session = await LanSecurePairing.deriveSession(
        localEphemeralKeyPair: handshake.ephemeral,
        initiator: initiator,
        responder: handshake.responder,
        transcript: transcript,
        isInitiator: false,
      );
      final List<int> signature = await trustService.signChallenge(
        LanSecurePairing.signedMessage(
          transcript,
          LanSecurePairing.responderRole,
        ),
      );
      handshake.approval = trustService.requestIncomingPairingApproval(
        peer: LanDiscoveredPeer(
          deviceId: initiator.deviceId,
          displayName: initiator.displayName,
          host: request.connectionInfo!.remoteAddress.address,
          port: initiator.port,
          identityPublicKey: initiator.identityPublicKey,
          identityFingerprint: TrustedLanDevice.fingerprintForPublicKey(
            initiator.identityPublicKey,
          ),
          protocolVersion: initiator.protocolVersion,
          capabilities: initiator.capabilities.toSet(),
        ),
        deferredRemoteAccessToken: handshake.remoteToken.future,
        verificationCode: LanSecurePairing.verificationCode(transcript),
      );
      // Awaited in `confirm`.
      handshake.approval!.ignore();
      await _sendJson(request.response, HttpStatus.ok, {
        'signature': _encodeBytes(signature),
      });
    } on Object {
      _pairingHandshakes.remove(handshake.pairingId)?.dispose();
      rethrow;
    }
  }

  Future<void> _handlePairingConfirm(
    HttpRequest request,
    Map<String, dynamic> body,
  ) async {
    final _LanPairingHandshake? handshake =
        _pairingHandshakes[body['pairingId']];
    final LanSecureSession? session = handshake?.session;
    final Future<LanPairingAcceptance?>? approval = handshake?.approval;
    if (handshake == null || session == null || approval == null) {
      throw const FormatException('Unknown LAN pairing');
    }
    _pairingHandshakes.remove(handshake.pairingId);
    try {
      final Map<String, dynamic>? message = await session.decrypt(
        Map<String, dynamic>.from(body['record'] as Map? ?? const {}),
      );
      final Object? token = message?['accessToken'];
      handshake.remoteToken.complete(
        message?['type'] == 'pair_token' && token is String ? token : null,
      );
      final LanPairingAcceptance? acceptance = await approval;
      if (acceptance == null) {
        await _sendJson(request.response, HttpStatus.forbidden, {
          'error': 'pairing_declined',
        });
        return;
      }
      await _sendJson(request.response, HttpStatus.ok, {
        'record': await session.encrypt(<String, dynamic>{
          'type': 'pair_accept',
          'accessToken': acceptance.accessTokenForRemote,
        }),
      });
    } finally {
      handshake.dispose();
    }
  }

  Future<void> _handleSessionRequest(HttpRequest request) async {
    final String? remoteHost = request.connectionInfo?.remoteAddress.address;
    final WebSocket socket = await WebSocketTransformer.upgrade(
      request,
      compression: CompressionOptions.compressionOff,
    );
    socket.pingInterval = transportOptions.pingInterval;
    final StreamIterator<dynamic> iterator = StreamIterator(socket);
    _acceptedSockets.add(socket);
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
      _acceptedSockets.remove(socket);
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
    // Tracked before authentication so revocation also ends a handshake.
    final void Function()? untrack = trustService.trackPeerSocket(
      deviceId,
      () => socket.close(WebSocketStatus.normalClosure),
    );
    if (untrack == null) {
      await socket.close(WebSocketStatus.policyViolation, 'auth_failed');
      return;
    }
    final SimpleKeyPair ephemeral = await X25519().newKeyPair();
    LanComputeHostRuntime? computeRuntime;
    Future<void> Function()? computeAdvertiser;
    bool inboundRegistered = false;
    final _LanComputeSessionArtifacts sessionArtifacts =
        _LanComputeSessionArtifacts();
    _LanV2SocketChannel? openChannel;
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
          _sessionCapabilities,
        ),
        'isLiteEdition': isLiteEdition,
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
      final bool supportsBidirectional = negotiatedCaps.contains(
        LanProtocolV2.bidirectionalCapability,
      );
      final _LanV2SocketChannel channel = _LanV2SocketChannel(
        socket: socket,
        iterator: iterator,
        secureSession: secureSession,
        capabilities: negotiatedCaps,
        timerScheduler: _timerScheduler,
        remoteHost: _normalizeIp(remoteHost),
        onSent:
            (int bytes) =>
                trustService.recordTrafficSent(bytes, deviceId: deviceId),
        onReceived:
            (int bytes) =>
                trustService.recordTrafficReceived(bytes, deviceId: deviceId),
      );
      openChannel = channel;
      await channel.send(<String, dynamic>{
        'type': 'auth_ack',
        'capabilities': serverHello['capabilities'],
      });
      trustService.recordPeerEdition(
        deviceId,
        isLiteEdition: clientHello['isLiteEdition'] == true,
      );
      trustService.registerInboundSession(deviceId);
      inboundRegistered = true;
      final int listenPort = (auth['serverPort'] as num?)?.toInt() ?? 0;
      if (remoteHost != null && listenPort > 0 && listenPort <= 65535) {
        trustService.rememberEndpoint(
          deviceId,
          LanEndpoint(host: remoteHost, port: listenPort),
        );
      }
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
          requestOverallTimeout: transportOptions.requestOverallTimeout,
          remoteEndpoint:
              (remoteHost != null && listenPort > 0 && listenPort <= 65535)
                  ? LanEndpoint(host: remoteHost, port: listenPort)
                  : null,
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
      untrack();
      openChannel?.close();
      if (inboundRegistered) {
        // Compute tasks end with this session's own runtime below.
        _endServedSession(openChannel!.sessionKey);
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
      if (operation == 'ping') {
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': true,
        });
      } else if (operation == 'cancel_request') {
        final Object? target = (message['params'] as Map?)?['requestId'];
        if (target is String) {
          channel.cancelHostRequest(target);
        }
      } else if ((operation == 'rotate_token' ||
              operation == 'commit_token') &&
          channel.capabilities.contains(
            LanProtocolV2.tokenRotationCapability,
          )) {
        String? token;
        bool ok = false;
        if (operation == 'rotate_token') {
          token = await trustService.issueRotatedToken(deviceId);
          ok = token != null;
        } else {
          final Object? hash = (message['params'] as Map?)?['tokenHash'];
          ok =
              hash is String &&
              await trustService.commitRotatedToken(deviceId, hash);
        }
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': ok,
          if (token != null) 'token': token,
        });
      } else if (operation == 'list_galleries') {
        await _handleV2ListGalleries(channel, deviceId, requestId, message);
      } else if (operation == 'list_cached_galleries') {
        await _handleV2ListCachedGalleries(channel, deviceId, requestId, message);
      } else if (operation == 'cached_gallery_pages') {
        await _handleV2CachedGalleryPages(channel, deviceId, requestId, message);
      } else if (operation == 'gallery_manifest') {
        await _handleV2GalleryManifest(channel, deviceId, requestId, message);
      } else if (operation == 'cache_image') {
        _scheduleImageRequest(
          channel,
          requestId,
          operation,
          message,
          (_LanHostRequest job) =>
              _handleV2Image(channel, deviceId, message, job),
          () => <String, dynamic>{'type': 'image_miss', 'id': requestId},
        );
      } else if (operation == 'page_thumbnail') {
        unawaited(
          _pageThumbnailTasks
              .run<void>(
                () => _handleV2PageThumbnail(
                  channel,
                  deviceId,
                  requestId,
                  message,
                ),
              )
              .catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'image_stream_url') {
        await _handleV2ImageStreamUrl(channel, deviceId, requestId, message);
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
      } else if (operation == 'upload_logs') {
        await _handleV2UploadLogs(channel, deviceId, requestId, message);
      } else if (operation == 'push_login_state') {
        await _handleV2PushLoginState(channel, deviceId, requestId, message);
      } else if (operation == 'account_pool') {
        await _handleV2AccountPool(channel, deviceId, requestId);
      } else if (operation == 'push_account_pool') {
        await _handleV2PushAccountPool(channel, deviceId, requestId, message);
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
        _scheduleImageRequest(
          channel,
          requestId,
          operation,
          message,
          (_LanHostRequest job) =>
              _handleV2FetchUrlImage(channel, deviceId, message, job),
          () => <String, dynamic>{
            'type': 'response',
            'id': requestId,
            'op': 'fetch_url_image',
            'ok': false,
            'error': 'fetch_failed',
          },
        );
      } else if (operation == 'inpaint_and_embed') {
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.translationCompute,
          LanSharePermission.ocrCompute,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        if (binaryPayload != null && binaryPayload.isNotEmpty) {
          params['imageBytes'] = binaryPayload;
        }
        unawaited(
          _heavyRemoteTasks
              .run<void>(() async {
                final ({List<int> bytes, bool embedded})? result =
                    remoteInpaintEmbedHandler != null
                        ? await remoteInpaintEmbedHandler!(params)
                        : null;
                final bool ok = result != null && result.bytes.isNotEmpty;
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
              })
              .catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'fetch_blob') {
        await _handleV2FetchBlob(channel, deviceId, requestId, message);
      } else if (operation == 'gallery_download_status') {
        await _handleV2GalleryDownloadStatus(
          channel,
          deviceId,
          requestId,
          message,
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
      } else if (operation == 'sync_permissions') {
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final List<dynamic> rawPerms =
            params['permissions'] is List
                ? params['permissions'] as List<dynamic>
                : const <dynamic>[];
        final bool peerIsLite =
            trustService.discoveredPeers
                .cast<LanDiscoveredPeer?>()
                .firstWhere(
                  (LanDiscoveredPeer? p) => p?.deviceId == deviceId,
                  orElse: () => null,
                )
                ?.isLiteEdition ==
            true;
        final bool disableAi = isLiteEdition || peerIsLite;
        final Set<LanSharePermission> parsed = <LanSharePermission>{};
        for (final dynamic item in rawPerms) {
          final String name = item?.toString().trim() ?? '';
          for (final LanSharePermission perm in LanSharePermission.values) {
            if (perm.name == name) {
              if (!disableAi || !perm.isAiFeature) {
                parsed.add(perm);
              }
              break;
            }
          }
        }
        if (parsed.isNotEmpty) {
          await trustService.applySyncedPermissions(
            deviceId,
            parsed,
            syncSelectionReviewed: true,
          );
        }
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': parsed.isNotEmpty,
          'data': <String, dynamic>{
            'permissions': parsed.map((p) => p.name).toList(growable: false),
          },
        });
      } else if (operation == 'list_ai_models') {
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.ocrCompute,
          LanSharePermission.translationCompute,
          LanSharePermission.superResolutionCompute,
          LanSharePermission.modelManagement,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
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
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.modelManagement,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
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
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.modelManagement,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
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
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.modelManagement,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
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
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.translationCompute,
          LanSharePermission.ocrCompute,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        )
          ..['_deviceId'] = deviceId
          ..['_sessionKey'] = channel.sessionKey
          ..['_requestId'] = requestId;
        final String ttsCancelKey = '${channel.sessionKey}|$requestId';
        (_pendingRemoteTtsKeysBySession[channel.sessionKey] ??= <String>{}).add(
          ttsCancelKey,
        );
        unawaited(
          _ttsRemoteTasks
              .run<void>(() async {
                _pendingRemoteTtsKeysBySession[channel.sessionKey]
                    ?.remove(ttsCancelKey);
                if (_cancelledRemoteTtsKeys.remove(ttsCancelKey)) {
                  log.debug(
                    'LAN remote TTS skipped (cancelled in queue): $ttsCancelKey',
                  );
                  return;
                }
                final List<int>? audioBytes =
                    remoteTtsSynthesizeHandler != null
                        ? await remoteTtsSynthesizeHandler!(params)
                        : null;
                _cancelledRemoteTtsKeys.remove(ttsCancelKey);
                final bool ok = audioBytes != null && audioBytes.isNotEmpty;
                if (ok &&
                    await _trySendTlsBlobResponse(
                      channel: channel,
                      requestId: requestId,
                      operation: operation,
                      deviceId: deviceId,
                      bytes: audioBytes,
                      contentType: 'application/octet-stream',
                    )) {
                  return;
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
              })
              .catchError(_logV2HandlerFailure),
        );
      } else if (operation == 'cancel_super_resolve') {
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.superResolutionCompute,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        );
        final String targetRequestId = params['requestId']?.toString() ?? '';
        if (targetRequestId.isNotEmpty) {
          if (_cancelledRemoteSrKeys.length >= 256) {
            _cancelledRemoteSrKeys.remove(_cancelledRemoteSrKeys.first);
          }
          _cancelledRemoteSrKeys.add(
            '${channel.sessionKey}|$targetRequestId',
          );
          remoteSuperResolveCancelHandler?.call(
            channel.sessionKey,
            targetRequestId,
          );
        }
        await channel.send(<String, dynamic>{
          'type': 'response',
          'id': requestId,
          'op': operation,
          'ok': true,
        });
      } else if (operation == 'super_resolve_image') {
        if (!_hasAnyPermission(deviceId, const {
          LanSharePermission.superResolutionCompute,
        })) {
          await _sendPermissionDenied(channel, requestId, operation);
          return;
        }
        final Map<String, dynamic> params = Map<String, dynamic>.from(
          message['params'] as Map? ?? const {},
        )
          ..['_deviceId'] = deviceId
          ..['_sessionKey'] = channel.sessionKey
          ..['_requestId'] = requestId;
        if (binaryPayload != null && binaryPayload.isNotEmpty) {
          params['imageBytes'] = binaryPayload;
        }
        final String srCancelKey = '${channel.sessionKey}|$requestId';
        (_pendingRemoteSrKeysBySession[channel.sessionKey] ??= <String>{}).add(
          srCancelKey,
        );
        unawaited(
          _heavyRemoteTasks
              .run<void>(() async {
                _pendingRemoteSrKeysBySession[channel.sessionKey]
                    ?.remove(srCancelKey);
                if (_cancelledRemoteSrKeys.remove(srCancelKey)) {
                  log.debug('LAN remote SR skipped (cancelled in queue): $srCancelKey');
                  return;
                }
                final List<int>? imageBytes =
                    remoteSuperResolveHandler != null
                        ? await remoteSuperResolveHandler!(params)
                        : null;
                _cancelledRemoteSrKeys.remove(srCancelKey);
                final bool ok = imageBytes != null && imageBytes.isNotEmpty;
                if (ok &&
                    await _trySendTlsBlobResponse(
                      channel: channel,
                      requestId: requestId,
                      operation: operation,
                      deviceId: deviceId,
                      bytes: imageBytes,
                      contentType: 'image/webp',
                    )) {
                  return;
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
              })
              .catchError(_logV2HandlerFailure),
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

  /// Queues an image request, keeping the peer informed while it waits and is
  /// served (`requestProgressV1`).
  void _scheduleImageRequest(
    _LanV2SocketChannel channel,
    String requestId,
    String operation,
    Map<String, dynamic> message,
    Future<void> Function(_LanHostRequest job) serve,
    Map<String, dynamic> Function() failure,
  ) {
    final Object? rawPriority = (message['params'] as Map?)?['priority'];
    final _LanHostRequest job = _LanHostRequest(
      requestId,
      rawPriority is int
          ? rawPriority.clamp(0, LanImageRequestPriority.values.length - 1)
          : LanImageRequestPriority.normal.index,
    );
    channel.hostRequests[requestId] = job;
    if (channel.supportsProgress) {
      _sendProgress(channel, job, operation, 'accepted');
      final int maxTicks =
          transportOptions.requestOverallTimeout.inMicroseconds ~/
          transportOptions.progressInterval.inMicroseconds;
      int ticks = 0;
      void arm() {
        job.keepalive = _timerScheduler.schedule(
          transportOptions.progressInterval,
          () {
            if (job.cancelled || channel.isClosed || ++ticks > maxTicks) {
              return;
            }
            _sendProgress(
              channel,
              job,
              operation,
              job.processing ? 'processing' : 'queued',
            );
            arm();
          },
        );
      }

      arm();
    }
    unawaited(
      _imageTasks
          .run(() async {
            if (job.cancelled || channel.isClosed) {
              return;
            }
            job.processing = true;
            try {
              await serve(job);
            } on Object catch (error) {
              if (job.cancelled || channel.isClosed) {
                return;
              }
              _logV2HandlerFailure(error);
              await channel.send(failure());
            }
          }, priority: job.priority)
          .catchError(_logV2HandlerFailure)
          .whenComplete(() => channel.finishHostRequest(job)),
    );
  }

  void _sendProgress(
    _LanV2SocketChannel channel,
    _LanHostRequest job,
    String operation,
    String state,
  ) {
    unawaited(
      channel
          .send(<String, dynamic>{
            'type': 'progress',
            'id': job.id,
            'op': operation,
            'state': state,
          })
          .catchError((Object _) {}),
    );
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
    // Opaque to the peer and repeated on every page, so keep it short.
    final String revision =
        summaries.isEmpty
            ? ''
            : sha1
                .convert(
                  utf8.encode(
                    summaries
                        .map(
                          (LanSharedGallerySummary gallery) =>
                              '${gallery.gid}:${gallery.pageCount}',
                        )
                        .join('|'),
                  ),
                )
                .toString();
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

  Future<void> _handleV2ListCachedGalleries(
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
        'op': 'list_cached_galleries',
        'ok': true,
        'data': const <String, dynamic>{
          'revision': '',
          'nextCursor': null,
          'galleries': <dynamic>[],
        },
      });
      return;
    }

    final Map<int, Map<int, CachedGalleryPage>> byGid =
        await collectLocalCachedPagesByGid(
          manifest: _imagePageManifest,
          cacheDirectory:
              _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory,
          deviceId: trustService.localDeviceId,
          deviceName: trustService.localDisplayName,
        );
    final historyByGid = await loadGalleryHistoryMetadataByGid(gids: byGid.keys);
    final Set<int> downloadedGids =
        galleryDownloadService.galleryDownloadInfos.keys.toSet();
    final List<LanSharedGallerySummary> summaries = [];
    for (final MapEntry<int, Map<int, CachedGalleryPage>> entry
        in byGid.entries) {
      if (downloadedGids.contains(entry.key) || entry.value.isEmpty) {
        continue;
      }
      final history = historyByGid[entry.key];
      final CachedGalleryPage? first = entry.value[0];
      summaries.add(
        LanSharedGallerySummary(
          deviceId: trustService.localDeviceId,
          deviceName: trustService.localDisplayName,
          gid: entry.key,
          token: history?.galleryUrl.token ?? '',
          title: history?.title ?? 'Gallery #${entry.key}',
          galleryUrl: history?.galleryUrl.url ?? '',
          pageCount: history?.pageCount ?? 0,
          category: history?.category ?? '',
          publishTime: history?.publishTime ?? '',
          coverUrl: history?.coverUrl ?? first?.image.url,
          cachedCount: entry.value.length,
          isCachedOnly: true,
        ),
      );
    }
    summaries.sort((a, b) => b.gid.compareTo(a.gid));

    final String revision =
        summaries.isEmpty
            ? ''
            : sha1
                .convert(
                  utf8.encode(
                    summaries
                        .map((g) => '${g.gid}:${g.cachedCount}:${g.pageCount}')
                        .join('|'),
                  ),
                )
                .toString();
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final int cursor = max(0, (params['cursor'] as num?)?.toInt() ?? 0);
    final int limit = ((params['limit'] as num?)?.toInt() ?? 50).clamp(1, 100);
    if (cursor == 0 && params['knownRevision'] == revision) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'list_cached_galleries',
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
      'op': 'list_cached_galleries',
      'ok': true,
      'data': page.toJson(),
    });
  }

  Future<void> _handleV2CachedGalleryPages(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    final int? gid = ((request['params'] as Map?)?['gid'] as num?)?.toInt();
    if (device == null ||
        !device.permissions.contains(LanSharePermission.imageCache) ||
        gid == null ||
        gid <= 0) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'cached_gallery_pages',
        'ok': false,
      });
      return;
    }
    final Set<int> downloadedGids =
        galleryDownloadService.galleryDownloadInfos.keys.toSet();
    if (downloadedGids.contains(gid)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'cached_gallery_pages',
        'ok': true,
        'data': const <String, dynamic>{'pages': <dynamic>[]},
      });
      return;
    }
    final Map<int, Map<int, CachedGalleryPage>> byGid =
        await collectLocalCachedPagesByGid(
          manifest: _imagePageManifest,
          cacheDirectory:
              _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory,
          deviceId: trustService.localDeviceId,
          deviceName: trustService.localDisplayName,
        );
    final Map<int, CachedGalleryPage>? pages = byGid[gid];
    final List<Map<String, dynamic>> payload =
        pages == null
            ? const []
            : (pages.values.toList()
                  ..sort((a, b) => a.serialNo.compareTo(b.serialNo)))
                .map(
                  (p) => LanCachedGalleryPageInfo(
                    serialNo: p.serialNo,
                    href: p.href,
                    image: Map<String, dynamic>.from(p.image.toJson())
                      ..['path'] = null,
                  ).toJson(),
                )
                .toList();
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'cached_gallery_pages',
      'ok': true,
      'data': <String, dynamic>{'pages': payload},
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
  Future<int> uploadRecentLogsToHost({
    String? deviceId,
    int maxFiles = 10,
    int maxBytesPerFile = 256 * 1024,
  }) async {
    if (!_started || !trustService.isEnabled) {
      return 0;
    }
    final List<Map<String, String>> files = await log.collectRecentLogs(
      maxFiles: maxFiles,
      maxBytesPerFile: maxBytesPerFile,
    );
    return trustService.uploadLogsToPeer(deviceId: deviceId, files: files);
  }

  Future<void> _handleV2UploadLogs(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> message,
  ) async {
    if (trustService.deviceById(deviceId) == null) {
      await _sendPermissionDenied(channel, requestId, 'upload_logs');
      return;
    }
    const int maxUploadedFiles = 10;
    const int maxUploadedBytesPerFile = 256 * 1024;
    const int maxTotalFilesPerDevice = 20;
    const int maxTotalBytesPerDevice = 5 * 1024 * 1024;
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      message['params'] as Map? ?? const {},
    );
    final String rawDeviceName =
        (params['deviceName'] is String ? params['deviceName'] as String : '')
            .replaceAll(RegExp(r'[\r\n\x00-\x1F\x7F]'), ' ')
            .trim();
    final String deviceName =
        rawDeviceName.isEmpty ? deviceId : rawDeviceName;
    final List<dynamic> rawFiles = params['files'] as List? ?? const [];
    final String sanitizedDeviceId = deviceId.replaceAll(
      RegExp(r'[^A-Za-z0-9._-]'),
      '_',
    );
    final String safeDeviceId =
        sanitizedDeviceId.isEmpty ||
                sanitizedDeviceId == '.' ||
                sanitizedDeviceId == '..'
            ? 'unknown_device'
            : sanitizedDeviceId;
    int written = 0;
    try {
      final Directory remoteDir = Directory(
        path.join(pathService.tempDir.path, 'logs', 'remote', safeDeviceId),
      );
      await remoteDir.create(recursive: true);
      final DateTime cutoff = DateTime.now().subtract(
        LogService.maxLogRetention,
      );
      await for (final FileSystemEntity entity in remoteDir.list()) {
        if (entity is File) {
          try {
            if ((await entity.stat()).modified.isBefore(cutoff)) {
              await entity.delete();
            }
          } on Object {
            // Best-effort pruning.
          }
        }
      }
      for (final dynamic item in rawFiles.take(maxUploadedFiles)) {
        if (item is! Map) {
          continue;
        }
        final Object? rawNameObj = item['name'];
        final Object? rawContentObj = item['content'];
        if (rawNameObj is! String || rawContentObj is! String) {
          continue;
        }
        final String rawName = rawNameObj.trim();
        final String content = rawContentObj;
        if (rawName.isEmpty || content.isEmpty) {
          continue;
        }
        final List<int> contentBytes = utf8.encode(content);
        if (contentBytes.length > maxUploadedBytesPerFile) {
          continue;
        }
        final String safeName = path
            .basename(rawName)
            .replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
        if (safeName.isEmpty ||
            safeName == '.' ||
            safeName == '..' ||
            !safeName.endsWith('.log')) {
          continue;
        }
        final File target = File(path.join(remoteDir.path, safeName));
        await target.writeAsBytes(contentBytes, flush: true);
        written++;
      }
      // Enforce per-device total file count & byte quota.
      final List<({File file, DateTime modified, int size})> existingLogs =
          <({File file, DateTime modified, int size})>[];
      int totalBytes = 0;
      await for (final FileSystemEntity entity in remoteDir.list()) {
        if (entity is File && entity.path.endsWith('.log')) {
          try {
            final FileStat st = await entity.stat();
            existingLogs.add((
              file: entity,
              modified: st.modified,
              size: st.size,
            ));
            totalBytes += st.size;
          } on Object {
            // Skip unreadable entries.
          }
        }
      }
      existingLogs.sort((a, b) => a.modified.compareTo(b.modified));
      int remainingFiles = existingLogs.length;
      for (final entry in existingLogs) {
        if (remainingFiles <= maxTotalFilesPerDevice &&
            totalBytes <= maxTotalBytesPerDevice) {
          break;
        }
        try {
          await entry.file.delete();
          remainingFiles--;
          totalBytes -= entry.size;
        } on Object {
          // Best-effort pruning.
        }
      }
      log.info(
        'LAN received uploaded logs from $safeDeviceId ($deviceName): '
        '$written file(s)',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_logs',
        'ok': true,
        'data': <String, dynamic>{
          'count': written,
        },
      });
    } on Object catch (error, stackTrace) {
      log.error('LAN upload_logs failed from $safeDeviceId', error, stackTrace);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_logs',
        'ok': false,
        'error': 'upload_logs_failed',
      });
    }
  }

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

  Future<void> _handleV2AccountPool(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.syncAccountPool)) {
      log.warning(
        'LAN account_pool denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'account_pool',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    try {
      final List<Map<String, dynamic>> entries =
          await trustService.exportAccountPoolForLan();
      log.info(
        'LAN account_pool served to $deviceId: ${entries.length} accounts',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'account_pool',
        'ok': true,
        'data': <String, dynamic>{'entries': entries},
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'account_pool',
        'ok': false,
        'error': 'export_failed',
      });
    }
  }

  Future<void> _handleV2PushAccountPool(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null ||
        !device.permissions.contains(LanSharePermission.syncAccountPool)) {
      log.warning(
        'LAN push_account_pool denied for $deviceId '
        '(permission_denied, device=${device != null})',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_account_pool',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    try {
      final Map<String, dynamic> params = Map<String, dynamic>.from(
        request['params'] as Map? ?? const <String, dynamic>{},
      );
      final List<Map<String, dynamic>> entries =
          (params['entries'] as List? ?? const <dynamic>[])
              .whereType<Map>()
              .map((Map item) => Map<String, dynamic>.from(item))
              .toList(growable: false);
      final int imported = await trustService.importAccountPoolFromLan(entries);
      log.info(
        'LAN push_account_pool from $deviceId: imported $imported accounts',
      );
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_account_pool',
        'ok': true,
        'data': <String, dynamic>{'imported': imported},
      });
    } on Object catch (error) {
      _logV2HandlerFailure(error);
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'push_account_pool',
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
    Map<String, dynamic> request,
    _LanHostRequest job,
  ) async {
    final String requestId = job.id;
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
    final Uri? parsedUri = Uri.tryParse(effectiveUrl);
    if (parsedUri == null ||
        !await _isSafeRemoteImageUri(parsedUri, resolveDns: false)) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_url_image',
        'ok': false,
        'error': 'invalid_url',
      });
      return;
    }
    try {
      List<int>? bytes;
      if (!forceRefresh) {
        final File? existing = await findCompatibleImageCacheFile(
          directory: cacheDirectory,
          url: effectiveUrl,
        );
        if (existing != null && await existing.length() > 0) {
          bytes = await existing.readAsBytes();
          if (_imageCacheDirectoryOverride == null) {
            smartCacheService.recordImageAccess(path.basename(existing.path));
          }
        }
      }
      if (bytes == null || bytes.isEmpty) {
        if (!await _isSafeRemoteImageUri(parsedUri, resolveDns: true)) {
          await channel.send(<String, dynamic>{
            'type': 'response',
            'id': requestId,
            'op': 'fetch_url_image',
            'ok': false,
            'error': 'invalid_url',
          });
          return;
        }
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
      if (job.cancelled) {
        return;
      }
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
          priority: job.priority,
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
                .join(','),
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

  /// Tells a peer which galleries this device holds completely, so that it can
  /// free its own copies without losing anything.
  Future<void> _handleV2GalleryDownloadStatus(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    if (!_hasAnyPermission(deviceId, const {LanSharePermission.downloads})) {
      await _sendPermissionDenied(
        channel,
        requestId,
        'gallery_download_status',
      );
      return;
    }
    final Object? gid = (request['params'] as Map?)?['gid'];
    final int pages = gid is int ? await _verifiedPageCount(gid) : 0;
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gid];
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'gallery_download_status',
      'ok': true,
      'data': <String, dynamic>{
        'verifiedPages': pages,
        'original': info?.downloadOriginalImage ?? false,
      },
    });
  }

  /// Page count of a finished gallery whose files all exist, otherwise 0.
  Future<int> _verifiedPageCount(int gid) async {
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gid];
    if (info == null ||
        info.pageCount <= 0 ||
        info.downloadProgress.downloadStatus != DownloadStatus.downloaded) {
      return 0;
    }
    for (int index = 0; index < info.pageCount; index++) {
      final ({File file, Map<String, dynamic> image})? page =
          await _resolveLocalDownloadFile(info.galleryUrl, index);
      if (page == null || await page.file.length() == 0) {
        return 0;
      }
    }
    return info.pageCount;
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
    if (cacheDirectory == null || cacheDirectory.isEmpty) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': false,
        'error': 'invalid_cache',
      });
      return;
    }
    final String normalizedCache = path.normalize(cacheDirectory);
    final String safeKey = key.trim();
    if (!RegExp(r'^[A-Za-z0-9._-]{1,128}$').hasMatch(safeKey) ||
        safeKey == '.' ||
        safeKey == '..' ||
        bytes.isEmpty) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'upload_cache',
        'ok': false,
        'error': 'invalid_cache',
      });
      return;
    }
    final String targetPath = path.normalize(
      path.join(normalizedCache, safeKey),
    );
    if (!path.isWithin(normalizedCache, targetPath)) {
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
    final String targetFilePath = path.normalize(
      path.join(path.normalize(cacheDirectory), key.trim()),
    );
    try {
      final File target = File(targetFilePath);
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

  void _pruneStreamTokens() {
    final DateTime now = DateTime.now();
    _streamTokens.removeWhere((_, entry) => now.isAfter(entry.expiresAt));
    while (_streamTokens.length >= _maxStreamTokens) {
      _streamTokens.remove(_streamTokens.keys.first);
    }
  }

  static bool _isPrivateOrReservedAddress(InternetAddress addr) {
    if (addr.isLoopback || addr.isLinkLocal || addr.isMulticast) {
      return true;
    }
    final Uint8List raw = addr.rawAddress;
    if (raw.length == 4) {
      final int b0 = raw[0];
      final int b1 = raw[1];
      if (b0 == 0 || b0 == 10 || b0 == 127) {
        return true;
      }
      if (b0 == 169 && b1 == 254) {
        return true;
      }
      if (b0 == 172 && b1 >= 16 && b1 <= 31) {
        return true;
      }
      if (b0 == 192 && b1 == 168) {
        return true;
      }
      if (b0 == 100 && b1 >= 64 && b1 <= 127) {
        return true;
      }
    } else if (raw.length == 16) {
      final bool isUnspecified = raw.every((int b) => b == 0);
      if (isUnspecified) {
        return true;
      }
      // IPv4-mapped IPv6 (::ffff:a.b.c.d)
      final bool isV4Mapped =
          raw.sublist(0, 10).every((int b) => b == 0) &&
          raw[10] == 0xff &&
          raw[11] == 0xff;
      if (isV4Mapped) {
        return _isPrivateOrReservedAddress(
          InternetAddress.fromRawAddress(Uint8List.sublistView(raw, 12, 16)),
        );
      }
      // Unique local (fc00::/7)
      if ((raw[0] & 0xfe) == 0xfc) {
        return true;
      }
    }
    return false;
  }

  Future<bool> _isSafeRemoteImageUri(Uri uri, {bool resolveDns = true}) async {
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      return false;
    }
    final String host = uri.host.toLowerCase();
    if (host.isEmpty || host == 'localhost' || host.endsWith('.local')) {
      return false;
    }
    final InternetAddress? literal = InternetAddress.tryParse(host);
    if (literal != null) {
      return !_isPrivateOrReservedAddress(literal);
    }
    final bool isAllowedDomain =
        host == 'e-hentai.org' ||
        host.endsWith('.e-hentai.org') ||
        host == 'exhentai.org' ||
        host.endsWith('.exhentai.org') ||
        host == 'ehgt.org' ||
        host.endsWith('.ehgt.org') ||
        host == 'hath.network' ||
        host.endsWith('.hath.network');
    if (!isAllowedDomain) {
      return false;
    }
    if (!resolveDns) {
      return true;
    }
    if (networkSetting.proxyType.value != JProxyType.direct) {
      return true;
    }
    try {
      final List<InternetAddress> resolved = await InternetAddress.lookup(
        host,
      ).timeout(const Duration(seconds: 3));
      if (resolved.isEmpty) {
        return false;
      }
      return resolved.every(
        (InternetAddress addr) => !_isPrivateOrReservedAddress(addr),
      );
    } on Object {
      return false;
    }
  }

  void _pruneTlsBlobs({int incomingBytes = 0}) {
    final DateTime now = DateTime.now();
    _tlsBlobs.removeWhere((_, entry) => now.isAfter(entry.expiresAt));
    int held = _tlsBlobs.values.fold<int>(
      0,
      (int total, entry) => total + entry.bytes.length,
    );
    while (_tlsBlobs.length >= _maxTlsBlobs ||
        (_tlsBlobs.isNotEmpty && held + incomingBytes > _maxTlsBlobBytes)) {
      held -= _tlsBlobs.remove(_tlsBlobs.keys.first)!.bytes.length;
    }
  }

  /// Sends a parked result over the socket, for a peer that could not reach
  /// the TLS port (firewall, guest Wi-Fi).
  Future<void> _handleV2FetchBlob(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    _pruneTlsBlobs();
    final Object? token = (request['params'] as Map?)?['blobToken'];
    final entry = token is String ? _tlsBlobs[token] : null;
    if (entry == null ||
        entry.deviceId != deviceId ||
        !channel.supportsBinaryFrames) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_blob',
        'ok': false,
        'error': 'not_found',
      });
      return;
    }
    _tlsBlobs.remove(token);
    await channel.sendBinary(
      <String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'fetch_blob',
        'ok': true,
        'data': <String, dynamic>{},
      },
      entry.bytes,
    );
  }

  Future<bool> _trySendTlsBlobResponse({
    required _LanV2SocketChannel channel,
    required String requestId,
    required String operation,
    required String deviceId,
    required List<int> bytes,
    required String contentType,
  }) async {
    final HttpServer? tlsServer = _tlsStreamServer;
    final LanEphemeralTlsIdentity? tlsIdentity = _tlsIdentity;
    if (tlsServer == null ||
        tlsIdentity == null ||
        bytes.length < _tlsBlobThresholdBytes) {
      return false;
    }
    _pruneTlsBlobs(incomingBytes: bytes.length);
    final Uint8List raw = Uint8List(24);
    for (int i = 0; i < raw.length; i++) {
      raw[i] = _secureRandom.nextInt(256);
    }
    final String token = base64Url.encode(raw).replaceAll('=', '');
    final Uint8List payload =
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    _tlsBlobs[token] = (
      bytes: payload,
      deviceId: deviceId,
      peerIp: _normalizeIp(channel.remoteHost),
      contentType: contentType,
      expiresAt: DateTime.now().add(_tlsBlobTtl),
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': operation,
      'ok': true,
      'data': <String, dynamic>{
        'blobToken': token,
        'blobPort': tlsServer.port,
        'blobPath': '/v2/blob',
        'blobSize': payload.length,
        'certSha256': tlsIdentity.certSha256,
      },
    });
    return true;
  }

  Future<void> _handleV2TlsBlobRequest(HttpRequest request) async {
    if (!trustService.isEnabled) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    _pruneTlsBlobs();
    final String? authHeader = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final String token =
        (authHeader != null && authHeader.startsWith('Bearer '))
            ? authHeader.substring(7).trim()
            : '';
    if (token.isEmpty) {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
      return;
    }
    // Removed once delivered, so a broken transfer can fall back to the socket.
    final entry = _tlsBlobs[token];
    if (entry == null) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    if (trustService.deviceById(entry.deviceId) == null) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    final String? remoteIp = _normalizeIp(
      request.connectionInfo?.remoteAddress.address,
    );
    if (entry.peerIp != null && remoteIp != null && entry.peerIp != remoteIp) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    final HttpResponse response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, entry.contentType);
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.contentLength = entry.bytes.length;
    try {
      response.add(entry.bytes);
      await response.close();
      _tlsBlobs.remove(token);
      trustService.recordTrafficSent(
        entry.bytes.length,
        deviceId: entry.deviceId,
      );
      log.debug(
        'LAN TLS 1.3 blob served to ${entry.deviceId}: ${entry.bytes.length} bytes',
      );
    } on SocketException {
      // Client aborted/disconnected mid-transfer.
    } on HttpException {
      // Client aborted/disconnected mid-transfer.
    }
  }

  String _issueStreamToken({
    required String filePath,
    required String deviceId,
    required LanSharePermission requiredPermission,
    required String? peerIp,
    required int size,
    required String contentType,
  }) {
    _pruneStreamTokens();
    final Uint8List raw = Uint8List(24);
    for (int i = 0; i < raw.length; i++) {
      raw[i] = _secureRandom.nextInt(256);
    }
    final String token = base64Url.encode(raw).replaceAll('=', '');
    _streamTokens[token] = (
      filePath: filePath,
      deviceId: deviceId,
      requiredPermission: requiredPermission,
      peerIp: _normalizeIp(peerIp),
      size: size,
      contentType: contentType,
      expiresAt: DateTime.now().add(_streamTokenTtl),
    );
    return token;
  }

  static String _guessImageContentType(String filePath) {
    final String ext = path.extension(filePath).toLowerCase();
    return switch (ext) {
      '.jpg' || '.jpeg' => 'image/jpeg',
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.avif' => 'image/avif',
      _ => 'application/octet-stream',
    };
  }

  Future<void> _handleV2ImageStreamRequest(HttpRequest request) async {
    if (!trustService.isEnabled) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    _pruneStreamTokens();
    final String? authHeader = request.headers.value(
      HttpHeaders.authorizationHeader,
    );
    final String token =
        (authHeader != null && authHeader.startsWith('Bearer '))
            ? authHeader.substring(7).trim()
            : '';
    if (token.isEmpty) {
      request.response.statusCode = HttpStatus.unauthorized;
      await request.response.close();
      return;
    }
    final entry = _streamTokens[token];
    if (entry == null) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    final TrustedLanDevice? device = trustService.deviceById(entry.deviceId);
    if (device == null ||
        !device.permissions.contains(entry.requiredPermission)) {
      _streamTokens.remove(token);
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    final String? remoteIp = _normalizeIp(
      request.connectionInfo?.remoteAddress.address,
    );
    if (entry.peerIp != null && remoteIp != null && entry.peerIp != remoteIp) {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
      return;
    }
    final File file = File(entry.filePath);
    if (!await file.exists()) {
      _streamTokens.remove(token);
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final int total = await file.length();
    final HttpResponse response = request.response;
    response.statusCode = HttpStatus.ok;
    response.headers.set(HttpHeaders.contentTypeHeader, entry.contentType);
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    response.contentLength = total;
    if (request.method == 'HEAD') {
      await response.close();
      return;
    }
    _streamTokens.remove(token);
    try {
      await file
          .openRead()
          .map((List<int> chunk) {
            trustService.recordTrafficSent(
              chunk.length,
              deviceId: entry.deviceId,
            );
            return chunk;
          })
          .pipe(response);
      log.debug(
        'LAN HTTPS stream served (TLS 1.3) to ${entry.deviceId}: $total bytes',
      );
    } on FileSystemException catch (error) {
      // Deleted or unreadable while streaming; the peer sees a short body.
      _logV2HandlerFailure(error);
    } on SocketException {
      // Client aborted/disconnected mid-stream.
    } on HttpException {
      // Client aborted/disconnected mid-stream.
    }
  }

  Future<({File file, Map<String, dynamic> image})?> _resolveLocalDownloadFile(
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
    log.debug('LAN download hit (stream): $galleryUrl #$pageIndex');
    return (
      file: file,
      image:
          image.copyWith(downloadStatus: DownloadStatus.none).toJson()
            ..['path'] = null,
    );
  }

  Future<({File file, Map<String, dynamic> image})?>
  _resolveLocalImageCacheFile(String href) async {
    GalleryImage? image = _imagePageManifest[_canonicalImagePageKey(href)];
    if (image == null) {
      return null;
    }
    final String? cacheDirectory =
        _imageCacheDirectoryOverride ?? extendedImageDiskCacheDirectory;
    if (cacheDirectory == null) {
      return null;
    }
    final File? file = await findCompatibleImageCacheFile(
      directory: cacheDirectory,
      url: effectiveEHImageUrl(image.url),
    );
    if (file == null) {
      return null;
    }
    if (_imageCacheDirectoryOverride == null) {
      smartCacheService.recordImageAccess(path.basename(file.path));
    }
    return (file: file, image: image.toJson()..['path'] = null);
  }

  Future<void> _handleV2PageThumbnail(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    if (channel.isClosed) {
      return;
    }
    if (!_hasAnyPermission(deviceId, const {LanSharePermission.downloads})) {
      await _sendPermissionDenied(channel, requestId, 'page_thumbnail');
      return;
    }
    final Object? params = request['params'];
    final Object? galleryUrl = params is Map ? params['galleryUrl'] : null;
    final Object? pageIndex = params is Map ? params['pageIndex'] : null;
    Uint8List? bytes;
    if (galleryUrl is String && galleryUrl.isNotEmpty && pageIndex is int) {
      try {
        bytes = await _pageThumbnail(galleryUrl, pageIndex);
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    final Map<String, dynamic> response = <String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'page_thumbnail',
      'ok': bytes != null,
      if (bytes == null) 'error': 'not_found',
    };
    if (bytes != null && channel.supportsBinaryFrames) {
      await channel.sendBinary(response, bytes);
      return;
    }
    await channel.send(<String, dynamic>{
      ...response,
      if (bytes != null)
        'data': <String, dynamic>{'imageData': _encodeBytes(bytes)},
    });
  }

  Future<Uint8List?> _pageThumbnail(String galleryUrl, int pageIndex) async {
    final String key;
    final Future<List<int>> Function() read;
    final Future<LanSharedImage?> Function(String, int)? override =
        _downloadResolverOverride;
    if (override != null) {
      key = '$galleryUrl#$pageIndex';
      read = () async =>
          (await override(galleryUrl, pageIndex))?.bytes ?? const <int>[];
    } else {
      final File? file = (await _resolveLocalDownloadFile(
        galleryUrl,
        pageIndex,
      ))?.file;
      if (file == null) {
        return null;
      }
      final FileStat stat = await file.stat();
      if (stat.size <= 0 || stat.size > LanProtocolV2.maxImageBytes) {
        return null;
      }
      key =
          '${file.path}|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
      read = file.readAsBytes;
    }
    final Uint8List? cached = _pageThumbnails[key];
    if (cached != null) {
      return cached;
    }
    final Stopwatch watch = Stopwatch()..start();
    final List<int> page = await read();
    if (page.isEmpty) {
      return null;
    }
    final Uint8List? made = await encodeLanPageThumbnail(
      page is Uint8List ? page : Uint8List.fromList(page),
    );
    if (made != null) {
      _pageThumbnails[key] = made;
      log.debug(
        'LAN page thumbnail #$pageIndex: ${page.length} -> ${made.length} '
        'bytes in ${watch.elapsedMilliseconds}ms',
      );
    }
    return made;
  }

  Future<void> _handleV2ImageStreamUrl(
    _LanV2SocketChannel channel,
    String deviceId,
    String requestId,
    Map<String, dynamic> request,
  ) async {
    final TrustedLanDevice? device = trustService.deviceById(deviceId);
    if (device == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'image_stream_url',
        'ok': false,
        'error': 'unauthorized',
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
        'type': 'response',
        'id': requestId,
        'op': 'image_stream_url',
        'ok': false,
        'error': 'permission_denied',
      });
      return;
    }
    final Map<String, dynamic> params = Map<String, dynamic>.from(
      request['params'] as Map? ?? const <String, dynamic>{},
    );
    final String href = params['href'] as String? ?? '';
    final String galleryUrl = params['galleryUrl'] as String? ?? '';
    final int? pageIndex = (params['pageIndex'] as num?)?.toInt();

    ({File file, Map<String, dynamic> image})? resolved;
    LanSharePermission requiredPermission = LanSharePermission.downloads;
    if (allowDownloads && galleryUrl.isNotEmpty && pageIndex != null) {
      try {
        resolved = await _resolveLocalDownloadFile(galleryUrl, pageIndex);
        if (resolved != null) {
          requiredPermission = LanSharePermission.downloads;
        }
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    if (resolved == null && allowCache && href.isNotEmpty) {
      try {
        resolved = await _resolveLocalImageCacheFile(href);
        if (resolved != null) {
          requiredPermission = LanSharePermission.imageCache;
        }
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    if (resolved == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'image_stream_url',
        'ok': false,
        'error': 'not_found',
      });
      return;
    }
    final int size = await resolved.file.length();
    if (size <= 0 || size > LanProtocolV2.maxImageBytes) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'image_stream_url',
        'ok': false,
        'error': 'invalid_size',
      });
      return;
    }
    final HttpServer? tlsServer = _tlsStreamServer;
    final LanEphemeralTlsIdentity? tlsIdentity = _tlsIdentity;
    if (tlsServer == null || tlsIdentity == null) {
      await channel.send(<String, dynamic>{
        'type': 'response',
        'id': requestId,
        'op': 'image_stream_url',
        'ok': false,
        'error': 'tls_unavailable',
      });
      return;
    }
    final String contentType = _guessImageContentType(resolved.file.path);
    final String token = _issueStreamToken(
      filePath: resolved.file.path,
      deviceId: deviceId,
      requiredPermission: requiredPermission,
      peerIp: channel.remoteHost,
      size: size,
      contentType: contentType,
    );
    await channel.send(<String, dynamic>{
      'type': 'response',
      'id': requestId,
      'op': 'image_stream_url',
      'ok': true,
      'data': <String, dynamic>{
        'token': token,
        'port': tlsServer.port,
        'path': '/v2/image',
        'size': size,
        'contentType': contentType,
        'certSha256': tlsIdentity.certSha256,
        'image': resolved.image,
      },
    });
  }

  Future<void> _handleV2Image(
    _LanV2SocketChannel channel,
    String deviceId,
    Map<String, dynamic> request,
    _LanHostRequest job,
  ) async {
    final String requestId = job.id;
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
    // Check downloaded galleries before online image cache so a host in
    // server mode never tries to fetch a page over the network when it is
    // already stored locally on disk.
    if (allowDownloads && galleryUrl.isNotEmpty && pageIndex != null) {
      try {
        shared =
            await (_downloadResolverOverride?.call(galleryUrl, pageIndex) ??
                _resolveLocalDownload(galleryUrl, pageIndex));
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    if ((shared == null || shared.bytes.isEmpty) && allowCache) {
      try {
        shared =
            await (_imageCacheResolverOverride?.call(href) ??
                _resolveLocalImageCache(href));
      } on Object catch (error) {
        _logV2HandlerFailure(error);
      }
    }
    if (job.cancelled) {
      return;
    }
    if (shared == null ||
        shared.bytes.isEmpty ||
        shared.bytes.length > LanProtocolV2.maxImageBytes) {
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
    final bool binary = channel.supportsBinaryImages;
    final Uint8List bytes =
        shared.bytes is Uint8List
            ? shared.bytes as Uint8List
            : Uint8List.fromList(shared.bytes);
    // Without binaryImageV1 the begin record shares the chunks' lane so it
    // cannot be overtaken by them.
    await channel.send(<String, dynamic>{
      'type': 'image_begin',
      'id': requestId,
      'image': shared.image,
      'byteLength': bytes.length,
      if (binary) 'binary': true,
    }, bulk: !binary, priority: job.priority);
    final int chunkBytes =
        binary
            ? LanProtocolV2.binaryImageChunkBytes
            : LanProtocolV2.maxImageChunkBytes;
    for (
      int offset = 0, chunkIndex = 0;
      offset < bytes.length;
      offset += chunkBytes, chunkIndex++
    ) {
      if (job.cancelled) {
        return;
      }
      final int end = min(offset + chunkBytes, bytes.length);
      final Uint8List chunk = Uint8List.sublistView(bytes, offset, end);
      if (binary) {
        final Map<String, dynamic> meta = <String, dynamic>{
          'type': 'image_chunk',
          'id': requestId,
          'index': chunkIndex,
          'offset': offset,
          'final': end == bytes.length,
        };
        transportOptions.tamperImageChunk?.call(meta);
        await channel.sendBinary(
          meta,
          chunk,
          bulk: true,
          priority: job.priority,
          // Room for the metadata so a full chunk stays one frame.
          maxFramePlaintextBytes: LanProtocolV2.binaryImageChunkBytes + 4096,
        );
      } else {
        await channel.send(<String, dynamic>{
          'type': 'image_chunk',
          'id': requestId,
          'index': chunkIndex,
          'final': end == bytes.length,
          'data': _encodeBytes(chunk),
        }, bulk: true, priority: job.priority);
      }
    }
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
      if (_imageCacheDirectoryOverride == null) {
        smartCacheService.recordImageAccess(path.basename(file.path));
      }
      unawaited(_scheduleHostNextPagesPrefetch(href));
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
          unawaited(_scheduleHostNextPagesPrefetch(href));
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

  final Set<String> _hostPrefetchInFlight = <String>{};

  /// When acting as a LAN host, proactively fetch and cache the next 2 pages
  /// of the gallery in the background so peer page turns hit disk immediately.
  Future<void> _scheduleHostNextPagesPrefetch(String servedHref) async {
    if (_imageCacheDirectoryOverride != null ||
        (!advancedSetting.lanServerMode.value &&
            !advancedSetting.lanActAsServer.value)) {
      return;
    }
    final String? cacheDirectory = extendedImageDiskCacheDirectory;
    if (cacheDirectory == null) {
      return;
    }
    final GalleryImagePageUrl? parsed = GalleryImagePageUrl.tryParse(servedHref);
    if (parsed == null) {
      return;
    }
    final List<String> nextHrefs = <String>[];
    for (final int offset in const <int>[1, 2]) {
      final int targetPageNo = parsed.pageNo + offset;
      for (final String key in _imagePageManifest.keys) {
        final GalleryImagePageUrl? candidate = GalleryImagePageUrl.tryParse(key);
        if (candidate != null &&
            candidate.gid == parsed.gid &&
            candidate.pageNo == targetPageNo) {
          nextHrefs.add(key);
          break;
        }
      }
    }
    for (final String nextHref in nextHrefs) {
      if (!_hostPrefetchInFlight.add(nextHref)) {
        continue;
      }
      unawaited(
        _prefetchSingleHostImage(nextHref, cacheDirectory).whenComplete(
          () => _hostPrefetchInFlight.remove(nextHref),
        ),
      );
    }
  }

  Future<void> _prefetchSingleHostImage(
    String href,
    String cacheDirectory,
  ) async {
    try {
      final GalleryImage? image = _imagePageManifest[href];
      if (image == null) {
        return;
      }
      final String effectiveUrl = effectiveEHImageUrl(image.url);
      final File? existing = await findCompatibleImageCacheFile(
        directory: cacheDirectory,
        url: effectiveUrl,
      );
      if (existing != null) {
        return;
      }
      final List<int>? bytes = await _downloadImageBytes(effectiveUrl);
      if (bytes == null || bytes.isEmpty) {
        return;
      }
      final String cacheKey = normalizedImageCacheKey(effectiveUrl);
      final File target = File(path.join(cacheDirectory, cacheKey));
      await target.parent.create(recursive: true);
      final File temporary = File(
        '${target.path}.lan-pre-${DateTime.now().microsecondsSinceEpoch}',
      );
      try {
        await temporary.writeAsBytes(bytes, flush: true);
        await temporary.rename(target.path);
      } finally {
        if (await temporary.exists()) {
          await temporary.delete();
        }
      }
      log.debug('LAN host prefetched: $href');
    } on Object {
      // Best-effort background prefetch.
    }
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
    final File temp = File(
      '${file.path}.tmp-${DateTime.now().microsecondsSinceEpoch}-${++_tempFileSeq}',
    );
    try {
      await temp.writeAsString(
        jsonEncode(
          _imagePageManifest.map((key, value) => MapEntry(key, value.toJson())),
        ),
        flush: true,
      );
      await temp.rename(file.path);
    } finally {
      if (await temp.exists()) {
        await temp.delete();
      }
    }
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
      final HttpClient client = createLanHttpClient();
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
        if (response.statusCode != HttpStatus.ok) {
          throw _LanHttpStatusException(response.statusCode, uri);
        }
        final dynamic decoded = await _readClientJson(response);
        if (decoded is! Map) {
          throw _LanHttpStatusException(response.statusCode, uri);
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

/// One `cache_image` / `fetch_url_image` request being served.
class _LanHostRequest {
  final String id;
  final int priority;
  bool cancelled = false;
  bool processing = false;
  LanScheduledTask? keepalive;

  _LanHostRequest(this.id, this.priority);
}

/// Coordinates the racing connection attempts of one `connect` call.
class _LanConnectRace {
  final Map<int, List<void Function()>> _aborts = {};
  final Set<int> _aborted = <int>{};
  Completer<void>? _claim;
  bool _won = false;

  bool isAborted(int attempt) => _aborted.contains(attempt);

  void onAbort(int attempt, void Function() abort) {
    if (_aborted.contains(attempt)) {
      abort();
    } else {
      (_aborts[attempt] ??= <void Function()>[]).add(abort);
    }
  }

  /// Waits for the right to authenticate; false once another attempt won.
  Future<bool> claim() async {
    while (_claim != null) {
      await _claim!.future;
    }
    if (_won) {
      return false;
    }
    _claim = Completer<void>();
    return true;
  }

  void settle({required bool success}) {
    _won = _won || success;
    final Completer<void>? claim = _claim;
    _claim = null;
    claim?.complete();
  }

  void abortAllExcept(int winner) {
    for (final int attempt in _aborts.keys.toList()) {
      if (attempt == winner) {
        continue;
      }
      _aborted.add(attempt);
      for (final void Function() abort in _aborts.remove(attempt)!) {
        abort();
      }
    }
    _aborts.clear();
  }
}

class _LanV2SocketChannel {
  static int _lastSessionKey = 0;

  /// Tells apart several sessions of one device.
  final String sessionKey = 'lan-session-${++_lastSessionKey}';
  final WebSocket socket;
  final StreamIterator<dynamic> iterator;
  final LanSecureSession secureSession;
  final Set<String> capabilities;
  final String? remoteHost;
  final Map<String, _LanHostRequest> hostRequests = {};
  late final LanSendScheduler scheduler;
  int _unacknowledgedBytes = 0;

  /// Traffic is counted here, per wire frame, so that every operation is
  /// covered in both directions and rates follow the real transfer.
  final void Function(int bytes) onReceived;

  _LanV2SocketChannel({
    required this.socket,
    required this.iterator,
    required this.secureSession,
    required this.capabilities,
    required LanTimerScheduler timerScheduler,
    required void Function(int bytes) onSent,
    required this.onReceived,
    this.remoteHost,
  }) {
    scheduler = LanSendScheduler(
      session: secureSession,
      write: (Object frame) {
        socket.add(frame);
        onSent(frame is List<int> ? frame.length : (frame as String).length);
      },
      onFatal: (Object error) => unawaited(socket.close()),
      timerScheduler: timerScheduler,
      flowControl: _flowControl,
    );
  }

  bool get supportsBinaryFrames =>
      capabilities.contains(LanProtocolV2.binaryFramesCapability);

  bool get supportsBinaryImages =>
      supportsBinaryFrames &&
      capabilities.contains(LanProtocolV2.binaryImageCapability);

  bool get supportsProgress =>
      capabilities.contains(LanProtocolV2.requestProgressCapability);

  bool get _flowControl =>
      capabilities.contains(LanProtocolV2.flowAckCapability) &&
      capabilities.contains(LanProtocolV2.bidirectionalCapability);

  bool get isClosed => scheduler.isClosed;

  static String? _tagOf(Map<String, dynamic> message) {
    final Object? id = message['id'];
    return id == null
        ? null
        : '${message['type'] == 'request' ? 'req' : 'res'}:$id';
  }

  Future<void> send(
    Map<String, dynamic> payload, {
    bool bulk = false,
    int priority = 1,
    String? tag,
  }) => Future<void>.sync(() {
    final List<LanPendingRecord> records = secureSession.prepareRecords(
      payload,
    );
    return scheduler.enqueue(
      records,
      bulk: bulk || records.length > 1,
      priority: priority,
      tag: tag ?? _tagOf(payload),
    );
  });

  Future<void> sendBinary(
    Map<String, dynamic> meta,
    List<int> payload, {
    bool bulk = false,
    int priority = 1,
    int maxFramePlaintextBytes = LanProtocolV2.maxBinaryChunkBytes,
  }) => Future<void>.sync(() {
    final List<LanPendingRecord> records = secureSession.prepareBinaryRecords(
      meta,
      payload,
      maxFramePlaintextBytes: maxFramePlaintextBytes,
    );
    return scheduler.enqueue(
      records,
      bulk:
          bulk ||
          records.length > 1 ||
          payload.length > LanProtocolV2.maxRecordPlaintextBytes,
      priority: priority,
      tag: _tagOf(meta),
    );
  });

  /// Call after decrypting a wire frame of [wireBytes].
  void noteReceived(int wireBytes) {
    onReceived(wireBytes);
    if (!_flowControl) {
      return;
    }
    _unacknowledgedBytes += wireBytes;
    if (_unacknowledgedBytes < LanProtocolV2.flowAckEveryBytes) {
      return;
    }
    _unacknowledgedBytes = 0;
    unawaited(
      send(<String, dynamic>{
        'type': 'flow_ack',
        'seq': secureSession.nextReceiveSequence - 1,
      }).catchError((Object _) {}),
    );
  }

  bool handleFlowAck(Map<String, dynamic> message) {
    if (message['type'] != 'flow_ack') {
      return false;
    }
    final Object? sequence = message['seq'];
    if (sequence is int) {
      scheduler.acknowledge(sequence);
    }
    return true;
  }

  void cancelHostRequest(String id) {
    final _LanHostRequest? job = hostRequests[id];
    if (job == null) {
      return;
    }
    job.cancelled = true;
    job.keepalive?.cancel();
    scheduler.removeUnstarted('res:$id');
  }

  void finishHostRequest(_LanHostRequest job) {
    job.keepalive?.cancel();
    if (identical(hostRequests[job.id], job)) {
      hostRequests.remove(job.id);
    }
  }

  void close() {
    for (final _LanHostRequest job in hostRequests.values) {
      job.cancelled = true;
      job.keepalive?.cancel();
    }
    hostRequests.clear();
    scheduler.close();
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
        noteReceived(current.length);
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
      noteReceived(current.length);
      if (payload != null && !handleFlowAck(payload)) {
        return (meta: payload, payload: null);
      }
    }
  }
}

class _WebSocketLanPeerSession
    implements
        LanPeerSession,
        LanGalleryManifestSession,
        LanPageThumbnailSession,
        LanGalleryStatusSession,
        LanIndexedCacheSession,
        LanUnifiedStateSession,
        LanApplicationSettingsSession,
        LanAccountPoolSession,
        LanTranslationResultsSession,
        LanComputeArtifactSession,
        LanComputeSession,
        LanModelManagementSession,
        LanPermissionSyncSession,
        LanEndpointSession,
        LanProbeableSession,
        LanTokenRotationSession {
  @override
  final LanEndpoint? remoteEndpoint;
  final LanTimerScheduler _timerScheduler;
  final Duration _requestOverallTimeout;

  /// Requests that `progress` messages may still keep alive.
  final Map<String, LanScheduledTask> _progressLimits = {};
  Future<void> _dispatchTail = Future<void>.value();
  int _receivedFrames = 0;
  final WebSocket _socket;
  final StreamIterator<dynamic> _iterator;
  final bool _supportsImageCache;
  final Set<String> _capabilities;
  final void Function(int bytes) _onBytesReceived;
  final Completer<void> _closed = Completer<void>();
  final LanPendingRequestRegistry<LanSharedImage?> _pending;
  final LanPendingRequestRegistry<Map<String, dynamic>?> _pendingStreamUrls;
  final LanPendingRequestRegistry<List<LanSharedGallerySummary>>
  _pendingListGalleries;
  final LanPendingRequestRegistry<LanSharedGalleryPage> _pendingGalleryPages;
  final LanPendingRequestRegistry<LanSharedGalleryPage>
      _pendingCachedGalleryPages;
  final LanPendingRequestRegistry<List<LanCachedGalleryPageInfo>>
      _pendingCachedPages;
  final LanPendingRequestRegistry<LanGalleryManifest?> _pendingManifests;
  final LanPendingRequestRegistry<LanUnifiedStatePayload?> _pendingUnifiedState;
  final LanPendingRequestRegistry<LanApplicationSettingsPayload?>
      _pendingApplicationSettings;
  final LanPendingRequestRegistry<List<Map<String, dynamic>>?>
      _pendingAccountPools;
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
  late final LanPendingRequestRegistry<Map<String, dynamic>?>
  _pendingRotations = LanPendingRequestRegistry<Map<String, dynamic>?>(
    timerScheduler: _timerScheduler,
    timeout: LanSharingRuntime.uploadRequestTimeout,
  );
  late final LanPendingRequestRegistry<Map<String, dynamic>?>
  _pendingGalleryStatus = LanPendingRequestRegistry<Map<String, dynamic>?>(
    timerScheduler: _timerScheduler,
    timeout: LanSharingRuntime.uploadRequestTimeout,
  );
  late final LanPendingRequestRegistry<List<int>?> _pendingPageThumbnails =
      LanPendingRequestRegistry<List<int>?>(
        timerScheduler: _timerScheduler,
        timeout: LanDeviceTrustService.metadataRequestTimeout,
      );
  late final LanPendingRequestRegistry<List<int>?> _pendingBlobs =
      LanPendingRequestRegistry<List<int>?>(
        timerScheduler: _timerScheduler,
        timeout: LanSharingRuntime.uploadRequestTimeout,
      );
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

  _WebSocketLanPeerSession(
    this._socket,
    this._iterator, {
    required void Function(int bytes) onBytesReceived,
    required bool supportsImageCache,
    required Set<String> capabilities,
    required LanTimerScheduler timerScheduler,
    LanSecureSession? secureSession,
    _LanV2SocketChannel? secureChannel,
    Duration requestOverallTimeout = const Duration(seconds: 120),
    this.remoteEndpoint,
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
  }) : _timerScheduler = timerScheduler,
       _requestOverallTimeout = requestOverallTimeout,
       _supportsImageCache = supportsImageCache,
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
             timeout: LanDeviceTrustService.metadataRequestTimeout,
           ),
       _pendingGalleryPages = LanPendingRequestRegistry<LanSharedGalleryPage>(
         timerScheduler: timerScheduler,
         timeout: LanDeviceTrustService.metadataRequestTimeout,
       ),
       _pendingCachedGalleryPages =
           LanPendingRequestRegistry<LanSharedGalleryPage>(
             timerScheduler: timerScheduler,
             timeout: LanDeviceTrustService.metadataRequestTimeout,
           ),
       _pendingCachedPages =
           LanPendingRequestRegistry<List<LanCachedGalleryPageInfo>>(
             timerScheduler: timerScheduler,
             timeout: LanDeviceTrustService.metadataRequestTimeout,
           ),
       _pendingManifests = LanPendingRequestRegistry<LanGalleryManifest?>(
         timerScheduler: timerScheduler,
         timeout: LanDeviceTrustService.metadataRequestTimeout,
       ),
       _pendingStreamUrls = LanPendingRequestRegistry<Map<String, dynamic>?>(
         timerScheduler: timerScheduler,
         timeout: const Duration(seconds: 6),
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
       _pendingAccountPools =
           LanPendingRequestRegistry<List<Map<String, dynamic>>?>(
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
        _receivedFrames++;
        if (_secureSession != null) {
          if (message is List<int>) {
            final LanBinaryEnvelope? env = await _secureSession
                .decryptBinaryFrame(
                  message is Uint8List ? message : Uint8List.fromList(message),
                );
            _secureChannel?.noteReceived(message.length);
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
          _secureChannel?.noteReceived(message.length);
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
      // Complete `closed` before the pending requests below answer null: the
      // trust service retires the session on `closed` and a request that was
      // cut off half way must then see the session vanish instead of a quiet
      // null that reads as "the peer has no such image".
      if (!_closed.isCompleted) {
        _closed.complete();
      }
      _secureChannel?.close();
      await _iterator.cancel();
      for (final LanScheduledTask timer in _progressLimits.values) {
        timer.cancel();
      }
      _progressLimits.clear();
      _pendingSecureImages.clear();
      _pending.completeAll(null);
      _pendingListGalleries.completeAll(const <LanSharedGallerySummary>[]);
      _pendingGalleryPages.completeAll(
        const LanSharedGalleryPage(
          revision: '',
          nextCursor: null,
          galleries: <LanSharedGallerySummary>[],
        ),
      );
      _pendingCachedGalleryPages.completeAll(
        const LanSharedGalleryPage(
          revision: '',
          nextCursor: null,
          galleries: <LanSharedGallerySummary>[],
        ),
      );
      _pendingCachedPages.completeAll(const <LanCachedGalleryPageInfo>[]);
      _pendingManifests.completeAll(null);
      _pendingStreamUrls.completeAll(null);
      _pendingUnifiedState.completeAll(null);
      _pendingApplicationSettings.completeAll(null);
      _pendingAccountPools.completeAll(null);
      _pendingTranslationResults.completeAll(null);
      _pendingComputeArtifacts.completeAll(null);
      _pendingRemoteModels.completeAll(null);
      _pendingRemoteTts.completeAll(null);
      _pendingRemoteSuperResolve.completeAll(null);
      _pendingUrlImages.completeAll(null);
      _pendingRemoteInpaint.completeAll(null);
      _pendingDownloads.completeAll(false);
      _pendingRotations.completeAll(null);
      _pendingBlobs.completeAll(null);
      _pendingPageThumbnails.completeAll(null);
      _pendingGalleryStatus.completeAll(null);
      _pendingUploads.completeAll(false);
      await _computeRuntime.close();
      _secureSession?.close();
      _logWarningSafe(
        failure == null
            ? 'LAN client session read loop ended'
            : 'LAN client session closed after error: $failure',
      );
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
    final LanRequestOptions options = LanRequestOptions.current;
    if (options.cancellation?.isCancelled ?? false) {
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
        // Free the partial buffer; late chunks are ignored.
        _pendingSecureImages.remove(id);
        _abandonRequest(id);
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
            if (_supportsProgress) 'priority': options.priority.index,
          },
        },
        priority: options.priority.index,
        onError: () {
          _pendingSecureImages.remove(id);
          _pending.complete(id, null);
        },
      );
      _trackRequest(id, future, options, () {
        _pendingSecureImages.remove(id);
        _pending.complete(id, null);
      });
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

  /// Operations that neither change host state nor depend on earlier requests.
  /// They must not wait behind a slow one: the peer's deadline is running, and
  /// a `cancel_request` may only arrive after the request it refers to.
  @override
  Future<({
    String host,
    int port,
    String path,
    int size,
    Map<String, dynamic> image,
    String? contentType,
    String? token,
    String? certSha256,
  })?> requestImageStreamUrl(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
  }) async {
    final LanEndpoint? endpoint = remoteEndpoint;
    if (_secureSession == null || endpoint == null || endpoint.port <= 0) {
      return null;
    }
    final LanRequestOptions options = LanRequestOptions.current;
    if (options.cancellation?.isCancelled ?? false) {
      return null;
    }
    final String id = '${++_nextRequestId}';
    final Future<Map<String, dynamic>?> future = _pendingStreamUrls.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'image_stream_url',
        'params': <String, dynamic>{
          'href': imagePageHref,
          if (galleryUrl != null) 'galleryUrl': galleryUrl,
          if (pageIndex != null) 'pageIndex': pageIndex,
          'priority': options.priority.index,
        },
      },
      priority: options.priority.index,
      onError: () => _pendingStreamUrls.complete(id, null),
    );
    final Map<String, dynamic>? data = await future;
    if (data == null) {
      return null;
    }
    final String? streamPath = data['path'] as String?;
    final int? size = (data['size'] as num?)?.toInt();
    final Map<String, dynamic>? image =
        data['image'] is Map
            ? Map<String, dynamic>.from(data['image'] as Map)
            : null;
    if (streamPath == null ||
        streamPath.isEmpty ||
        size == null ||
        size <= 0 ||
        image == null) {
      return null;
    }
    return (
      host: endpoint.host,
      port: (data['port'] as num?)?.toInt() ?? endpoint.port,
      path: streamPath,
      size: size,
      image: image,
      contentType: data['contentType'] as String?,
      token: data['token'] as String?,
      certSha256: data['certSha256'] as String?,
    );
  }

  static const Set<String> _independentOperations = <String>{
    'ping',
    'cancel_request',
    'cache_image',
    'image_stream_url',
    'fetch_url_image',
    'list_galleries',
    'list_cached_galleries',
    'cached_gallery_pages',
    'gallery_manifest',
    'page_thumbnail',
    'translation_result',
    'tts_synthesize',
    'super_resolve_image',
    'cancel_super_resolve',
    'inpaint_and_embed',
    'list_ai_models',
    'upload_logs',
    'fetch_blob',
    'gallery_download_status',
  };

  bool get _supportsProgress =>
      _capabilities.contains(LanProtocolV2.requestProgressCapability);

  /// Arms the keepalive limit and the caller's cancellation for one request.
  void _trackRequest(
    String id,
    Future<Object?> future,
    LanRequestOptions options,
    void Function() complete,
  ) {
    if (_supportsProgress) {
      _progressLimits[id] = _timerScheduler.schedule(
        _requestOverallTimeout,
        () => _progressLimits.remove(id),
      );
    }
    final void Function()? detach = options.cancellation?.addListener(() {
      complete();
      _abandonRequest(id);
    });
    future.whenComplete(() {
      _progressLimits.remove(id)?.cancel();
      detach?.call();
    });
  }

  /// Tells the host to stop working on [id].
  void _abandonRequest(String id) {
    final _LanV2SocketChannel? channel = _secureChannel;
    if (!_supportsProgress || channel == null || channel.isClosed) {
      return;
    }
    final String tag = 'req:$id';
    if (channel.scheduler.removeUnstarted(tag)) {
      return;
    }
    unawaited(
      channel
          .send(
            <String, dynamic>{
              'type': 'request',
              'id': 'cxl${++_nextRequestId}',
              'op': 'cancel_request',
              'params': <String, dynamic>{'requestId': id},
            },
            // Never overtake a request that is still being written.
            bulk: channel.scheduler.hasQueued(tag),
            priority: -1,
          )
          .catchError((Object _) {}),
    );
  }

  @override
  Future<bool> probe(Duration timeout) {
    final int before = _receivedFrames;
    final Completer<bool> result = Completer<bool>();
    final LanScheduledTask timer = _timerScheduler.schedule(timeout, () {
      if (!result.isCompleted) {
        result.complete(_receivedFrames != before);
      }
    });
    // Any answer proves liveness; older peers reply `unsupported_op`.
    unawaited(
      _sendSecure(<String, dynamic>{
        'type': 'request',
        'id': 'ping${++_nextRequestId}',
        'op': 'ping',
      }).catchError((Object _) {}),
    );
    unawaited(
      closed.then((_) {
        timer.cancel();
        if (!result.isCompleted) {
          result.complete(false);
        }
      }),
    );
    return result.future;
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
  Future<LanSharedGalleryPage> listCachedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) {
    if (_secureSession == null) {
      return Future<LanSharedGalleryPage>.value(
        const LanSharedGalleryPage(
          revision: '',
          nextCursor: null,
          galleries: <LanSharedGallerySummary>[],
        ),
      );
    }
    final String id = 'cg${++_nextRequestId}';
    final Future<LanSharedGalleryPage> future = _pendingCachedGalleryPages
        .register(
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
        'op': 'list_cached_galleries',
        'params': <String, dynamic>{
          if (cursor != null) 'cursor': int.tryParse(cursor) ?? 0,
          'limit': limit,
          if (knownRevision != null) 'knownRevision': knownRevision,
        },
      },
      onError:
          () => _pendingCachedGalleryPages.complete(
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
  Future<List<LanCachedGalleryPageInfo>> fetchCachedGalleryPages(int gid) {
    if (_secureSession == null) {
      return Future<List<LanCachedGalleryPageInfo>>.value(
        const <LanCachedGalleryPageInfo>[],
      );
    }
    final String id = 'cp${++_nextRequestId}';
    final Future<List<LanCachedGalleryPageInfo>> future = _pendingCachedPages
        .register(id, timeoutValue: const <LanCachedGalleryPageInfo>[]);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'cached_gallery_pages',
        'params': <String, dynamic>{'gid': gid},
      },
      onError:
          () => _pendingCachedPages.complete(
            id,
            const <LanCachedGalleryPageInfo>[],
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
  Future<List<int>?> requestPageThumbnail(
    String galleryUrl,
    int pageIndex,
  ) async {
    if (_secureSession == null) {
      return null;
    }
    final String id = 'pt${++_nextRequestId}';
    final Future<List<int>?> future = _pendingPageThumbnails.register(
      id,
      timeoutValue: null,
    );
    // Older hosts answer `unsupported_op`, which reads as a miss.
    _sendSecureRequest(<String, dynamic>{
      'type': 'request',
      'id': id,
      'op': 'page_thumbnail',
      'params': <String, dynamic>{
        'galleryUrl': galleryUrl,
        'pageIndex': pageIndex,
      },
    }, onError: () => _pendingPageThumbnails.complete(id, null));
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
  Future<({int verifiedPages, bool original})?> requestGalleryDownloadStatus(
    int gid,
  ) async {
    if (_secureSession == null) {
      return null;
    }
    final String id = 'ds${++_nextRequestId}';
    final Future<Map<String, dynamic>?> future = _pendingGalleryStatus.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(<String, dynamic>{
      'type': 'request',
      'id': id,
      'op': 'gallery_download_status',
      'params': <String, dynamic>{'gid': gid},
    }, onError: () => _pendingGalleryStatus.complete(id, null));
    final Map<String, dynamic>? data = await future;
    return data == null
        ? null
        : (
          verifiedPages: (data['verifiedPages'] as num?)?.toInt() ?? 0,
          original: data['original'] == true,
        );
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
  Future<bool> pushSyncPermissions(Set<LanSharePermission> permissions) async {
    if (_secureSession == null || permissions.isEmpty) {
      return false;
    }
    final String reqId = 'sp${++_nextRequestId}';
    final Future<bool> future = _pendingDownloads.register(
      reqId,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'sync_permissions',
        'params': <String, dynamic>{
          'permissions': permissions.map((p) => p.name).toList(growable: false),
        },
      },
      onError: () => _pendingDownloads.complete(reqId, false),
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
    final LanRequestOptions options = LanRequestOptions.current;
    final LanRequestCancellation? cancellation = options.cancellation;
    if (cancellation?.isCancelled ?? false) {
      return null;
    }
    final String reqId = 'sr${++_nextRequestId}';
    final Future<List<int>?> future = _pendingRemoteSuperResolve.register(
      reqId,
      timeoutValue: null,
      onTimeout: () => _sendCancelSuperResolve(reqId),
    );
    void onCancel() {
      if (_pendingRemoteSuperResolve.complete(reqId, null)) {
        _sendCancelSuperResolve(reqId);
      }
    }
    void Function()? detachCancel = cancellation?.addListener(onCancel);
    unawaited(
      future.whenComplete(() {
        detachCancel?.call();
        detachCancel = null;
      }),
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
    final LanRequestOptions options = LanRequestOptions.current;
    if (options.cancellation?.isCancelled ?? false) {
      return null;
    }
    final String reqId = 'ui${++_nextRequestId}';
    final Future<({List<int> bytes, String? mimeType})?> future =
        _pendingUrlImages.register(
          reqId,
          timeoutValue: null,
          onTimeout: () => _abandonRequest(reqId),
        );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': reqId,
        'op': 'fetch_url_image',
        'params': <String, dynamic>{
          'url': url,
          'forceRefresh': forceRefresh,
          if (_supportsProgress) 'priority': options.priority.index,
        },
      },
      priority: options.priority.index,
      onSent: () => _pendingUrlImages.touch(reqId),
      onError: () => _pendingUrlImages.complete(reqId, null),
    );
    _trackRequest(
      reqId,
      future,
      options,
      () => _pendingUrlImages.complete(reqId, null),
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
  Future<bool> uploadLogs({
    required List<Map<String, String>> files,
    String? deviceName,
  }) async {
    if (_secureSession == null || files.isEmpty) {
      return false;
    }
    final String id = 'lg${++_nextRequestId}';
    final Future<bool> future = _pendingUploads.register(
      id,
      timeoutValue: false,
    );
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'upload_logs',
        'params': <String, dynamic>{
          if (deviceName != null && deviceName.isNotEmpty)
            'deviceName': deviceName,
          'files': files,
        },
      },
      onError: () => _pendingUploads.complete(id, false),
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
  Future<List<Map<String, dynamic>>?> requestAccountPool() {
    if (_secureSession == null ||
        !_capabilities.contains(LanProtocolV2.accountPoolCapability)) {
      return Future<List<Map<String, dynamic>>?>.value();
    }
    final String id = 'p${++_nextRequestId}';
    final Future<List<Map<String, dynamic>>?> future = _pendingAccountPools
        .register(id, timeoutValue: null);
    _sendSecureRequest(
      <String, dynamic>{
        'type': 'request',
        'id': id,
        'op': 'account_pool',
        'params': const <String, dynamic>{},
      },
      onError: () => _pendingAccountPools.complete(id, null),
    );
    return future;
  }

  @override
  Future<bool> pushAccountPool(List<Map<String, dynamic>> entries) {
    if (_secureSession == null ||
        !_capabilities.contains(LanProtocolV2.accountPoolCapability)) {
      return Future<bool>.value(false);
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
        'op': 'push_account_pool',
        'params': <String, dynamic>{'entries': entries},
      },
      onError: () => _pendingDownloads.complete(id, false),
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
    final _LanV2SocketChannel? channel = _secureChannel;
    if (channel == null) {
      return;
    }
    final String tag = 'req:$targetRequestId';
    if (channel.scheduler.removeUnstarted(tag)) {
      return;
    }
    unawaited(
      channel
          .send(
            <String, dynamic>{
              'type': 'request',
              'id': 'csr${++_nextRequestId}',
              'op': 'cancel_super_resolve',
              'params': <String, dynamic>{'requestId': targetRequestId},
            },
            bulk: channel.scheduler.hasQueued(tag),
            priority: -1,
          )
          .catchError((Object _) {}),
    );
  }

  void _sendSecureRequest(
    Map<String, dynamic> payload, {
    int priority = 1,
    VoidCallback? onSent,
    required VoidCallback onError,
  }) {
    unawaited(
      _sendSecure(payload, priority: priority).then(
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

  Future<void> _sendSecure(
    Map<String, dynamic> payload, {
    int priority = 1,
  }) {
    // Every secure session has a channel; it is the socket's only writer.
    return _secureChannel?.send(payload, priority: priority) ??
        Future<void>.error(StateError('LAN secure channel unavailable'));
  }

  Future<void> _sendSecureBinary(Map<String, dynamic> meta, List<int> payload) {
    return _secureChannel?.sendBinary(meta, payload) ??
        Future<void>.error(StateError('LAN secure channel unavailable'));
  }

  Future<void> _handleSecureMessage(
    Map<String, dynamic> message, {
    Uint8List? binaryPayload,
  }) async {
    if (_secureChannel?.handleFlowAck(message) ?? false) {
      return;
    }
    if (message['type'] == 'request') {
      final _LanV2SocketChannel? channel = _secureChannel;
      if (_onIncomingRequest != null && channel != null) {
        // The read loop must keep running: a handler may be sending bulk data
        // that waits for acknowledgements read by this loop.
        Future<void> handle(Object? _) =>
            _onIncomingRequest(message, binaryPayload, channel);
        final Object? op = message['op'];
        if (_independentOperations.contains(op)) {
          unawaited(handle(null).catchError((Object _) {}));
        } else {
          _dispatchTail = _dispatchTail.then(handle).catchError((Object error) {
            _logWarningSafe('LAN request handling failed: $error');
          });
        }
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
    if (type == 'progress') {
      if (_progressLimits.containsKey(id)) {
        _pending.touch(id);
        _pendingUrlImages.touch(id);
      }
      return;
    }
    if (type == 'image_miss') {
      _pendingSecureImages.remove(id);
      _pending.complete(id, null);
      return;
    }
    if (type == 'image_begin') {
      _beginImage(id, message);
      return;
    }
    if (type == 'image_chunk') {
      _acceptImageChunk(id, message, binaryPayload);
      return;
    }
    if (type != 'response') {
      return;
    }
    final String op = message['op'] as String? ?? '';
    if (op == 'rotate_token' || op == 'commit_token') {
      _pendingRotations.complete(id, message);
      return;
    }
    if (message['ok'] != true) {
      // An explicit error response (permission denied, unknown gallery) should
      // complete the pending request as a miss instead of leaving it to sit
      // until its timeout fires.
      if (op == 'gallery_manifest') {
        _pendingManifests.complete(id, null);
      } else if (op == 'list_cached_galleries') {
        _pendingCachedGalleryPages.complete(
          id,
          const LanSharedGalleryPage(
            revision: '',
            nextCursor: null,
            galleries: <LanSharedGallerySummary>[],
          ),
        );
      } else if (op == 'cached_gallery_pages') {
        _pendingCachedPages.complete(id, const <LanCachedGalleryPageInfo>[]);
      } else if (op == 'image_stream_url') {
        _pendingStreamUrls.complete(id, null);
      } else if (op == 'login_state' || op == 'application_history') {
        _pendingUnifiedState.complete(id, null);
      } else if (op == 'application_settings') {
        _pendingApplicationSettings.complete(id, null);
      } else if (op == 'account_pool') {
        _pendingAccountPools.complete(id, null);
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
      } else if (op == 'fetch_blob') {
        _pendingBlobs.complete(id, null);
      } else if (op == 'page_thumbnail') {
        _pendingPageThumbnails.complete(id, null);
      } else if (op == 'gallery_download_status') {
        _pendingGalleryStatus.complete(id, null);
      } else if (op == 'fetch_url_image') {
        _pendingUrlImages.complete(id, null);
      } else if (op == 'inpaint_and_embed') {
        _pendingRemoteInpaint.complete(id, null);
      } else if (op == 'upload_cache' ||
          op == 'compute_put_artifact' ||
          op == 'upload_translation_result' ||
          op == 'upload_logs') {
        _pendingUploads.complete(id, false);
      } else if (op == 'download_gallery' ||
          op == 'push_history' ||
          op == 'push_login_state' ||
          op == 'push_account_pool' ||
          op == 'download_ai_model' ||
          op == 'delete_ai_model' ||
          op == 'select_ai_model' ||
          op == 'sync_permissions') {
        _pendingDownloads.complete(id, false);
      }
      return;
    }
    if (op == 'list_galleries') {
      final LanSharedGalleryPage page = LanSharedGalleryPage.fromJson(
        Map<String, dynamic>.from(message['data'] as Map? ?? const {}),
      );
      _pendingGalleryPages.complete(id, page);
    } else if (op == 'list_cached_galleries') {
      final LanSharedGalleryPage page = LanSharedGalleryPage.fromJson(
        Map<String, dynamic>.from(message['data'] as Map? ?? const {}),
      );
      _pendingCachedGalleryPages.complete(id, page);
    } else if (op == 'cached_gallery_pages') {
      final Map<String, dynamic> data = Map<String, dynamic>.from(
        message['data'] as Map? ?? const {},
      );
      final List<LanCachedGalleryPageInfo> pages =
          (data['pages'] as List? ?? const [])
              .whereType<Map>()
              .map(
                (p) => LanCachedGalleryPageInfo.fromJson(
                  Map<String, dynamic>.from(p),
                ),
              )
              .toList(growable: false);
      _pendingCachedPages.complete(id, pages);
    } else if (op == 'gallery_manifest') {
      _pendingManifests.complete(
        id,
        LanGalleryManifest.fromJson(
          Map<String, dynamic>.from(message['data'] as Map? ?? const {}),
        ),
      );
    } else if (op == 'image_stream_url') {
      _pendingStreamUrls.complete(
        id,
        message['data'] is Map
            ? Map<String, dynamic>.from(message['data'] as Map)
            : null,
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
    } else if (op == 'account_pool') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      final List<Map<String, dynamic>>? entries =
          data?['entries'] is List
              ? (data!['entries'] as List)
                  .whereType<Map>()
                  .map((Map item) => Map<String, dynamic>.from(item))
                  .toList(growable: false)
              : null;
      _pendingAccountPools.complete(id, entries);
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
      _pendingComputeArtifacts.complete(id, bytes);
    } else if (op == 'upload_cache' ||
        op == 'compute_put_artifact' ||
        op == 'upload_translation_result' ||
        op == 'upload_logs') {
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
      if (_hasTlsBlobRef(data)) {
        unawaited(
          _fetchBlob(
            data!,
            onFallback: () => _pendingRemoteTts.touch(id),
          ).then(
            (List<int>? bytes) => _pendingRemoteTts.complete(id, bytes),
            onError: (Object _) => _pendingRemoteTts.complete(id, null),
          ),
        );
        return;
      }
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['audio'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      _pendingRemoteTts.complete(id, bytes);
    } else if (op == 'super_resolve_image') {
      final Map<String, dynamic>? data =
          message['data'] is Map
              ? Map<String, dynamic>.from(message['data'] as Map)
              : null;
      if (_hasTlsBlobRef(data)) {
        unawaited(
          _fetchBlob(
            data!,
            onFallback: () => _pendingRemoteSuperResolve.touch(id),
          ).then(
            (List<int>? bytes) => _pendingRemoteSuperResolve.complete(id, bytes),
            onError: (Object _) => _pendingRemoteSuperResolve.complete(id, null),
          ),
        );
        return;
      }
      final List<int>? bytes =
          binaryPayload != null && binaryPayload.isNotEmpty
              ? binaryPayload
              : (() {
                final String? encoded = data?['imageData'] as String?;
                return encoded != null && encoded.isNotEmpty
                    ? _decodeBytes(encoded)
                    : null;
              })();
      _pendingRemoteSuperResolve.complete(id, bytes);
    } else if (op == 'fetch_blob') {
      _pendingBlobs.complete(id, binaryPayload);
    } else if (op == 'page_thumbnail') {
      final Object? data = message['data'];
      final Object? encoded = data is Map ? data['imageData'] : null;
      _pendingPageThumbnails.complete(
        id,
        binaryPayload ?? (encoded is String ? _decodeBytes(encoded) : null),
      );
    } else if (op == 'gallery_download_status') {
      _pendingGalleryStatus.complete(
        id,
        message['data'] is Map
            ? Map<String, dynamic>.from(message['data'] as Map)
            : null,
      );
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
      _pendingRemoteInpaint.complete(
        id,
        bytes != null && bytes.isNotEmpty
            ? (bytes: bytes, embedded: data?['embedded'] == true)
            : null,
      );
    } else if (op == 'download_gallery' ||
        op == 'push_history' ||
        op == 'push_login_state' ||
        op == 'push_account_pool' ||
        op == 'download_ai_model' ||
        op == 'delete_ai_model' ||
        op == 'select_ai_model' ||
        op == 'sync_permissions') {
      _pendingDownloads.complete(id, true);
    }
  }

  void _beginImage(String id, Map<String, dynamic> message) {
    // Timed out, cancelled or never requested.
    if (!_pending.contains(id)) {
      return;
    }
    final Object? length = message['byteLength'];
    final Object? image = message['image'];
    if (_pendingSecureImages.containsKey(id) ||
        length is! int ||
        length <= 0 ||
        length > LanProtocolV2.maxImageBytes ||
        image is! Map) {
      _failImage(id, 'invalid begin record');
      return;
    }
    _pendingSecureImages[id] = _LanImageAssembly(
      image: Map<String, dynamic>.from(image),
      bytes: Uint8List(length),
    );
    _pending.touch(id);
  }

  void _acceptImageChunk(
    String id,
    Map<String, dynamic> message,
    Uint8List? binaryPayload,
  ) {
    final _LanImageAssembly? assembly = _pendingSecureImages[id];
    // Late chunk of a request we already gave up on.
    if (assembly == null) {
      return;
    }
    List<int>? chunk = binaryPayload;
    final Object? encoded = message['data'];
    if (chunk == null && encoded is String) {
      try {
        chunk = _decodeBytes(encoded);
      } on FormatException {
        chunk = null;
      }
    }
    if (chunk == null || chunk.isEmpty) {
      _failImage(id, 'empty chunk');
      return;
    }
    final Object? offset = message['offset'];
    final int end = assembly.received + chunk.length;
    final bool isFinal = message['final'] == true;
    if (message['index'] != assembly.nextIndex ||
        (offset != null && offset != assembly.received) ||
        end > assembly.bytes.length ||
        isFinal != (end == assembly.bytes.length)) {
      _failImage(id, 'chunk does not match the announced image');
      return;
    }
    _pending.touch(id);
    assembly.bytes.setRange(assembly.received, end, chunk);
    assembly.received = end;
    assembly.nextIndex++;
    if (isFinal) {
      _pendingSecureImages.remove(id);
      _pending.complete(
        id,
        LanSharedImage(image: assembly.image, bytes: assembly.bytes),
      );
    }
  }

  /// Fails one transfer and keeps the session.
  void _failImage(String id, String reason) {
    _logWarningSafe('LAN image transfer $id rejected: $reason');
    _pendingSecureImages.remove(id);
    _pending.complete(id, null);
    _abandonRequest(id);
  }

  @override
  bool get supportsTokenRotation =>
      _capabilities.contains(LanProtocolV2.tokenRotationCapability);

  @override
  Future<String?> requestTokenRotation() async {
    final Map<String, dynamic>? response = await _rotationRequest(
      'rotate_token',
      const <String, dynamic>{},
    );
    return response?['ok'] == true ? response!['token'] as String? : null;
  }

  @override
  Future<bool> commitTokenRotation(String token) async {
    final Map<String, dynamic>? response = await _rotationRequest(
      'commit_token',
      <String, dynamic>{
        'tokenHash': LanDeviceTrustService.accessTokenHash(token),
      },
    );
    return response?['ok'] == true;
  }

  Future<Map<String, dynamic>?> _rotationRequest(
    String op,
    Map<String, dynamic> params,
  ) {
    if (_closed.isCompleted) {
      return Future<Map<String, dynamic>?>.value();
    }
    final String id = 'rot${++_nextRequestId}';
    final Future<Map<String, dynamic>?> future = _pendingRotations.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(<String, dynamic>{
      'type': 'request',
      'id': id,
      'op': op,
      'params': params,
    }, onError: () => _pendingRotations.complete(id, null));
    return future;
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
    Map<String, dynamic>? configuration,
  }) => _computeRuntime.requestCompute(
    taskId: taskId,
    capability: capability,
    modelHash: modelHash,
    configHash: configHash,
    promptHash: promptHash,
    input: input,
    deadlineEpochMs: deadlineEpochMs,
    commitGate: commitGate,
    configuration: configuration,
  );

  bool _hasTlsBlobRef(Map<String, dynamic>? data) {
    if (data == null) {
      return false;
    }
    final String? token = data['blobToken'] as String?;
    final String? certSha256 = data['certSha256'] as String?;
    final num? port = data['blobPort'] as num?;
    return token != null &&
        token.isNotEmpty &&
        certSha256 != null &&
        certSha256.length == 64 &&
        port != null &&
        port.toInt() > 0;
  }

  /// The TLS port first; when it cannot be reached, the finished result comes
  /// over this socket instead of being thrown away.
  Future<List<int>?> _fetchBlob(
    Map<String, dynamic> data, {
    required void Function() onFallback,
  }) async {
    final List<int>? direct = await _fetchTlsBlob(data);
    if (direct != null || _closed.isCompleted) {
      return direct;
    }
    onFallback();
    final String id = 'blob${++_nextRequestId}';
    final Future<List<int>?> future = _pendingBlobs.register(
      id,
      timeoutValue: null,
    );
    _sendSecureRequest(<String, dynamic>{
      'type': 'request',
      'id': id,
      'op': 'fetch_blob',
      'params': <String, dynamic>{'blobToken': data['blobToken']},
    }, onError: () => _pendingBlobs.complete(id, null));
    return future;
  }

  Future<List<int>?> _fetchTlsBlob(Map<String, dynamic> data) async {
    final LanEndpoint? endpoint = remoteEndpoint;
    if (endpoint == null) {
      return null;
    }
    final String token = data['blobToken'] as String;
    final String certSha256 = data['certSha256'] as String;
    final int port = (data['blobPort'] as num).toInt();
    final String blobPath = (data['blobPath'] as String?) ?? '/v2/blob';
    final int expectedSize = (data['blobSize'] as num?)?.toInt() ?? 0;
    final HttpClient client =
        createLanHttpClient(
            connectionTimeout: const Duration(seconds: 4),
            context: SecurityContext(withTrustedRoots: false),
          )
          ..autoUncompress = false
          ..badCertificateCallback =
              (X509Certificate cert, String host, int p) =>
                  LanEphemeralTlsIdentity.verifyPinnedCertificate(
                    cert,
                    certSha256,
                  );
    try {
      final Uri uri = Uri(
        scheme: 'https',
        host: endpoint.host,
        port: port,
        path: blobPath,
      );
      final HttpClientRequest req = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      req.headers.set(HttpHeaders.authorizationHeader, 'Bearer $token');
      final HttpClientResponse res = await req.close().timeout(
        const Duration(seconds: 15),
      );
      if (res.statusCode != HttpStatus.ok) {
        await res.drain<void>();
        return null;
      }
      final BytesBuilder builder = BytesBuilder(copy: false);
      await for (final List<int> chunk in res.timeout(
        const Duration(seconds: 15),
      )) {
        _onBytesReceived(chunk.length);
        builder.add(chunk);
        if (builder.length > LanProtocolV2.maxImageBytes) {
          throw const FormatException('LAN TLS blob exceeded maxImageBytes');
        }
      }
      final Uint8List bytes = builder.takeBytes();
      if (bytes.isEmpty || (expectedSize > 0 && bytes.length != expectedSize)) {
        return null;
      }
      return bytes;
    } on Object catch (error) {
      log.warning('LAN TLS 1.3 blob fetch failed: $error');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  List<int> _decodeBytes(String value) =>
      base64Url.decode(base64Url.normalize(value));
}

class _LanImageAssembly {
  final Map<String, dynamic> image;
  final Uint8List bytes;
  int received = 0;
  int nextIndex = 0;

  _LanImageAssembly({required this.image, required this.bytes});
}

class _LanComputeSessionArtifacts {
  final LinkedHashMap<
    String,
    ({LanSharePermission permission, int sizeBytes, bool uploadedByPeer})
  >
  _entries =
      LinkedHashMap<
        String,
        ({LanSharePermission permission, int sizeBytes, bool uploadedByPeer})
      >();
  int _uploadedBytes = 0;

  bool canUpload(String hash, int sizeBytes) =>
      sizeBytes > 0 && sizeBytes <= LanComputeProtocol.maxArtifactBytes;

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
    final previous = _entries.remove(hash);
    if (previous != null && previous.uploadedByPeer) {
      _uploadedBytes -= previous.sizeBytes;
    }
    if (uploadedByPeer) {
      _uploadedBytes += sizeBytes;
      while (_uploadedBytes > LanComputeProtocol.maxArtifactBytes &&
          _entries.isNotEmpty) {
        String? oldestUploadedKey;
        for (final entry in _entries.entries) {
          if (entry.value.uploadedByPeer) {
            oldestUploadedKey = entry.key;
            break;
          }
        }
        if (oldestUploadedKey == null) {
          break;
        }
        final removed = _entries.remove(oldestUploadedKey)!;
        _uploadedBytes -= removed.sizeBytes;
      }
    }
    _entries[hash] = (
      permission: permission,
      sizeBytes: sizeBytes,
      uploadedByPeer: uploadedByPeer,
    );
  }

  LanSharePermission? requiredPermissionFor(String hash) =>
      _entries[hash]?.permission;
}
