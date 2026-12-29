import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/lan_trust_dialog.dart';

import 'account_pool/account_pool_service.dart';
import 'jh_service.dart';
import 'lan_compute_protocol.dart';
import 'lan_transfer_rate.dart';
import 'lan_compute_runtime.dart';
import 'lan_device_identity_resolver.dart';
import 'lan_protocol_v2.dart' show LanRequestOptions;
import 'lan_secure_pairing.dart';
import 'lan_trust_repository.dart';
import 'lan_unified_state_service.dart';
import 'log.dart';
import 'path_service.dart';

LanDeviceTrustService lanDeviceTrustService = LanDeviceTrustService();

/// The message key shown for a failed pairing.
String lanPairingErrorKey(Object error) =>
    error is LanPairingDowngradeException
        ? 'lanPairingDowngradeRefused'
        : 'lanPairingFailed';

abstract interface class LanPeerSession {
  Future<void> get closed;

  /// Requests an image by its image-page URL. [galleryUrl] + [pageIndex] let
  /// the host fall back to its downloaded gallery when the image is not in the
  /// online image cache; both are optional (older peers omit them).
  Future<LanSharedImage?> requestImageCache(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
  });

  /// Requests a short-lived HTTP streaming URL for an image file so the client
  /// can download it directly over TCP keep-alive without WebSocket chunking
  /// or pure-Dart encryption overhead. Returns null when unsupported or missed.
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
  }) async => null;

  /// Lists the downloaded galleries the peer shares (needs the `downloads`
  /// permission on the host side).
  Future<List<LanSharedGallerySummary>> listDownloadedGalleries();

  Future<LanSharedGalleryPage> listDownloadedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) async {
    // Keep older test doubles and third-party session adapters source
    // compatible while allowing v2 peers to provide a real cursor page.
    final List<LanSharedGallerySummary> galleries =
        await listDownloadedGalleries();
    return LanSharedGalleryPage(
      revision: '',
      nextCursor: null,
      galleries: galleries,
    );
  }

  /// Lists cached-only galleries the peer shares (needs the `imageCache`
  /// permission on the host side).
  Future<LanSharedGalleryPage> listCachedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) async => const LanSharedGalleryPage(
    revision: '',
    nextCursor: null,
    galleries: <LanSharedGallerySummary>[],
  );

  /// Lists the cached page entries the peer holds for [gid] (needs the
  /// `imageCache` permission on the host side).
  Future<List<LanCachedGalleryPageInfo>> fetchCachedGalleryPages(
    int gid,
  ) async => const <LanCachedGalleryPageInfo>[];

  /// Asks the peer to download a gallery on this device (LAN remote download).
  /// Returns whether the host accepted the request. Older peers and test
  /// doubles return false (not supported).
  Future<bool> requestDownloadGallery(LanRemoteDownloadRequest request) async =>
      false;

  /// Pushes one cache file to the peer so it can serve it later (the "move
  /// cache to server" flow). Returns whether the host stored it.
  Future<bool> pushCacheFile(String key, List<int> bytes) async => false;

  /// Sends this device's (merged) application history to the peer so the host
  /// ends up with both sides' histories after a pull. Returns whether the host
  /// imported it.
  Future<bool> pushHistory(LanUnifiedStatePayload payload) async => false;

  Future<bool> uploadLogs({
    required List<Map<String, String>> files,
    String? deviceName,
  }) async => false;

  /// Sends this device's login state to the peer so an unlogged device adopts
  /// the account even when THIS device initiated the connection. Returns
  /// whether the peer imported it.
  Future<bool> pushLoginState(LanLoginStateSnapshot snapshot) async => false;

  Future<void> close();
}

/// A session that can ask whether the peer holds a gallery completely.
abstract interface class LanGalleryStatusSession {
  /// How many pages of [gid] the peer holds as complete files: the whole page
  /// count or 0. Null when the peer cannot tell (older version, no answer).
  Future<({int verifiedPages, bool original})?> requestGalleryDownloadStatus(
    int gid,
  );
}

/// A session that can ask the peer for a small preview of a downloaded page.
abstract interface class LanPageThumbnailSession {
  Future<List<int>?> requestPageThumbnail(String galleryUrl, int pageIndex);
}

abstract interface class LanGalleryManifestSession {
  Future<LanGalleryManifest?> fetchGalleryManifest(String galleryUrl);
}

/// Optional cache-upload surface that transfers the image-page index together
/// with the bytes. A bare cache key cannot later be resolved from the page URL.
abstract interface class LanIndexedCacheSession {
  Future<bool> pushIndexedCacheFile({
    required String key,
    required List<int> bytes,
    required String imagePageHref,
    required Map<String, dynamic> image,
  });
}

/// Optional v2 capability surface. Keeping this separate from the frozen
/// image/gallery session contract lets older test doubles and peers continue
/// to connect without widening the connection-state machine.
abstract interface class LanUnifiedStateSession {
  Future<LanLoginStateSnapshot?> requestLoginState();

  Future<LanUnifiedStatePayload?> requestApplicationHistory();
}

abstract interface class LanApplicationSettingsSession {
  Future<LanApplicationSettingsPayload?> requestApplicationSettings();
}

/// Optional v2 capability surface for syncing the multi-account pool over
/// the authenticated encrypted LAN channel.
abstract interface class LanAccountPoolSession {
  Future<List<Map<String, dynamic>>?> requestAccountPool();

  Future<bool> pushAccountPool(List<Map<String, dynamic>> entries) async =>
      false;
}

class LanSharedTranslationResult {
  final String persistentKey;
  final Map<String, dynamic> result;

  const LanSharedTranslationResult({
    required this.persistentKey,
    required this.result,
  });
}

abstract interface class LanTranslationResultsSession {
  Future<LanSharedTranslationResult?> requestTranslationResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
  });

  Future<bool> pushTranslationResult({
    required String persistentKey,
    required String sourceHash,
    String? targetLanguage,
    required Map<String, dynamic> result,
  }) async => false;
}

abstract interface class LanComputeArtifactSession {
  Future<bool> putComputeArtifact({
    required LanComputeArtifactKind kind,
    required String hash,
    required List<int> bytes,
  });

  Future<List<int>?> getComputeArtifact({required String hash});
}

abstract interface class LanPermissionSyncSession {
  Future<bool> pushSyncPermissions(Set<LanSharePermission> permissions);
}

abstract interface class LanModelManagementSession {
  Future<List<Map<String, dynamic>>?> listRemoteModels();

  Future<bool> requestDownloadModel({required String id, required String area});

  Future<bool> requestDeleteModel({required String id, String? area});

  Future<bool> requestSelectModel({required String id, required String area});

  Future<List<int>?> requestRemoteTts(Map<String, dynamic> params);

  Future<List<int>?> requestRemoteSuperResolve(Map<String, dynamic> params);

  Future<({List<int> bytes, String? mimeType})?> requestUrlImage({
    required String url,
    bool forceRefresh = false,
  }) async => null;

  Future<({List<int> bytes, bool embedded})?> requestRemoteInpaintEmbed(
    Map<String, dynamic> params,
  ) async => null;
}

/// A session that knows which endpoint it connected to.
abstract interface class LanEndpointSession {
  LanEndpoint? get remoteEndpoint;
}

/// A session that can check whether the peer still answers.
abstract interface class LanProbeableSession {
  Future<bool> probe(Duration timeout);
}

/// A session over which access tokens can be rotated (`tokenRotationV1`).
abstract interface class LanTokenRotationSession {
  bool get supportsTokenRotation;

  /// Asks the peer for a new token. It keeps accepting the old one until
  /// [commitTokenRotation] or the first use of the new one.
  Future<String?> requestTokenRotation();

  Future<bool> commitTokenRotation(String token);
}

abstract interface class LanPeerBroadcaster {
  Future<void> refreshBroadcast();
}

abstract interface class LanScheduledTask {
  void cancel();
}

abstract interface class LanTimerScheduler {
  LanScheduledTask schedule(Duration delay, void Function() callback);
}

class RealLanTimerScheduler implements LanTimerScheduler {
  const RealLanTimerScheduler();

  @override
  LanScheduledTask schedule(Duration delay, void Function() callback) =>
      _RealLanScheduledTask(Timer(delay, callback));
}

class _RealLanScheduledTask implements LanScheduledTask {
  final Timer _timer;

  const _RealLanScheduledTask(this._timer);

  @override
  void cancel() => _timer.cancel();
}

class LanSharedImage {
  final Map<String, dynamic> image;
  final List<int> bytes;

  const LanSharedImage({required this.image, required this.bytes});
}

abstract interface class LanPeerConnector {
  Future<LanPeerSession> connect({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  });
}

abstract interface class LanPeerPairer {
  Future<LanPairingExchange> requestPairing({
    required LanDiscoveredPeer peer,
    required String localDeviceId,
    required String localIdentityPublicKey,
    required String localIdentityFingerprint,
  });
}

class LanPairingExchange {
  final String remoteAccessToken;
  final String localInboundAccessToken;

  /// The tokens were exchanged encrypted and both identities were signed.
  final bool secure;

  const LanPairingExchange({
    required this.remoteAccessToken,
    required this.localInboundAccessToken,
    this.secure = false,
  });
}

class LanIncomingPairingRequest {
  final String requestId;
  final LanDiscoveredPeer peer;
  final DateTime requestedAt;

  /// Short authentication code; null for legacy plaintext pairing.
  final String? verificationCode;

  /// The peer uses the plaintext pairing path; approval needs a warning.
  final bool legacy;

  const LanIncomingPairingRequest({
    required this.requestId,
    required this.peer,
    required this.requestedAt,
    this.verificationCode,
    this.legacy = false,
  });
}

/// A pairing this device started and whose user has to confirm it before the
/// access token is sent.
class LanOutgoingPairingConfirmation {
  final String requestId;
  final LanDiscoveredPeer peer;

  /// Null for legacy plaintext pairing.
  final String? verificationCode;
  final bool legacy;

  const LanOutgoingPairingConfirmation({
    required this.requestId,
    required this.peer,
    required this.verificationCode,
    required this.legacy,
  });
}

class _PendingIncomingPairing {
  final LanIncomingPairingRequest request;

  /// Arrives after the initiator's user confirmed; null when it gave up.
  final Future<String?> remoteAccessToken;
  final Completer<LanPairingAcceptance?> completer;
  bool accepting = false;

  _PendingIncomingPairing({
    required this.request,
    required this.remoteAccessToken,
    required this.completer,
  });
}

class LanDeviceTrustService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  static const String devicesChangedId = 'lanTrustedDevices';
  static const String discoveredDevicesChangedId = 'lanDiscoveredDevices';
  static const String incomingPairingsChangedId = 'lanIncomingPairings';
  static const String identityChangedId = 'lanLocalIdentity';

  /// Any device's connection state changed.
  static const String connectionsChangedId = 'lanConnections';
  static const String trafficChangedId = 'lanTraffic';
  static const String connectionIdPrefix = 'lanConnection';
  static const Duration retryCooldown = Duration(seconds: 3);
  static const Duration maxRetryCooldown = Duration(seconds: 30);
  static const Duration peerRequestTimeout = Duration(seconds: 3);
  static const Duration modelRequestTimeout = Duration(seconds: 10);
  static const Duration remoteTtsTimeout = Duration(seconds: 180);
  static const Duration remoteSuperResolveTimeout = Duration(seconds: 60);
  static const Duration remoteInpaintTimeout = Duration(seconds: 120);
  // Upper limit only; the session times out sooner when nothing progresses.
  static const Duration remoteUrlImageTimeout = Duration(seconds: 120);

  /// Attempts at the fast backoff before an unseen device is retried slowly.
  static const int fastRetryAttempts = 5;
  static const Duration slowRetryDelay = Duration(minutes: 1);
  static const Duration maxSlowRetryDelay = Duration(minutes: 5);
  static const int maxEndpointsPerDevice = 5;

  /// Listing galleries or reading a manifest may hit a busy host.
  static const Duration metadataRequestTimeout = Duration(seconds: 10);

  /// How long a request waits for a connection that just dropped.
  static const Duration requestReconnectWait = Duration(seconds: 5);

  /// A device counts as "just dropped" for this long after its last session.
  static const Duration recentSessionWindow = Duration(minutes: 10);

  /// Right after a drop the device is dialled repeatedly while waiting.
  static const Duration freshDropWindow = Duration(seconds: 15);

  /// Optional callback invoked whenever a peer transitions to connected.
  void Function(String deviceId)? onPeerConnected;
  static const Duration incomingPairingTimeout = Duration(minutes: 2);

  final LanTrustRepository? _repositoryOverride;
  final LanUnifiedStateService? _unifiedStateOverride;
  final Future<List<Map<String, dynamic>>> Function()?
  _exportAccountPoolOverride;
  final Future<int> Function(List<Map<String, dynamic>> entries)?
  _importAccountPoolOverride;
  final bool _registerWithGet;
  LanPeerConnector? _connector;
  LanPeerPairer? _pairer;
  LanPeerBroadcaster? _broadcaster;
  StreamSubscription<LanDiscoveredPeer>? _discoverySubscription;
  final Map<String, LanPeerSession> _sessions = {};
  final Map<String, int> _inboundSessionCounts = <String, int>{};
  final Map<String, Future<void>> _connecting = {};
  final Map<String, LanScheduledTask> _retryTimers = {};
  final Map<String, int> _retryAttempts = {};
  final Map<String, LanConnectionSnapshot> _connectionStates = {};

  /// When each device last had a session, and last refused one, in this run.
  final Map<String, DateTime> _lastSessionAt = {};
  final Map<String, DateTime> _lastConnectFailureAt = {};
  final Map<String, LanDiscoveredPeer> _discoveredPeers = {};
  final Map<String, DateTime> _discoveredAt = {};
  final Set<String> _lostPeerIds = <String>{};
  final Map<String, bool> _peerLiteEditions = <String, bool>{};

  /// Last successful endpoints per trusted device, most recent first.
  final Map<String, List<LanEndpoint>> _endpoints = {};
  final Random _jitterRandom = Random();

  /// Devices already shown the global trust dialog this session, so a
  /// re-broadcast heartbeat does not re-prompt.
  final Set<String> _promptedDeviceIds = <String>{};

  /// Incoming pairing dialogs are serialized so simultaneous requests do not
  /// stack multiple modal routes on top of each other.
  final Set<String> _promptingIncomingPairingDeviceIds = <String>{};
  Future<void> _incomingPairingPromptQueue = Future<void>.value();
  final Map<String, _PendingIncomingPairing> _incomingPairings = {};
  final Set<String> _pairingDeviceIds = {};
  final Map<String, LanScheduledTask> _incomingPairingTimers = {};
  final Random _secureRandom;
  final LanTimerScheduler _timerScheduler;
  final DateTime Function() _clock;
  final Duration _retryDelay;
  final Duration _maxRetryDelay;
  final Duration _incomingPairingDelay;
  final Set<String> _disconnectRequested = {};
  final Future<LanTrustDecision?> Function(LanDiscoveredPeer peer)?
  _trustDialogPresenter;
  final Future<bool?> Function(LanOutgoingPairingConfirmation confirmation)?
  _pairingConfirmationPresenter;
  final Map<String, ({LanOutgoingPairingConfirmation confirmation, Completer<bool> completer})>
  _outgoingConfirmations = {};

  /// Fingerprints that advertised secure pairing during this run.
  final Set<String> _securePairingFingerprints = <String>{};

  /// Every live session per device, including ones that lost a simultaneous
  /// dial; [_sessions] holds only the one requests are sent on.
  final Map<String, Set<LanPeerSession>> _deviceSessions = {};

  /// Raw accepted sockets per device.
  final Map<String, Set<Future<void> Function()>> _peerSockets = {};
  final Set<String> _revoking = <String>{};
  final Set<String> _rotatingTokens = <String>{};
  final Future<LanDeviceIdentityInfo> Function() _deviceIdentityResolver;
  bool _globalDialogReady = false;

  late LanTrustRepository _repository;
  SimpleKeyPair? _localIdentityKeyPair;
  bool isEnabled = false;
  String localDeviceId = '';
  String localDisplayName = '';
  String localIdentityPublicKey = '';
  String localIdentityFingerprint = '';
  final List<TrustedLanDevice> trustedDevices = [];
  int sentBytes = 0;
  int receivedBytes = 0;
  final Map<String, int> _sentBytesByDevice = <String, int>{};
  final Map<String, int> _receivedBytesByDevice = <String, int>{};

  final Map<String, LanTransferRate> _sendRates = <String, LanTransferRate>{};
  final Map<String, LanTransferRate> _receiveRates =
      <String, LanTransferRate>{};

  int get totalTransferredBytes => sentBytes + receivedBytes;

  int sendRateFor(String deviceId) =>
      _sendRates[deviceId]?.bytesPerSecond ?? 0;

  int receiveRateFor(String deviceId) =>
      _receiveRates[deviceId]?.bytesPerSecond ?? 0;

  int sentBytesFor(String deviceId) => _sentBytesByDevice[deviceId] ?? 0;

  int receivedBytesFor(String deviceId) =>
      _receivedBytesByDevice[deviceId] ?? 0;

  int transferredBytesFor(String deviceId) =>
      sentBytesFor(deviceId) + receivedBytesFor(deviceId);

  LanDeviceTrustService({
    LanTrustRepository? repository,
    LanPeerConnector? connector,
    LanPeerPairer? pairer,
    LanUnifiedStateService? unifiedState,
    Future<List<Map<String, dynamic>>> Function()? exportAccountPoolForLan,
    Future<int> Function(List<Map<String, dynamic>> entries)?
    importAccountPoolFromLan,
    Random? secureRandom,
    LanTimerScheduler? timerScheduler,
    DateTime Function()? clock,
    Duration retryDelay = retryCooldown,
    Duration maxRetryDelay = maxRetryCooldown,
    Duration incomingPairingDelay = incomingPairingTimeout,
    Future<LanTrustDecision?> Function(LanDiscoveredPeer peer)?
    trustDialogPresenter,
    Future<bool?> Function(LanOutgoingPairingConfirmation confirmation)?
    pairingConfirmationPresenter,
    Future<LanDeviceIdentityInfo> Function()? deviceIdentityResolver,
    bool registerWithGet = true,
  }) : _repositoryOverride = repository,
       _unifiedStateOverride = unifiedState,
       _exportAccountPoolOverride = exportAccountPoolForLan,
       _importAccountPoolOverride = importAccountPoolFromLan,
       _registerWithGet = registerWithGet,
       _connector = connector,
       _pairer = pairer,
       _secureRandom = secureRandom ?? Random.secure(),
       _timerScheduler = timerScheduler ?? const RealLanTimerScheduler(),
       _clock = clock ?? DateTime.now,
       _retryDelay = retryDelay,
       _maxRetryDelay = maxRetryDelay,
       _incomingPairingDelay = incomingPairingDelay,
       _trustDialogPresenter = trustDialogPresenter,
       _pairingConfirmationPresenter = pairingConfirmationPresenter,
       _deviceIdentityResolver =
           deviceIdentityResolver ?? resolveLanDeviceIdentity;

  @override
  List<JHLifeCircleBean> get initDependencies => [
    pathService,
    log,
    advancedSetting,
    userSetting,
  ];

  @override
  Future<void> doInitBean() async {
    _repository =
        _repositoryOverride ??
        FileLanTrustRepository(
          directory: pathService.jhLanDir,
          secretStore: EncryptedFileLanSecretStore(
            directory: pathService.jhLanSecretDir,
          ),
        );
    await _repository.init();
    final LanDeviceIdentityInfo identityInfo = await _deviceIdentityResolver();
    localDeviceId = await _repository.ensureLocalDeviceId(
      () =>
          deriveDeviceBoundLanId(
            platform: Platform.operatingSystem,
            hardwareIdentifier: identityInfo.hardwareIdentifier,
          ) ??
          _generateDeviceId(),
    );
    isEnabled = advancedSetting.enableLanSharing.value;
    if (isEnabled) {
      await _loadOrCreateLocalIdentity();
    }
    final String? savedName = await _repository.readLocalDeviceName();
    final String? modelName = identityInfo.deviceModelName?.trim();
    final bool hasCustomSavedName =
        savedName != null && !isGenericLanHostname(savedName);
    if (hasCustomSavedName) {
      localDisplayName = savedName.trim();
    } else if (modelName != null && !isGenericLanHostname(modelName)) {
      localDisplayName = modelName;
      if (savedName != null && isGenericLanHostname(savedName)) {
        await _repository.saveLocalDeviceName(localDisplayName);
      }
    } else {
      localDisplayName = _defaultDisplayName();
    }
    trustedDevices
      ..clear()
      ..addAll(await _repository.loadDevices());
    _endpoints.clear();
    if (_repository case final LanEndpointRepository endpoints) {
      _endpoints.addAll(await endpoints.loadEndpoints());
    }
    if (_registerWithGet) {
      Get.put(this, permanent: true);
    }
    log.info(
      'LAN sharing initialized: deviceId=$localDeviceId '
      'name=$localDisplayName enabled=$isEnabled trusted=${trustedDevices.length}',
    );
  }

  @override
  Future<void> doAfterBeanReady() async {
    _globalDialogReady = true;
    for (final LanIncomingPairingRequest request in incomingPairingRequests) {
      _scheduleIncomingPairingPrompt(request);
    }
  }

  String connectionId(String deviceId) => '$connectionIdPrefix::$deviceId';

  bool hasOutboundSession(String deviceId) => _sessions.containsKey(deviceId);

  /// Registers an already-authenticated bidirectional peer-to-peer WebSocket
  /// session accepted on the server listener so the server side can initiate
  /// requests and stream binary frames back over the **single** socket.
  void registerBidirectionalSession(String deviceId, LanPeerSession session) {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (device == null || _revoking.contains(deviceId)) {
      unawaited(session.close().catchError((Object _) {}));
      return;
    }
    final bool primary = !_sessions.containsKey(deviceId);
    _trackSession(
      deviceId,
      session,
      onLost: () {
        if ((_inboundSessionCounts[deviceId] ?? 0) == 0 &&
            !_connecting.containsKey(deviceId)) {
          _setConnection(
            deviceId,
            const LanConnectionSnapshot(
              LanPeerConnectionState.failed,
              errorMessage: 'LAN_SESSION_CLOSED',
            ),
          );
          _scheduleRetry(deviceId);
        }
      },
    );
    if (!primary) {
      log.debug(
        'LAN bidirectional session already active for $deviceId; keeping existing',
      );
      return;
    }
    _retryTimers.remove(deviceId)?.cancel();
    _retryAttempts.remove(deviceId);
    final DateTime connectedAt = _now;
    final TrustedLanDevice connected = device.copyWith(
      lastSeenAt: connectedAt,
      lastConnectedAt: connectedAt,
    );
    _replaceDevice(connected, notify: false);
    _setConnection(
      deviceId,
      const LanConnectionSnapshot(LanPeerConnectionState.connected),
    );
    update([devicesChangedId, connectionId(deviceId)]);
    unawaited(_repository.updateDevice(connected));
    unawaited(_syncUnifiedStateFrom(deviceId));
    unawaited(rotateTokenIfNeeded(deviceId, session));
  }

  /// Remembers [session] so disconnect and revocation close it. It becomes the
  /// primary session when the device has none.
  void _trackSession(
    String deviceId,
    LanPeerSession session, {
    required void Function() onLost,
    bool outbound = false,
  }) {
    (_deviceSessions[deviceId] ??= <LanPeerSession>{}).add(session);
    // A dialed session is preferred: only the dialing side receives the
    // peer's compute advertisements.
    if (outbound) {
      _sessions[deviceId] = session;
    } else {
      _sessions.putIfAbsent(deviceId, () => session);
    }
    unawaited(
      session.closed.whenComplete(() {
        final Set<LanPeerSession>? tracked = _deviceSessions[deviceId];
        tracked?.remove(session);
        if (tracked != null && tracked.isEmpty) {
          _deviceSessions.remove(deviceId);
        }
        if (!identical(_sessions[deviceId], session)) {
          return;
        }
        _sessions.remove(deviceId);
        _lastSessionAt[deviceId] = _now;
        if (tracked != null && tracked.isNotEmpty) {
          _sessions[deviceId] = tracked.first;
          update([devicesChangedId, connectionId(deviceId)]);
          return;
        }
        onLost();
      }),
    );
  }

  /// Tracks an authenticated peer's accepted socket. Returns the function that
  /// forgets it, or null when the socket must be closed right away.
  void Function()? trackPeerSocket(
    String deviceId,
    Future<void> Function() close,
  ) {
    if (deviceById(deviceId) == null || _revoking.contains(deviceId)) {
      return null;
    }
    (_peerSockets[deviceId] ??= <Future<void> Function()>{}).add(close);
    return () {
      final Set<Future<void> Function()>? sockets = _peerSockets[deviceId];
      sockets?.remove(close);
      if (sockets != null && sockets.isEmpty) {
        _peerSockets.remove(deviceId);
      }
    };
  }

  @visibleForTesting
  int trackedConnectionCount(String deviceId) =>
      (_deviceSessions[deviceId]?.length ?? 0) +
      (_peerSockets[deviceId]?.length ?? 0);

  Future<void> _closeConnections(String deviceId) async {
    final LanPeerSession? primary = _sessions.remove(deviceId);
    final Set<LanPeerSession> sessions = <LanPeerSession>{
      if (primary != null) primary,
      ...?_deviceSessions.remove(deviceId),
    };
    final List<Future<void> Function()> sockets =
        _peerSockets.remove(deviceId)?.toList() ?? const [];
    // Raw sockets first: closing starts at once and an unresponsive peer must
    // not delay it.
    for (final Future<void> Function() close in sockets) {
      unawaited(close().catchError((Object _) {}));
    }
    await Future.wait(<Future<void>>[
      for (final LanPeerSession session in sessions)
        session.close().catchError((Object _) {}),
    ]).timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
  }

  Future<void> ensureOutboundSessionForInboundPeer({
    required String deviceId,
    required String host,
    required int port,
  }) async {
    if (!isEnabled ||
        _connector == null ||
        host.trim().isEmpty ||
        port <= 0 ||
        _sessions.containsKey(deviceId) ||
        _connecting.containsKey(deviceId)) {
      return;
    }
    final TrustedLanDevice? device = deviceById(deviceId);
    if (device == null) {
      return;
    }
    final LanDiscoveredPeer peer = LanDiscoveredPeer(
      deviceId: device.deviceId,
      displayName: device.displayName,
      host: host.trim(),
      port: port,
      protocolVersion: device.protocolVersion,
      identityFingerprint: device.identityFingerprint,
      identityPublicKey: device.identityPublicKey,
    );
    log.info(
      'LAN establishing reverse outbound session to inbound peer: '
      '$deviceId ($host:$port)',
    );
    await handlePeerDiscovered(peer, connectNow: true);
  }

  void registerInboundSession(String deviceId) {
    final TrustedLanDevice? existing = deviceById(deviceId);
    if (existing == null) {
      return;
    }
    _inboundSessionCounts[deviceId] = (_inboundSessionCounts[deviceId] ?? 0) + 1;
    _retryTimers.remove(deviceId)?.cancel();
    _retryAttempts.remove(deviceId);
    final DateTime now = _now;
    _replaceDevice(
      existing.copyWith(lastSeenAt: now, lastConnectedAt: now),
      notify: false,
    );
    _setConnection(
      deviceId,
      const LanConnectionSnapshot(LanPeerConnectionState.connected),
    );
    update([devicesChangedId, connectionId(deviceId)]);
  }

  void unregisterInboundSession(String deviceId) {
    final int current = _inboundSessionCounts[deviceId] ?? 0;
    if (current <= 1) {
      _inboundSessionCounts.remove(deviceId);
    } else {
      _inboundSessionCounts[deviceId] = current - 1;
    }
    if (!_sessions.containsKey(deviceId) &&
        (_inboundSessionCounts[deviceId] ?? 0) == 0 &&
        !_connecting.containsKey(deviceId)) {
      _setConnection(
        deviceId,
        const LanConnectionSnapshot(LanPeerConnectionState.offline),
      );
    }
    update([devicesChangedId, connectionId(deviceId)]);
  }

  LanConnectionSnapshot connectionFor(String deviceId) {
    if (_sessions.containsKey(deviceId) ||
        (_inboundSessionCounts[deviceId] ?? 0) > 0) {
      return const LanConnectionSnapshot(LanPeerConnectionState.connected);
    }
    if (_connecting.containsKey(deviceId)) {
      return const LanConnectionSnapshot(LanPeerConnectionState.connecting);
    }
    return _connectionStates[deviceId] ??
        const LanConnectionSnapshot(LanPeerConnectionState.offline);
  }

  DateTime get _now => _clock().toUtc();

  List<LanDiscoveredPeer> get discoveredPeers {
    final List<LanDiscoveredPeer> peers = _discoveredPeers.values.toList();
    peers.sort((a, b) => a.displayName.compareTo(b.displayName));
    return List.unmodifiable(peers);
  }

  List<LanIncomingPairingRequest> get incomingPairingRequests {
    final requests =
        _incomingPairings.values.map((entry) => entry.request).toList();
    requests.sort((a, b) => a.requestedAt.compareTo(b.requestedAt));
    return List.unmodifiable(requests);
  }

  bool isPairingWith(String deviceId) => _pairingDeviceIds.contains(deviceId);

  TrustedLanDevice? deviceById(String deviceId) {
    for (final TrustedLanDevice device in trustedDevices) {
      if (device.deviceId == deviceId) {
        return device;
      }
    }
    return null;
  }

  bool allowsSync(String deviceId, LanSharePermission permission) {
    final TrustedLanDevice? device = deviceById(deviceId);
    return device != null &&
        (!device.syncSelectionReviewed ||
            device.permissions.contains(permission));
  }

  /// Returns the compute surface only for an already-authenticated session.
  /// The caller still supplies the task hashes and commit gate; permissions
  /// are checked again by the host runtime at request time.
  LanComputeSession? computeSession(String deviceId) {
    if (!allowsSync(deviceId, LanSharePermission.ocrCompute) &&
        !allowsSync(deviceId, LanSharePermission.translationCompute)) {
      return null;
    }
    final LanPeerSession? session = _sessions[deviceId];
    return session is LanComputeSession ? session as LanComputeSession : null;
  }

  /// Returns connected sessions that currently advertise [capability] as
  /// ready, ordered with the user's preferred server first when configured.
  List<
    ({
      String deviceId,
      LanComputeSession session,
      LanComputeArtifactSession? artifacts,
    })
  >
  readyComputeSessions(LanComputeCapability capability) {
    final String preferred = advancedSetting.lanPreferredServerDeviceId.value;
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    final List<
      ({
        String deviceId,
        LanComputeSession session,
        LanComputeArtifactSession? artifacts,
      })
    >
    result = [];
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      if (!allowsSync(
        entry.key,
        capability == LanComputeCapability.ocr
            ? LanSharePermission.ocrCompute
            : LanSharePermission.translationCompute,
      )) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanComputeSession) {
        continue;
      }
      final LanComputeSession compute = session as LanComputeSession;
      final LanComputeCapabilityDescriptor? descriptor = compute
          .computeDescriptor(capability);
      if (descriptor == null || !descriptor.ready) {
        continue;
      }
      result.add((
        deviceId: entry.key,
        session: compute,
        artifacts:
            session is LanComputeArtifactSession
                ? session as LanComputeArtifactSession
                : null,
      ));
    }
    return result;
  }

  Future<bool> pushTranslationResult({
    required String persistentKey,
    required String sourceHash,
    String? targetLanguage,
    required Map<String, dynamic> result,
    String? targetDeviceId,
  }) async {
    final String? preferred =
        targetDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.translationResults)) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanTranslationResultsSession) {
        continue;
      }
      try {
        final bool ok = await (session as LanTranslationResultsSession)
            .pushTranslationResult(
              persistentKey: persistentKey,
              sourceHash: sourceHash,
              targetLanguage: targetLanguage,
              result: result,
            )
            .timeout(peerRequestTimeout, onTimeout: () => false);
        if (ok) {
          return true;
        }
      } on Object catch (error) {
        log.warning('LAN upload translation result failed: $error');
      }
    }
    return false;
  }

  Future<({List<int> bytes, String? mimeType})?> requestUrlImage({
    required String url,
    bool forceRefresh = false,
    String? deviceId,
  }) async {
    final String preferred =
        deviceId?.trim().isNotEmpty == true
            ? deviceId!.trim()
            : advancedSetting.lanPreferredServerDeviceId.value.trim();
    if (_sessions.isEmpty ||
        (preferred.isNotEmpty && !_sessions.containsKey(preferred))) {
      await _waitForRecentSession(preferred);
      await reconnectTrustedDiscoveredPeers();
    }
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      if (!allowsSync(entry.key, LanSharePermission.imageCache) &&
          !allowsSync(entry.key, LanSharePermission.downloads)) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanModelManagementSession) {
        continue;
      }
      try {
        final ({List<int> bytes, String? mimeType})? res = await (session
                as LanModelManagementSession)
            .requestUrlImage(url: url, forceRefresh: forceRefresh)
            .timeout(remoteUrlImageTimeout, onTimeout: () => null);
        if (res != null && res.bytes.isNotEmpty) {
          return res;
        }
      } on Object catch (error) {
        log.warning('LAN fetch_url_image failed for ${entry.key}: $error');
      }
    }
    return null;
  }

  Future<({List<int> bytes, bool embedded})?> requestRemoteInpaintEmbed({
    String? deviceId,
    required Map<String, dynamic> params,
  }) async {
    final String preferred =
        deviceId?.trim().isNotEmpty == true
            ? deviceId!.trim()
            : advancedSetting.lanPreferredServerDeviceId.value.trim();
    if (_sessions.isEmpty ||
        (preferred.isNotEmpty && !_sessions.containsKey(preferred))) {
      await _waitForRecentSession(preferred);
      await reconnectTrustedDiscoveredPeers();
    }
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      final LanPeerSession session = entry.value;
      if (session is! LanModelManagementSession) {
        continue;
      }
      try {
        final ({List<int> bytes, bool embedded})? res = await (session
                as LanModelManagementSession)
            .requestRemoteInpaintEmbed(params)
            .timeout(remoteInpaintTimeout, onTimeout: () => null);
        if (res != null && res.bytes.isNotEmpty) {
          return res;
        }
      } on Object catch (error) {
        log.warning('LAN remote inpaint/embed failed for ${entry.key}: $error');
      }
    }
    return null;
  }

  Future<LanSharedTranslationResult?> requestTranslationResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
    String? sourceDeviceId,
  }) async {
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.translationResults)) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanTranslationResultsSession) {
        continue;
      }
      try {
        final LanTranslationResultsSession translationSession =
            session as LanTranslationResultsSession;
        final LanSharedTranslationResult? result = await translationSession
            .requestTranslationResult(
              sourceHash: sourceHash,
              persistentKey: persistentKey,
              targetLanguage: targetLanguage,
            )
            .timeout(peerRequestTimeout, onTimeout: () => null);
        if (result != null) {
          return result;
        }
      } on Object catch (error) {
        log.warning('LAN translation result request failed: $error');
      }
    }
    return null;
  }

  List<MapEntry<String, LanPeerSession>> _orderedSessionEntries({
    String? explicitDeviceId,
    String? preferredDeviceId,
  }) {
    final String? explicit = explicitDeviceId?.trim();
    if (explicit != null && explicit.isNotEmpty) {
      return _sessions.entries
          .where((MapEntry<String, LanPeerSession> entry) =>
              entry.key == explicit)
          .toList();
    }
    final String? preferred = preferredDeviceId?.trim();
    if (preferred == null || preferred.isEmpty) {
      return _sessions.entries.toList();
    }
    final List<MapEntry<String, LanPeerSession>> ordered =
        <MapEntry<String, LanPeerSession>>[];
    for (final MapEntry<String, LanPeerSession> entry in _sessions.entries) {
      if (entry.key == preferred) {
        ordered.add(entry);
      }
    }
    for (final MapEntry<String, LanPeerSession> entry in _sessions.entries) {
      if (entry.key != preferred) {
        ordered.add(entry);
      }
    }
    return ordered;
  }

  Future<({
    String host,
    int port,
    String path,
    int size,
    Map<String, dynamic> image,
    String? contentType,
    String? token,
    String? certSha256,
    String deviceId,
  })?> requestImageStreamUrl(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
  }) async {
    final List<MapEntry<String, LanPeerSession>> entries =
        _orderedSessionEntries(
          explicitDeviceId: sourceDeviceId,
          preferredDeviceId: advancedSetting.lanPreferredServerDeviceId.value,
        );
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      if (!allowsSync(entry.key, LanSharePermission.imageCache) &&
          !(galleryUrl?.isNotEmpty == true &&
              allowsSync(entry.key, LanSharePermission.downloads))) {
        continue;
      }
      try {
        final result = await entry.value.requestImageStreamUrl(
          imagePageHref,
          galleryUrl: galleryUrl,
          pageIndex: pageIndex,
        );
        if (result != null) {
          return (
            host: result.host,
            port: result.port,
            path: result.path,
            size: result.size,
            image: result.image,
            contentType: result.contentType,
            token: result.token,
            certSha256: result.certSha256,
            deviceId: entry.key,
          );
        }
      } on Object catch (error) {
        log.warning('LAN image stream URL request failed: $error');
      }
    }
    return null;
  }

  Future<LanSharedImage?> requestImageCache(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
  }) async {
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    // A dropping session answers its pending requests with a quiet null. Such
    // a request is repeated on the session that replaces it; a null the peer
    // sent is final. Both sessions of a pair can drop one after the other and
    // take a repeat each, so the repeats are bounded by the time since the
    // first drop, not by their number.
    final Stopwatch sinceDrop = Stopwatch()..start();
    bool firstDrop = true;
    bool dropped = true;
    while (dropped) {
      final Duration left = firstDrop
          ? requestReconnectWait
          : requestReconnectWait - sinceDrop.elapsed;
      if (left <= Duration.zero) {
        break;
      }
      await _waitForRecentSession(preferred, budget: left);
      dropped = false;
      final List<MapEntry<String, LanPeerSession>> entries =
          _orderedSessionEntries(
            explicitDeviceId: sourceDeviceId,
            preferredDeviceId: advancedSetting.lanPreferredServerDeviceId.value,
          );
      for (final MapEntry<String, LanPeerSession> entry in entries) {
        if (!allowsSync(entry.key, LanSharePermission.imageCache) &&
            !(galleryUrl?.isNotEmpty == true &&
                allowsSync(entry.key, LanSharePermission.downloads))) {
          continue;
        }
        try {
          // No fixed outer deadline here: a chunked image transfer can
          // legitimately take long, and the session keeps the request alive
          // while chunks or progress messages keep arriving.
          final LanSharedImage? image = await entry.value.requestImageCache(
            imagePageHref,
            galleryUrl: galleryUrl,
            pageIndex: pageIndex,
          );
          if (image != null) {
            return image;
          }
        } on Object catch (error) {
          log.warning('LAN image cache request failed: $error');
        }
        if (LanRequestOptions.current.cancellation?.isCancelled ?? false) {
          return null;
        }
        dropped = dropped || !identical(_sessions[entry.key], entry.value);
      }
      if (dropped && firstDrop) {
        firstDrop = false;
        sinceDrop.reset();
      }
    }
    return null;
  }

  Future<LanLoginStateSnapshot?> requestLoginState({
    String? sourceDeviceId,
  }) async {
    final List<LanPeerSession> entries = _sessions.entries
        .where((entry) => sourceDeviceId == null || entry.key == sourceDeviceId)
        .where((entry) => allowsSync(entry.key, LanSharePermission.loginState))
        .map((entry) => entry.value)
        .toList(growable: false);
    for (final LanPeerSession session in entries) {
      if (session is! LanUnifiedStateSession) {
        continue;
      }
      try {
        final LanUnifiedStateSession unified =
            session as LanUnifiedStateSession;
        final LanLoginStateSnapshot? snapshot = await unified
            .requestLoginState()
            .timeout(peerRequestTimeout, onTimeout: () => null);
        if (snapshot != null) {
          return snapshot;
        }
      } on Object catch (error) {
        _logSyncWarning('LAN login-state request failed: ${error.runtimeType}');
      }
    }
    return null;
  }

  Future<LanUnifiedStatePayload?> requestApplicationHistory({
    String? sourceDeviceId,
  }) async {
    final List<LanPeerSession> entries = _sessions.entries
        .where((entry) => sourceDeviceId == null || entry.key == sourceDeviceId)
        .where(
          (entry) =>
              allowsSync(entry.key, LanSharePermission.applicationHistory),
        )
        .map((entry) => entry.value)
        .toList(growable: false);
    for (final LanPeerSession session in entries) {
      if (session is! LanUnifiedStateSession) {
        continue;
      }
      try {
        final LanUnifiedStateSession unified =
            session as LanUnifiedStateSession;
        final LanUnifiedStatePayload? payload = await unified
            .requestApplicationHistory()
            .timeout(peerRequestTimeout, onTimeout: () => null);
        if (payload != null) {
          return payload;
        }
      } on Object catch (error) {
        _logSyncWarning('LAN history request failed: ${error.runtimeType}');
      }
    }
    return null;
  }

  Future<LanApplicationSettingsPayload?> requestApplicationSettings({
    String? sourceDeviceId,
  }) async {
    final List<LanPeerSession> entries = _sessions.entries
        .where((entry) => sourceDeviceId == null || entry.key == sourceDeviceId)
        .where(
          (entry) =>
              allowsSync(entry.key, LanSharePermission.applicationSettings),
        )
        .map((entry) => entry.value)
        .toList(growable: false);
    for (final LanPeerSession session in entries) {
      if (session is! LanApplicationSettingsSession) {
        continue;
      }
      try {
        final LanApplicationSettingsSession settingsSession =
            session as LanApplicationSettingsSession;
        final LanApplicationSettingsPayload? payload = await settingsSession
            .requestApplicationSettings()
            .timeout(peerRequestTimeout, onTimeout: () => null);
        if (payload != null) {
          return payload;
        }
      } on Object catch (error) {
        _logSyncWarning(
          'LAN application-settings request failed: ${error.runtimeType}',
        );
      }
    }
    return null;
  }

  /// Exports local account pool entries for authenticated LAN sync.
  /// Never logs cookies or secrets.
  Future<List<Map<String, dynamic>>> exportAccountPoolForLan() async {
    final override = _exportAccountPoolOverride;
    if (override != null) {
      return override();
    }
    return accountPoolService.exportPoolForLan();
  }

  /// Imports account pool entries received over an authenticated LAN channel.
  /// Never logs cookies or secrets.
  Future<int> importAccountPoolFromLan(
    List<Map<String, dynamic>> entries,
  ) async {
    final override = _importAccountPoolOverride;
    if (override != null) {
      return override(entries);
    }
    return accountPoolService.importPoolFromLan(entries);
  }

  Future<List<Map<String, dynamic>>?> requestAccountPool({
    String? sourceDeviceId,
  }) async {
    final List<LanPeerSession> entries = _sessions.entries
        .where((entry) => sourceDeviceId == null || entry.key == sourceDeviceId)
        .where(
          (entry) => allowsSync(entry.key, LanSharePermission.syncAccountPool),
        )
        .map((entry) => entry.value)
        .toList(growable: false);
    for (final LanPeerSession session in entries) {
      if (session is! LanAccountPoolSession) {
        continue;
      }
      try {
        final LanAccountPoolSession poolSession =
            session as LanAccountPoolSession;
        final List<Map<String, dynamic>>? poolEntries = await poolSession
            .requestAccountPool()
            .timeout(peerRequestTimeout, onTimeout: () => null);
        if (poolEntries != null) {
          return poolEntries;
        }
      } on Object catch (error) {
        _logSyncWarning('LAN account-pool request failed: ${error.runtimeType}');
      }
    }
    return null;
  }

  Future<bool> pushAccountPoolToPeer(
    String deviceId,
    List<Map<String, dynamic>> entries,
  ) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanAccountPoolSession) {
      return false;
    }
    try {
      final LanAccountPoolSession poolSession =
          session as LanAccountPoolSession;
      return await poolSession
          .pushAccountPool(entries)
          .timeout(peerRequestTimeout, onTimeout: () => false);
    } on Object catch (error) {
      _logSyncWarning('LAN account-pool push failed: ${error.runtimeType}');
      return false;
    }
  }

  /// Merges the downloaded-gallery lists from every connected trusted peer.
  /// A peer only appears here if it granted us the `downloads` permission.
  Future<List<LanSharedGallerySummary>> listDownloadedGalleries({
    String? sourceDeviceId,
  }) async {
    final List<LanSharedGallerySummary> result = [];
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    await _waitForRecentSession(preferred);
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.downloads)) {
        continue;
      }
      try {
        String? cursor;
        String? revision;
        do {
          final LanSharedGalleryPage page = await entry.value
              .listDownloadedGalleriesPage(
                cursor: cursor,
                limit: 100,
                knownRevision: revision,
              )
              .timeout(metadataRequestTimeout);
          revision = page.revision;
          result.addAll(
            page.galleries.map(
              (gallery) => gallery.copyWith(deviceId: entry.key),
            ),
          );
          cursor = page.nextCursor;
        } while (cursor != null);
      } on Object catch (error) {
        log.warning('LAN gallery list request failed: $error');
      }
    }
    return result;
  }

  /// Merges the cached-only gallery summaries from every connected trusted peer
  /// that granted us the `imageCache` permission.
  Future<List<LanSharedGallerySummary>> listCachedGalleries({
    String? sourceDeviceId,
  }) async {
    final List<LanSharedGallerySummary> result = [];
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    await _waitForRecentSession(preferred);
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.imageCache)) {
        continue;
      }
      try {
        String? cursor;
        String? revision;
        do {
          final LanSharedGalleryPage page = await entry.value
              .listCachedGalleriesPage(
                cursor: cursor,
                limit: 100,
                knownRevision: revision,
              )
              .timeout(metadataRequestTimeout);
          revision = page.revision;
          result.addAll(
            page.galleries.map(
              (gallery) => gallery.copyWith(deviceId: entry.key),
            ),
          );
          cursor = page.nextCursor;
        } while (cursor != null);
      } on Object catch (error) {
        log.warning('LAN cached gallery list request failed: $error');
      }
    }
    return result;
  }

  /// Queries a specific peer for the cached image page list of [gid].
  Future<List<LanCachedGalleryPageInfo>> fetchCachedGalleryPages({
    required String sourceDeviceId,
    required int gid,
  }) async {
    await _waitForRecentSession(sourceDeviceId);
    final LanPeerSession? session = _sessions[sourceDeviceId];
    if (session == null ||
        !allowsSync(sourceDeviceId, LanSharePermission.imageCache)) {
      return const [];
    }
    try {
      return await session
          .fetchCachedGalleryPages(gid)
          .timeout(metadataRequestTimeout);
    } on Object catch (error) {
      log.warning('LAN cached gallery pages request failed: $error');
      return const [];
    }
  }

  Future<LanGalleryManifest?> fetchGalleryManifest({
    required String galleryUrl,
    String? sourceDeviceId,
  }) async {
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    await _waitForRecentSession(preferred);
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.downloads)) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanGalleryManifestSession) {
        continue;
      }
      final LanGalleryManifestSession manifestSession =
          session as LanGalleryManifestSession;
      try {
        final LanGalleryManifest? manifest = await manifestSession
            .fetchGalleryManifest(galleryUrl)
            .timeout(metadataRequestTimeout);
        if (manifest != null) {
          return manifest;
        }
      } on Object catch (error) {
        log.warning('LAN gallery manifest request failed: $error');
      }
    }
    return null;
  }

  /// A preview of one page from [sourceDeviceId]'s downloaded copy, or null.
  Future<List<int>?> requestPageThumbnail({
    required String galleryUrl,
    required int pageIndex,
    required String sourceDeviceId,
  }) async {
    final LanPeerSession? session = _sessions[sourceDeviceId];
    if (session is! LanPageThumbnailSession ||
        !allowsSync(sourceDeviceId, LanSharePermission.downloads)) {
      return null;
    }
    return (session as LanPageThumbnailSession).requestPageThumbnail(
      galleryUrl,
      pageIndex,
    );
  }

  /// Asks a specific trusted peer to download a gallery on this device (LAN
  /// remote download). Returns whether the host accepted the request.
  Future<bool> requestDownloadGallery(
    String deviceId,
    LanRemoteDownloadRequest request,
  ) async {
    if (!allowsSync(deviceId, LanSharePermission.downloads)) {
      return false;
    }
    final LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      log.warning('LAN remote download request: no session for $deviceId');
      return false;
    }
    try {
      final bool accepted = await session.requestDownloadGallery(request);
      log.info(
        'LAN remote download ${accepted ? 'accepted' : 'rejected'} '
        'by $deviceId: gid ${request.gid}',
      );
      return accepted;
    } on Object catch (error) {
      log.warning('LAN remote download request failed for $deviceId: $error');
      return false;
    }
  }

  /// Whether [deviceId] holds a complete copy of a gallery with [pageCount]
  /// pages, in original quality when [original]. False when in doubt.
  Future<bool> peerHasCompleteGallery(
    String deviceId, {
    required int gid,
    required int pageCount,
    required bool original,
  }) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanGalleryStatusSession || pageCount <= 0) {
      return false;
    }
    try {
      final ({int verifiedPages, bool original})? status =
          await (session as LanGalleryStatusSession)
              .requestGalleryDownloadStatus(gid);
      return status != null &&
          status.verifiedPages == pageCount &&
          (status.original || !original);
    } on Object catch (error) {
      log.warning('LAN gallery status failed for $deviceId: $error');
      return false;
    }
  }

  Future<List<Map<String, dynamic>>?> listRemoteModels(String deviceId) async {
    LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      await reconnectTrustedDiscoveredPeers();
      session = _sessions[deviceId];
    }
    if (session is! LanModelManagementSession) {
      return null;
    }
    try {
      return await (session as LanModelManagementSession)
          .listRemoteModels()
          .timeout(modelRequestTimeout, onTimeout: () => null);
    } on Object catch (error) {
      log.warning('LAN list remote models failed for $deviceId: $error');
      return null;
    }
  }

  Future<bool> requestRemoteModelSelect(
    String deviceId, {
    required String id,
    required String area,
  }) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanModelManagementSession) {
      return false;
    }
    try {
      return await (session as LanModelManagementSession)
          .requestSelectModel(id: id, area: area)
          .timeout(modelRequestTimeout, onTimeout: () => false);
    } on Object catch (error) {
      log.warning('LAN remote model select failed for $deviceId: $error');
      return false;
    }
  }

  Future<List<int>?> requestRemoteTts({
    String? deviceId,
    required Map<String, dynamic> params,
  }) async {
    final String preferred =
        deviceId?.trim().isNotEmpty == true
            ? deviceId!.trim()
            : advancedSetting.lanPreferredServerDeviceId.value.trim();
    if (_sessions.isEmpty ||
        (preferred.isNotEmpty && !_sessions.containsKey(preferred))) {
      await _waitForRecentSession(preferred);
      await reconnectTrustedDiscoveredPeers();
    }
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      final LanPeerSession session = entry.value;
      if (session is! LanModelManagementSession) {
        continue;
      }
      try {
        final List<int>? audio = await (session as LanModelManagementSession)
            .requestRemoteTts(params)
            .timeout(remoteTtsTimeout, onTimeout: () => null);
        if (audio != null && audio.isNotEmpty) {
          return audio;
        }
      } on Object catch (error) {
        log.warning('LAN remote TTS failed for ${entry.key}: $error');
      }
    }
    return null;
  }

  /// Uploads recent local log files to a connected trusted LAN peer (preferring
  /// [deviceId] or the preferred LAN server) so desktop agents can inspect them.
  Future<int> uploadLogsToPeer({
    String? deviceId,
    required List<Map<String, String>> files,
  }) async {
    if (files.isEmpty) {
      return 0;
    }
    final String preferred =
        deviceId?.trim().isNotEmpty == true
            ? deviceId!.trim()
            : advancedSetting.lanPreferredServerDeviceId.value.trim();
    if (_sessions.isEmpty ||
        (preferred.isNotEmpty && !_sessions.containsKey(preferred))) {
      await _waitForRecentSession(preferred);
      await reconnectTrustedDiscoveredPeers();
    }
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      try {
        final bool ok = await entry.value.uploadLogs(
          files: files,
          deviceName: localDisplayName,
        );
        if (ok) {
          log.info(
            'LAN uploaded ${files.length} log file(s) to ${entry.key}',
          );
          return files.length;
        }
      } on Object catch (error) {
        log.warning('LAN log upload failed for ${entry.key}: $error');
      }
    }
    return 0;
  }

  Future<List<int>?> requestRemoteSuperResolve({
    String? deviceId,
    required Map<String, dynamic> params,
  }) async {
    final String preferred =
        deviceId?.trim().isNotEmpty == true
            ? deviceId!.trim()
            : advancedSetting.lanPreferredServerDeviceId.value.trim();
    if (_sessions.isEmpty ||
        (preferred.isNotEmpty && !_sessions.containsKey(preferred))) {
      await _waitForRecentSession(preferred);
      await reconnectTrustedDiscoveredPeers();
    }
    final List<MapEntry<String, LanPeerSession>> entries =
        _sessions.entries.toList();
    if (preferred.isNotEmpty) {
      entries.sort((a, b) {
        if (a.key == preferred && b.key != preferred) return -1;
        if (b.key == preferred && a.key != preferred) return 1;
        return 0;
      });
    }
    for (final MapEntry<String, LanPeerSession> entry in entries) {
      final LanPeerSession session = entry.value;
      if (session is! LanModelManagementSession) {
        continue;
      }
      try {
        final List<int>? imageBytes = await (session
                as LanModelManagementSession)
            .requestRemoteSuperResolve(params)
            .timeout(remoteSuperResolveTimeout, onTimeout: () => null);
        if (imageBytes != null && imageBytes.isNotEmpty) {
          return imageBytes;
        }
      } on Object catch (error) {
        log.warning(
          'LAN remote super-resolution failed for ${entry.key}: $error',
        );
      }
    }
    return null;
  }

  Future<bool> requestRemoteModelDownload(
    String deviceId, {
    required String id,
    required String area,
  }) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanModelManagementSession) {
      return false;
    }
    try {
      return await (session as LanModelManagementSession)
          .requestDownloadModel(id: id, area: area)
          .timeout(peerRequestTimeout, onTimeout: () => false);
    } on Object catch (error) {
      log.warning('LAN remote model download failed for $deviceId: $error');
      return false;
    }
  }

  Future<bool> requestRemoteModelDelete(
    String deviceId, {
    required String id,
    String? area,
  }) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanModelManagementSession) {
      return false;
    }
    try {
      return await (session as LanModelManagementSession)
          .requestDeleteModel(id: id, area: area)
          .timeout(peerRequestTimeout, onTimeout: () => false);
    } on Object catch (error) {
      log.warning('LAN remote model delete failed for $deviceId: $error');
      return false;
    }
  }

  /// Selects an authenticated peer for a content offload. Discovery alone
  /// does not establish a usable session.
  TrustedLanDevice? connectedOffloadPeer({
    Set<LanSharePermission> permissions = const {
      LanSharePermission.downloads,
      LanSharePermission.imageCache,
    },
    String? targetDeviceId,
    bool requiresIndexedCache = false,
  }) {
    if (!isEnabled) {
      return null;
    }
    final String preferred = advancedSetting.lanPreferredServerDeviceId.value;
    final String? target =
        targetDeviceId ?? (preferred.isEmpty ? null : preferred);
    for (final device in trustedDevices) {
      final session = _sessions[device.deviceId];
      if ((target == null || device.deviceId == target) &&
          session != null &&
          connectionFor(device.deviceId).state ==
              LanPeerConnectionState.connected &&
          (!requiresIndexedCache || session is LanIndexedCacheSession) &&
          permissions.any(
            (permission) => allowsSync(device.deviceId, permission),
          )) {
        return device;
      }
    }
    return null;
  }

  /// Whether any trusted device currently has a live session (used to gate
  /// LAN-only actions such as moving the cache to the server).
  bool get hasConnectedDevice => trustedDevices.any(
    (TrustedLanDevice device) =>
        connectionFor(device.deviceId).state ==
        LanPeerConnectionState.connected,
  );

  /// Records whether [deviceId] is running Lite Edition (from signed hello
  /// handshake or mDNS discovery).
  void recordPeerEdition(String deviceId, {required bool isLiteEdition}) {
    final bool previous = _peerLiteEditions[deviceId] ?? false;
    _peerLiteEditions[deviceId] = isLiteEdition;
    final TrustedLanDevice? existing = deviceById(deviceId);
    if (existing != null && existing.isLiteEdition != isLiteEdition) {
      final TrustedLanDevice updated = existing.copyWith(
        isLiteEdition: isLiteEdition,
      );
      _replaceDevice(updated);
      unawaited(_repository.updateDevice(updated));
    } else if (previous != isLiteEdition) {
      update([devicesChangedId, discoveredDevicesChangedId]);
    }
  }

  /// Whether [deviceId] is known to be running Lite Edition.
  bool isPeerLite(String deviceId) =>
      _peerLiteEditions[deviceId] ??
      _discoveredPeers[deviceId]?.isLiteEdition ??
      deviceById(deviceId)?.isLiteEdition ??
      false;

  /// Whether any currently connected trusted peer is running Lite Edition.
  bool get hasConnectedLitePeer => trustedDevices.any(
    (TrustedLanDevice device) =>
        connectionFor(device.deviceId).state ==
            LanPeerConnectionState.connected &&
        isPeerLite(device.deviceId),
  );

  /// Whether LAN AI feature options must be disabled because either this
  /// device or [deviceId] is running Lite Edition.
  bool isAiFeatureDisabledForPeer(String? deviceId) =>
      isLiteEdition || (deviceId != null && isPeerLite(deviceId));

  /// Pushes one cache file to the preferred server (or any connected peer).
  /// Returns whether at least one host stored it.
  Future<bool> pushCacheFileToServer(String key, List<int> bytes) async {
    final String? preferred = advancedSetting.lanPreferredServerDeviceId.value;
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.imageCache)) {
        continue;
      }
      try {
        final bool ok = await entry.value.pushCacheFile(key, bytes);
        if (ok) {
          return true;
        }
      } on Object catch (error) {
        log.warning('LAN push cache failed for ${entry.key}: $error');
      }
    }
    return false;
  }

  /// Pushes a cache file and the page-to-image metadata required for the host
  /// to serve it later. Peers without the indexed-upload capability are
  /// skipped instead of reporting a successful but unreadable migration.
  Future<bool> pushIndexedCacheFileToServer({
    required String key,
    required List<int> bytes,
    required String imagePageHref,
    required Map<String, dynamic> image,
    String? sourceDeviceId,
  }) async {
    final String? preferred =
        sourceDeviceId ?? advancedSetting.lanPreferredServerDeviceId.value;
    final Iterable<MapEntry<String, LanPeerSession>> entries =
        preferred == null || preferred.isEmpty
            ? _sessions.entries
            : _sessions.entries.where((entry) => entry.key == preferred);
    for (final MapEntry<String, LanPeerSession> entry in entries.toList()) {
      if (!allowsSync(entry.key, LanSharePermission.imageCache)) {
        continue;
      }
      final LanPeerSession session = entry.value;
      if (session is! LanIndexedCacheSession) {
        continue;
      }
      try {
        final bool ok = await (session as LanIndexedCacheSession)
            .pushIndexedCacheFile(
              key: key,
              bytes: bytes,
              imagePageHref: imagePageHref,
              image: image,
            );
        if (ok) {
          return true;
        }
      } on Object catch (error) {
        log.warning('LAN indexed cache push failed for ${entry.key}: $error');
      }
    }
    return false;
  }

  void attachConnector(LanPeerConnector connector) {
    _connector = connector;
  }

  void attachPairer(LanPeerPairer pairer) {
    _pairer = pairer;
  }

  void attachBroadcaster(LanPeerBroadcaster broadcaster) {
    _broadcaster = broadcaster;
  }

  Future<void> close() async {
    isEnabled = false;
    await _teardownActiveState();
  }

  Future<void> _teardownActiveState() async {
    await _discoverySubscription?.cancel();
    _discoverySubscription = null;
    _disconnectRequested.addAll(_connecting.keys);
    for (final LanScheduledTask timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _retryAttempts.clear();
    await Future.wait(<String>{
      ..._sessions.keys,
      ..._deviceSessions.keys,
      ..._peerSockets.keys,
    }.map(disconnect));
    for (final ({LanOutgoingPairingConfirmation confirmation, Completer<bool> completer}) entry
        in _outgoingConfirmations.values.toList()) {
      if (!entry.completer.isCompleted) {
        entry.completer.complete(false);
      }
    }
    _discoveredPeers.clear();
    _discoveredAt.clear();
    _lostPeerIds.clear();
    _autoPairCooldown.clear();
    _promptedDeviceIds.clear();
    for (final _PendingIncomingPairing pending in _incomingPairings.values) {
      if (!pending.completer.isCompleted) {
        pending.completer.complete(null);
      }
    }
    for (final LanScheduledTask timer in _incomingPairingTimers.values) {
      timer.cancel();
    }
    _incomingPairingTimers.clear();
    _incomingPairings.clear();
    _promptingIncomingPairingDeviceIds.clear();
  }

  Future<void> setEnabled(bool value) async {
    if (isEnabled == value) {
      return;
    }
    if (value) {
      await _loadOrCreateLocalIdentity();
      sentBytes = 0;
      receivedBytes = 0;
      _sentBytesByDevice.clear();
      _receivedBytesByDevice.clear();
      _sendRates.clear();
      _receiveRates.clear();
      isEnabled = true;
    } else {
      isEnabled = false;
      await _teardownActiveState();
    }
    update([
      identityChangedId,
      trafficChangedId,
      discoveredDevicesChangedId,
      incomingPairingsChangedId,
    ]);
  }

  /// Throttle for the traffic tile: byte counters are updated on every network
  /// chunk, but the tile must not rebuild hundreds of times per second while a
  /// transfer is active. One coalesced update at most every 500 ms keeps the
  /// settings page smooth during heavy sharing.
  Timer? _trafficUpdateTimer;

  void recordTrafficSent(int bytes, {String? deviceId}) {
    if (bytes <= 0) {
      return;
    }
    sentBytes += bytes;
    if (deviceId != null && deviceId.isNotEmpty) {
      _sentBytesByDevice[deviceId] = (_sentBytesByDevice[deviceId] ?? 0) + bytes;
      (_sendRates[deviceId] ??= LanTransferRate()).add(bytes);
    }
    _scheduleTrafficUpdate();
  }

  void recordTrafficReceived(int bytes, {String? deviceId}) {
    if (bytes <= 0) {
      return;
    }
    receivedBytes += bytes;
    if (deviceId != null && deviceId.isNotEmpty) {
      _receivedBytesByDevice[deviceId] =
          (_receivedBytesByDevice[deviceId] ?? 0) + bytes;
      (_receiveRates[deviceId] ??= LanTransferRate()).add(bytes);
    }
    _scheduleTrafficUpdate();
  }

  void _scheduleTrafficUpdate() {
    _trafficUpdateTimer ??= Timer(const Duration(milliseconds: 500), () {
      _trafficUpdateTimer = null;
      update([trafficChangedId]);
    });
  }

  Future<void> observeDiscovery(Stream<LanDiscoveredPeer> peers) async {
    await _discoverySubscription?.cancel();
    if (!isEnabled) {
      return;
    }
    _discoverySubscription = peers.listen(
      (peer) => unawaited(handlePeerDiscovered(peer)),
      onError: (Object error, StackTrace stack) {
        log.warning('LAN discovery stream failed: $error');
        log.trace(stack);
      },
    );
  }

  Future<LanPairingAcceptance> completePairing({
    required LanDiscoveredPeer peer,
    required String remoteAccessToken,
    required Set<LanSharePermission> permissions,
    bool autoConnect = true,
    bool syncSelectionReviewed = false,
    String? localInboundAccessToken,
    bool secure = false,
  }) async {
    if (!isEnabled) {
      throw StateError('LAN sharing is disabled');
    }
    await _loadOrCreateLocalIdentity();
    _validatePeer(peer);
    final DateTime now = _now;
    final String inboundToken =
        localInboundAccessToken ?? _generateAccessToken();
    final TrustedLanDevice device = TrustedLanDevice(
      deviceId: peer.deviceId,
      displayName:
          peer.displayName.trim().isEmpty
              ? peer.deviceId
              : peer.displayName.trim(),
      identityPublicKey: peer.identityPublicKey,
      identityFingerprint: peer.identityFingerprint.toLowerCase(),
      permissions: Set.unmodifiable(permissions),
      autoConnect: autoConnect,
      syncSelectionReviewed: syncSelectionReviewed,
      pairedAt: now,
      lastSeenAt: now,
      protocolVersion: peer.protocolVersion,
      securePairing: secure || peerSupportsSecurePairing(peer),
      tokenProtected: secure,
    );
    await _repository.saveDevice(
      device,
      remoteAccessToken: remoteAccessToken,
      inboundAccessToken: inboundToken,
    );
    _replaceDevice(device);
    log.info(
      'LAN paired with ${peer.deviceId}: permissions='
      '${permissions.map((p) => p.name).join(',')} '
      'autoConnect=$autoConnect',
    );
    return LanPairingAcceptance(
      localDeviceId: localDeviceId,
      localIdentityPublicKey: localIdentityPublicKey,
      localIdentityFingerprint: localIdentityFingerprint,
      accessTokenForRemote: inboundToken,
    );
  }

  Future<LanPairingAcceptance> trustDiscoveredDevice({
    required String deviceId,
    required Set<LanSharePermission> permissions,
    bool autoConnect = true,
    bool syncSelectionReviewed = false,
  }) async {
    if (!isEnabled) {
      throw StateError('LAN sharing is disabled');
    }
    final LanDiscoveredPeer? peer = _discoveredPeers[deviceId];
    if (peer == null) {
      throw StateError('LAN device is no longer available');
    }
    final LanPeerPairer? pairer = _pairer;
    if (pairer == null) {
      throw StateError('LAN pairing transport is unavailable');
    }
    if (!_pairingDeviceIds.add(deviceId)) {
      throw StateError('LAN pairing is already in progress');
    }
    _declinedAutoPairDeviceIds.remove(deviceId);
    update([discoveredDevicesChangedId]);
    try {
      await _loadOrCreateLocalIdentity();
      final LanPairingExchange exchange = await pairer.requestPairing(
        peer: peer,
        localDeviceId: localDeviceId,
        localIdentityPublicKey: localIdentityPublicKey,
        localIdentityFingerprint: localIdentityFingerprint,
      );
      final LanPairingAcceptance acceptance = await completePairing(
        peer: peer,
        remoteAccessToken: exchange.remoteAccessToken,
        permissions: permissions,
        autoConnect: autoConnect,
        syncSelectionReviewed: syncSelectionReviewed,
        localInboundAccessToken: exchange.localInboundAccessToken,
        secure: exchange.secure,
      );
      _discoveredPeers.remove(deviceId);
      _discoveredAt.remove(deviceId);
      if (autoConnect && _connector != null) {
        await handlePeerDiscovered(peer);
      }
      return acceptance;
    } finally {
      _pairingDeviceIds.remove(deviceId);
      update([discoveredDevicesChangedId]);
    }
  }

  /// Whether [peer] is known to support secure pairing, which forbids the
  /// plaintext path for it.
  bool peerSupportsSecurePairing(LanDiscoveredPeer peer) =>
      peer.capabilities.contains(LanSecurePairing.capability) ||
      (_discoveredPeers[peer.deviceId]?.capabilities.contains(
            LanSecurePairing.capability,
          ) ??
          false) ||
      _securePairingFingerprints.contains(peer.identityFingerprint) ||
      (deviceById(peer.deviceId)?.securePairing ?? false) ||
      trustedDevices.any(
        (TrustedLanDevice device) =>
            device.securePairing &&
            device.identityFingerprint == peer.identityFingerprint,
      );

  LanIncomingPairingRequest? incomingPairingFor(String deviceId) =>
      _incomingPairings[deviceId]?.request;

  /// Queues an incoming pairing for the user's decision. Nothing is ever
  /// approved automatically, not even in active-broadcast mode.
  Future<LanPairingAcceptance?> requestIncomingPairingApproval({
    required LanDiscoveredPeer peer,
    String? remoteAccessToken,
    Future<String?>? deferredRemoteAccessToken,
    String? verificationCode,
    bool legacy = false,
  }) async {
    if (!isEnabled) {
      return null;
    }
    _validatePeer(peer);
    if (deferredRemoteAccessToken == null &&
        !_isValidAccessToken(remoteAccessToken ?? '')) {
      throw const FormatException('Invalid LAN access token');
    }
    final String requestId = _randomBase64Url(18);
    final Completer<LanPairingAcceptance?> completer = Completer();
    final LanIncomingPairingRequest request = LanIncomingPairingRequest(
      requestId: requestId,
      peer: peer,
      requestedAt: _now,
      verificationCode: verificationCode,
      legacy: legacy,
    );
    final _PendingIncomingPairing? previous = _incomingPairings.remove(
      peer.deviceId,
    );
    _incomingPairingTimers.remove(peer.deviceId)?.cancel();
    if (previous != null && !previous.completer.isCompleted) {
      previous.completer.complete(null);
    }
    while (_incomingPairings.length >= 16) {
      final _PendingIncomingPairing oldest = _incomingPairings.values.reduce(
        (a, b) => a.request.requestedAt.isBefore(b.request.requestedAt) ? a : b,
      );
      _incomingPairings.remove(oldest.request.peer.deviceId);
      _incomingPairingTimers.remove(oldest.request.peer.deviceId)?.cancel();
      if (!oldest.completer.isCompleted) {
        oldest.completer.complete(null);
      }
    }
    _incomingPairings[peer.deviceId] = _PendingIncomingPairing(
      request: request,
      remoteAccessToken:
          deferredRemoteAccessToken ?? Future<String?>.value(remoteAccessToken),
      completer: completer,
    );
    _incomingPairingTimers[peer.deviceId]?.cancel();
    _incomingPairingTimers[peer
        .deviceId] = _timerScheduler.schedule(_incomingPairingDelay, () {
      final _PendingIncomingPairing? current = _incomingPairings[peer.deviceId];
      if (!identical(current?.completer, completer)) {
        return;
      }
      _incomingPairings.remove(peer.deviceId);
      _incomingPairingTimers.remove(peer.deviceId);
      if (!completer.isCompleted) {
        completer.complete(null);
      }
      update([incomingPairingsChangedId]);
    });
    update([incomingPairingsChangedId]);
    _scheduleIncomingPairingPrompt(request);
    // The initiator gave up: drop the request.
    unawaited(
      deferredRemoteAccessToken?.then((String? token) {
        if (token == null && !completer.isCompleted) {
          completer.complete(null);
        }
      }),
    );
    try {
      return await completer.future;
    } finally {
      // A replaced request must not cancel its successor's timer.
      if (identical(_incomingPairings[peer.deviceId]?.completer, completer)) {
        _incomingPairingTimers.remove(peer.deviceId)?.cancel();
        _incomingPairings.remove(peer.deviceId);
        update([incomingPairingsChangedId]);
      }
    }
  }

  /// Approves the pending request. [requestId] binds the approval to the code
  /// the user actually saw; a legacy peer additionally needs
  /// [acceptInsecureLegacy].
  Future<void> acceptIncomingPairing({
    required String deviceId,
    required Set<LanSharePermission> permissions,
    bool autoConnect = true,
    bool syncSelectionReviewed = false,
    String? requestId,
    bool acceptInsecureLegacy = false,
  }) async {
    final _PendingIncomingPairing? pending = _incomingPairings[deviceId];
    if (pending == null || pending.completer.isCompleted || pending.accepting) {
      return;
    }
    if (requestId != null && pending.request.requestId != requestId) {
      throw StateError('LAN pairing request was replaced');
    }
    if (pending.request.legacy && !acceptInsecureLegacy) {
      throw StateError('LAN legacy pairing needs explicit confirmation');
    }
    pending.accepting = true;
    try {
      final String? token = await Future.any<String?>(<Future<String?>>[
        pending.remoteAccessToken,
        pending.completer.future.then((_) => null),
      ]);
      if (token == null || pending.completer.isCompleted) {
        throw const LanPairingRejectedException();
      }
      final LanPairingAcceptance acceptance = await completePairing(
        peer: pending.request.peer,
        remoteAccessToken: token,
        permissions: permissions,
        autoConnect: autoConnect,
        syncSelectionReviewed: syncSelectionReviewed,
        secure: !pending.request.legacy &&
            pending.request.verificationCode != null,
      );
      pending.completer.complete(acceptance);
      if (autoConnect && _connector != null) {
        unawaited(handlePeerDiscovered(pending.request.peer));
      }
    } on Object catch (error, stack) {
      if (!pending.completer.isCompleted) {
        pending.completer.complete(null);
      }
      Error.throwWithStackTrace(error, stack);
    }
  }

  void declineIncomingPairing(String deviceId, {String? requestId}) {
    if (requestId != null &&
        _incomingPairings[deviceId]?.request.requestId != requestId) {
      return;
    }
    final _PendingIncomingPairing? pending = _incomingPairings.remove(deviceId);
    _incomingPairingTimers.remove(deviceId)?.cancel();
    if (pending != null && !pending.completer.isCompleted) {
      pending.completer.complete(null);
    }
    update([incomingPairingsChangedId]);
  }

  bool hasOutgoingConfirmationFor(String deviceId) => _outgoingConfirmations
      .values
      .any((entry) => entry.confirmation.peer.deviceId == deviceId);

  List<LanOutgoingPairingConfirmation> get outgoingPairingConfirmations =>
      List<LanOutgoingPairingConfirmation>.unmodifiable(
        _outgoingConfirmations.values.map((entry) => entry.confirmation),
      );

  /// Blocks until this device's user confirms the code (or the legacy warning),
  /// through the dialog or [respondOutgoingPairing].
  Future<bool> confirmOutgoingPairing({
    required LanDiscoveredPeer peer,
    required String? verificationCode,
    required bool legacy,
  }) async {
    if (!isEnabled) {
      return false;
    }
    final LanOutgoingPairingConfirmation confirmation =
        LanOutgoingPairingConfirmation(
          requestId: _randomBase64Url(18),
          peer: peer,
          verificationCode: verificationCode,
          legacy: legacy,
        );
    final Completer<bool> completer = Completer<bool>();
    _outgoingConfirmations[confirmation.requestId] = (
      confirmation: confirmation,
      completer: completer,
    );
    final LanScheduledTask timeout = _timerScheduler.schedule(
      _incomingPairingDelay,
      () => respondOutgoingPairing(confirmation.requestId, false),
    );
    update([incomingPairingsChangedId]);
    unawaited(
      Future<bool?>.sync(
        () => (_pairingConfirmationPresenter ?? showLanPairingCodeDialog)(
          confirmation,
        ),
      ).then<void>(
        (bool? confirmed) {
          // Null means no dialog answer; the request stays open for the bridge.
          if (confirmed != null) {
            respondOutgoingPairing(confirmation.requestId, confirmed);
          }
        },
        onError: (Object _) {},
      ),
    );
    try {
      return await completer.future;
    } finally {
      timeout.cancel();
      _outgoingConfirmations.remove(confirmation.requestId);
      update([incomingPairingsChangedId]);
    }
  }

  /// Returns false when [requestId] is not an open outgoing confirmation.
  bool respondOutgoingPairing(String requestId, bool confirmed) {
    final Completer<bool>? completer =
        _outgoingConfirmations[requestId]?.completer;
    if (completer == null || completer.isCompleted) {
      return false;
    }
    completer.complete(confirmed);
    return true;
  }

  /// Answers a peer's `rotate_token`: the old token stays valid until commit.
  Future<String?> issueRotatedToken(String deviceId) async {
    final LanTrustRepository repository = _repository;
    if (repository is! LanTokenRotationRepository ||
        deviceById(deviceId) == null) {
      return null;
    }
    return (repository as LanTokenRotationRepository).beginInboundRotation(
      deviceId,
      _generateAccessToken,
    );
  }

  Future<bool> commitRotatedToken(String deviceId, String tokenHash) async {
    final LanTrustRepository repository = _repository;
    if (repository is! LanTokenRotationRepository) {
      return false;
    }
    final LanTokenRotationRepository rotation =
        repository as LanTokenRotationRepository;
    final String? pending = await rotation.pendingInboundToken(deviceId);
    if (pending == null ||
        !_constantTimeEquals(accessTokenHash(pending), tokenHash)) {
      return false;
    }
    return rotation.promoteInboundToken(deviceId, pending);
  }

  static String accessTokenHash(String token) =>
      sha256.convert(utf8.encode(token)).toString();

  /// Replaces a token that once crossed the network in plaintext. Safe to run
  /// again after any interruption.
  Future<void> rotateTokenIfNeeded(
    String deviceId,
    LanPeerSession session,
  ) async {
    final LanTrustRepository repository = _repository;
    if (repository is! LanTokenRotationRepository ||
        session is! LanTokenRotationSession ||
        !(session as LanTokenRotationSession).supportsTokenRotation ||
        (deviceById(deviceId)?.tokenProtected ?? true) ||
        !_rotatingTokens.add(deviceId)) {
      return;
    }
    try {
      final LanTokenRotationSession rotation =
          session as LanTokenRotationSession;
      final String? token = await rotation.requestTokenRotation();
      if (token == null || !_isValidAccessToken(token)) {
        return;
      }
      await (repository as LanTokenRotationRepository).storeRemoteToken(
        deviceId,
        token,
      );
      if (!await rotation.commitTokenRotation(token)) {
        return;
      }
      final TrustedLanDevice? current = deviceById(deviceId);
      if (current == null) {
        return;
      }
      final TrustedLanDevice updated = current.copyWith(tokenProtected: true);
      await _repository.updateDevice(updated);
      _replaceDevice(updated, notify: false);
      _logSyncInfo('LAN access token rotated for $deviceId');
    } on Object catch (error) {
      // Only the type: the message could quote secret material.
      _logSyncWarning('LAN token rotation failed: ${error.runtimeType}');
    } finally {
      _rotatingTokens.remove(deviceId);
    }
  }

  void ignoreDiscoveredDevice(String deviceId) {
    _discoveredPeers.remove(deviceId);
    _discoveredAt.remove(deviceId);
    // A later broadcast may prompt again instead of being silently dropped.
    _promptedDeviceIds.remove(deviceId);
    update([discoveredDevicesChangedId]);
  }

  /// Called when mDNS reports a service lost. Untrusted peers disappear from
  /// the nearby list immediately, whereas trusted peers retain their last-known
  /// endpoint so scheduled auto-reconnect retries can still reach them after a
  /// transient mDNS blip.
  void markPeerLost(String deviceId) {
    if (deviceById(deviceId) != null) {
      _lostPeerIds.add(deviceId);
      return;
    }
    ignoreDiscoveredDevice(deviceId);
  }

  Future<void> setAutoConnect(String deviceId, bool value) async {
    final TrustedLanDevice? existing = deviceById(deviceId);
    if (existing == null) {
      return;
    }
    final TrustedLanDevice updated = existing.copyWith(autoConnect: value);
    await _repository.updateDevice(updated);
    _replaceDevice(updated);
    if (!value) {
      _retryTimers.remove(deviceId)?.cancel();
      _retryAttempts.remove(deviceId);
      await disconnect(deviceId);
    }
  }

  Future<bool> pushSyncPermissions(
    String deviceId,
    Set<LanSharePermission> permissions,
  ) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session is! LanPermissionSyncSession) {
      return false;
    }
    try {
      return await (session as LanPermissionSyncSession).pushSyncPermissions(
        permissions,
      );
    } on Object {
      return false;
    }
  }

  /// Updates persisted permissions from an authenticated peer's sync choice
  /// without tearing down the active session that carried the request.
  Future<void> applySyncedPermissions(
    String deviceId,
    Set<LanSharePermission> permissions, {
    bool syncSelectionReviewed = true,
  }) async {
    final TrustedLanDevice? existing = deviceById(deviceId);
    if (existing == null) {
      return;
    }
    final TrustedLanDevice updated = existing.copyWith(
      permissions: Set.unmodifiable(permissions),
      syncSelectionReviewed: syncSelectionReviewed,
    );
    await _repository.updateDevice(updated);
    _replaceDevice(updated);
    log.info(
      'LAN permissions synced from $deviceId: '
      '${permissions.map((p) => p.name).join(',')}',
    );
    update([devicesChangedId, connectionId(deviceId)]);
  }

  /// Updates only the granted capability set. Revoking a capability closes
  /// the current session so no already-negotiated request can start another
  /// sync; a future reconnect observes the persisted permission set.
  Future<void> setPermissions(
    String deviceId,
    Set<LanSharePermission> permissions, {
    bool? syncSelectionReviewed,
  }) async {
    final TrustedLanDevice? existing = deviceById(deviceId);
    if (existing == null) {
      return;
    }
    final TrustedLanDevice updated = existing.copyWith(
      permissions: Set.unmodifiable(permissions),
      syncSelectionReviewed: syncSelectionReviewed,
    );
    await _repository.updateDevice(updated);
    _replaceDevice(updated);
    log.info(
      'LAN permissions updated for $deviceId: '
      '${permissions.map((p) => p.name).join(',')}',
    );
    final LanDiscoveredPeer? peer = _discoveredPeers[deviceId];
    final Future<void>? inFlightConnection = _connecting[deviceId];
    await disconnect(deviceId);
    // A permission change closes the authenticated session so the new grant is
    // enforced immediately. Reconnect the already-discovered auto-connect peer
    // instead of waiting for another mDNS resolve event that may never arrive.
    await inFlightConnection;
    if (peer != null &&
        updated.autoConnect &&
        isEnabled &&
        _connector != null) {
      await handlePeerDiscovered(peer);
    }
    update([devicesChangedId, connectionId(deviceId)]);
  }

  Future<void> revokeTrust(String deviceId) async {
    // Refuse new sockets while the old ones close and credentials are erased.
    _revoking.add(deviceId);
    try {
      await disconnect(deviceId);
      await _repository.revokeDevice(deviceId);
      trustedDevices.removeWhere((device) => device.deviceId == deviceId);
      await _closeConnections(deviceId);
    } finally {
      _revoking.remove(deviceId);
    }
    _endpoints.remove(deviceId);
    _discoveredPeers.remove(deviceId);
    _discoveredAt.remove(deviceId);
    _lostPeerIds.remove(deviceId);
    _inboundSessionCounts.remove(deviceId);
    _connectionStates.remove(deviceId);
    _retryTimers.remove(deviceId)?.cancel();
    _retryAttempts.remove(deviceId);
    try {
      if (advancedSetting.lanPreferredServerDeviceId.value == deviceId) {
        await advancedSetting.saveLanPreferredServerDeviceId('');
      }
    } on Object {
      // Settings storage may be uninitialized in isolated unit tests.
    }
    update([devicesChangedId, connectionId(deviceId)]);
  }

  Future<bool> authenticateInbound({
    required String deviceId,
    required String identityFingerprint,
    required String presentedToken,
    required List<int> challenge,
    required List<int> challengeSignature,
  }) async {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (device == null ||
        !_constantTimeEquals(
          device.identityFingerprint,
          identityFingerprint.toLowerCase(),
        )) {
      return false;
    }
    final LanDeviceCredentials? credentials = await _repository.credentialsFor(
      deviceId,
    );
    if (credentials == null ||
        !await verifyPeerChallenge(
          deviceId: deviceId,
          challenge: challenge,
          signature: challengeSignature,
        )) {
      return false;
    }
    final LanTrustRepository repository = _repository;
    if (repository is LanTokenRotationRepository) {
      final LanTokenRotationRepository rotation =
          repository as LanTokenRotationRepository;
      final String? pending = await rotation.pendingInboundToken(deviceId);
      if (pending != null && _constantTimeEquals(pending, presentedToken)) {
        // Using the new token proves the peer stored it.
        await rotation.promoteInboundToken(deviceId, pending);
        return true;
      }
    }
    return _constantTimeEquals(credentials.inboundAccessToken, presentedToken);
  }

  Future<List<int>> signChallenge(List<int> challenge) async {
    await _loadOrCreateLocalIdentity();
    _validateChallenge(challenge);
    final Signature signature = await Ed25519().sign(
      challenge,
      keyPair: _localIdentityKeyPair!,
    );
    return signature.bytes;
  }

  Future<bool> verifyPeerChallenge({
    required String deviceId,
    required List<int> challenge,
    required List<int> signature,
  }) async {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (device == null || signature.length != 64) {
      return false;
    }
    try {
      _validateChallenge(challenge);
      final SimplePublicKey publicKey = SimplePublicKey(
        base64Url.decode(base64Url.normalize(device.identityPublicKey)),
        type: KeyPairType.ed25519,
      );
      return await Ed25519().verify(
        challenge,
        signature: Signature(signature, publicKey: publicKey),
      );
    } on Object {
      return false;
    }
  }

  Future<void> handlePeerDiscovered(
    LanDiscoveredPeer peer, {
    bool connectNow = false,
  }) async {
    if (!isEnabled) {
      return;
    }
    try {
      _validatePeer(peer);
    } on FormatException {
      if (deviceById(peer.deviceId) != null) {
        _setConnection(
          peer.deviceId,
          const LanConnectionSnapshot(
            LanPeerConnectionState.identityMismatch,
            errorMessage: 'LAN_IDENTITY_MISMATCH',
          ),
        );
      }
      return;
    }
    final LanDiscoveredPeer? previousPeer = _discoveredPeers[peer.deviceId];
    final bool endpointChanged =
        previousPeer != null &&
        (previousPeer.host != peer.host || previousPeer.port != peer.port);
    _rememberDiscoveredPeer(peer);
    if (peer.capabilities.contains(LanSecurePairing.capability)) {
      _securePairingFingerprints.add(peer.identityFingerprint);
    }
    // A device that comes back does not wait out its slow backoff.
    final bool reappeared =
        _lostPeerIds.remove(peer.deviceId) ||
        (previousPeer == null &&
            (_retryAttempts[peer.deviceId] ?? 0) > fastRetryAttempts);
    final TrustedLanDevice? device = deviceById(peer.deviceId);
    if (device == null) {
      log.debug(
        'LAN peer discovered but not trusted: ${peer.deviceId} '
        '(${peer.displayName} ${peer.host}:${peer.port})',
      );
      if (advancedSetting.lanActiveBroadcast.value) {
        unawaited(_autoPairDiscovered(peer));
      } else if (_promptedDeviceIds.add(peer.deviceId)) {
        // Surface a newly broadcast device everywhere, not just in the LAN
        // sharing page.
        unawaited(_promptTrust(peer));
      }
      return;
    }
    if (!_constantTimeEquals(
          device.identityFingerprint,
          peer.identityFingerprint.toLowerCase(),
        ) ||
        !_constantTimeEquals(
          device.identityPublicKey,
          peer.identityPublicKey,
        )) {
      _setConnection(
        peer.deviceId,
        const LanConnectionSnapshot(
          LanPeerConnectionState.identityMismatch,
          errorMessage: 'LAN_IDENTITY_MISMATCH',
        ),
      );
      return;
    }

    final DateTime now = _now;
    _peerLiteEditions[peer.deviceId] = peer.isLiteEdition;
    final TrustedLanDevice seen = device.copyWith(
      displayName:
          peer.displayName.trim().isEmpty
              ? device.displayName
              : peer.displayName.trim(),
      isLiteEdition: peer.isLiteEdition,
      lastSeenAt: now,
      protocolVersion: peer.protocolVersion,
      securePairing:
          device.securePairing ||
          peer.capabilities.contains(LanSecurePairing.capability),
    );
    final bool metadataChanged =
        seen.displayName != device.displayName ||
        seen.protocolVersion != device.protocolVersion ||
        seen.securePairing != device.securePairing;
    // A routine heartbeat only bumps lastSeenAt — update the list silently so
    // the page does not rebuild the whole trusted-devices section on every
    // broadcast; the connection-tile refresh below re-reads the list. A change
    // the user can see (name / protocol) still triggers the full rebuild and
    // persists immediately so renames survive restarts.
    _replaceDevice(seen, notify: metadataChanged);
    if (metadataChanged ||
        now.difference(device.lastSeenAt).abs() > const Duration(minutes: 5)) {
      await _repository.updateDevice(seen);
    }
    if ((!seen.autoConnect && !connectNow) ||
        _connector == null ||
        _sessions.containsKey(peer.deviceId) ||
        _connecting.containsKey(peer.deviceId) ||
        (_retryTimers.containsKey(peer.deviceId) &&
            !connectNow &&
            !endpointChanged &&
            !reappeared)) {
      if (seen.autoConnect &&
          _connector != null &&
          !_sessions.containsKey(peer.deviceId)) {
        log.debug(
          'LAN peer ${peer.deviceId} auto-connect held: '
          'connecting=${_connecting.containsKey(peer.deviceId)} '
          'retryPending=${_retryTimers.containsKey(peer.deviceId)}',
        );
      }
      return;
    }
    if (_retryTimers.containsKey(peer.deviceId)) {
      _retryTimers.remove(peer.deviceId)?.cancel();
      _retryAttempts.remove(peer.deviceId);
    }
    log.info(
      'LAN auto-connecting to trusted peer: ${peer.deviceId} '
      '(${peer.displayName} ${peer.host}:${peer.port})',
    );
    await _connecting.putIfAbsent(
      peer.deviceId,
      () => _connectTrustedPeer(_candidatesFor(seen, live: peer), seen),
    );
  }

  /// Connects every offline trusted peer that has a discovered or cached
  /// endpoint and no retry pending.
  Future<void> reconnectTrustedDiscoveredPeers() async {
    if (!isEnabled || _connector == null) {
      return;
    }
    await Future.wait(<Future<void>>[
      for (final TrustedLanDevice device in trustedDevices.toList())
        if (device.autoConnect &&
            !_retryTimers.containsKey(device.deviceId))
          _connectKnown(device.deviceId),
    ]);
  }

  /// Connects [deviceId] now because the user asked for it: ignores the
  /// backoff and the auto-connect switch. Returns whether it is connected.
  Future<bool> reconnect(String deviceId) async {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (!isEnabled || _connector == null || device == null) {
      return false;
    }
    if (_sessions.containsKey(deviceId)) {
      return true;
    }
    _retryTimers.remove(deviceId)?.cancel();
    _retryAttempts.remove(deviceId);
    final List<LanDiscoveredPeer> candidates = _candidatesFor(
      device,
      live: _discoveredPeers[deviceId],
    );
    if (candidates.isEmpty) {
      _setConnection(
        deviceId,
        const LanConnectionSnapshot(
          LanPeerConnectionState.failed,
          errorMessage: LanConnectionSnapshot.hostNotFoundError,
        ),
      );
      return false;
    }
    await _connecting.putIfAbsent(
      deviceId,
      () => _connectTrustedPeer(candidates, device),
    );
    return _sessions.containsKey(deviceId);
  }

  /// Gives a connection that just dropped a short chance to come back, so a
  /// Wi-Fi blip or a host restart delays a request instead of failing it. A
  /// device that stays away costs one quick attempt per [retryCooldown], and
  /// one that was not connected recently costs nothing. Waits at most
  /// [budget].
  Future<void> _waitForRecentSession(
    String? preferred, {
    Duration budget = requestReconnectWait,
  }) async {
    final String target = preferred?.trim() ?? '';
    bool ready() =>
        target.isEmpty ? _sessions.isNotEmpty : _sessions.containsKey(target);
    final Stopwatch waited = Stopwatch()..start();
    while (isEnabled && _connector != null && !ready()) {
      final DateTime now = _now;
      final List<Future<void>> attempts = <Future<void>>[];
      bool justDropped = false;
      for (final TrustedLanDevice device in trustedDevices.toList()) {
        final String id = device.deviceId;
        final DateTime? lastSession = _lastSessionAt[id];
        if ((target.isNotEmpty && id != target) ||
            !device.autoConnect ||
            lastSession == null ||
            now.difference(lastSession) > recentSessionWindow) {
          continue;
        }
        final bool fresh = now.difference(lastSession) < freshDropWindow;
        justDropped = justDropped || fresh;
        final Future<void>? running = _connecting[id];
        if (running != null) {
          attempts.add(running);
          continue;
        }
        final DateTime? lastFailure = _lastConnectFailureAt[id];
        if (!fresh &&
            lastFailure != null &&
            now.difference(lastFailure) < retryCooldown) {
          continue;
        }
        // These extra attempts must not stretch the background backoff.
        _retryTimers.remove(id)?.cancel();
        _retryAttempts.remove(id);
        attempts.add(_connectKnown(id));
      }
      final Duration left = budget - waited.elapsed;
      if (attempts.isEmpty || left <= Duration.zero) {
        return;
      }
      await _firstUseful(attempts, ready).timeout(left, onTimeout: () {});
      if (ready() || !justDropped) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
  }

  /// Completes when [ready] holds after an attempt, or all attempts ended.
  static Future<void> _firstUseful(
    List<Future<void>> attempts,
    bool Function() ready,
  ) {
    final Completer<void> done = Completer<void>();
    int remaining = attempts.length;
    void finished() {
      remaining--;
      if (!done.isCompleted && (remaining == 0 || ready())) {
        done.complete();
      }
    }

    for (final Future<void> attempt in attempts) {
      unawaited(attempt.then((_) => finished(), onError: (_) => finished()));
    }
    return done.future;
  }

  Future<void> _connectKnown(String deviceId) async {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (!isEnabled ||
        _connector == null ||
        device == null ||
        !device.autoConnect ||
        _sessions.containsKey(deviceId) ||
        _connecting.containsKey(deviceId)) {
      return;
    }
    final LanDiscoveredPeer? live = _discoveredPeers[deviceId];
    // An inbound session already links the two devices.
    if (live == null && (_inboundSessionCounts[deviceId] ?? 0) > 0) {
      return;
    }
    final List<LanDiscoveredPeer> candidates = _candidatesFor(
      device,
      live: live,
    );
    if (candidates.isEmpty) {
      return;
    }
    if ((_retryAttempts[deviceId] ?? 0) > 0 &&
        _addressBelongsToConnectedDevice(deviceId, candidates)) {
      // Most likely the same phone paired again after a reinstall. Nobody
      // answers for the old identity; look again once the address is free.
      _scheduleRetry(deviceId);
      return;
    }
    await _connecting.putIfAbsent(
      deviceId,
      () => _connectTrustedPeer(candidates, device),
    );
  }

  /// Whether another device is connected from every address [deviceId] was
  /// last known at.
  bool _addressBelongsToConnectedDevice(
    String deviceId,
    List<LanDiscoveredPeer> candidates,
  ) {
    final Set<String> taken = <String>{
      for (final TrustedLanDevice other in trustedDevices)
        if (other.deviceId != deviceId &&
            (_sessions.containsKey(other.deviceId) ||
                (_inboundSessionCounts[other.deviceId] ?? 0) > 0))
          if (_endpoints[other.deviceId]?.firstOrNull case final LanEndpoint e)
            e.host,
    };
    return candidates.every(
      (LanDiscoveredPeer peer) => <String>[
        peer.host,
        ...peer.candidateHosts,
      ].every(taken.contains),
    );
  }

  /// The live announcement first, then cached endpoints grouped by port. The
  /// connector verifies the device identity on every one of them.
  List<LanDiscoveredPeer> _candidatesFor(
    TrustedLanDevice device, {
    LanDiscoveredPeer? live,
  }) {
    final Map<int, List<String>> byPort = <int, List<String>>{};
    for (final LanEndpoint endpoint
        in _endpoints[device.deviceId] ?? const <LanEndpoint>[]) {
      if (live != null &&
          endpoint.port == live.port &&
          (endpoint.host == live.host ||
              live.candidateHosts.contains(endpoint.host))) {
        continue;
      }
      (byPort[endpoint.port] ??= <String>[]).add(endpoint.host);
    }
    return <LanDiscoveredPeer>[
      if (live != null) live,
      for (final MapEntry<int, List<String>> entry in byPort.entries)
        LanDiscoveredPeer(
          deviceId: device.deviceId,
          displayName: device.displayName,
          host: entry.value.first,
          candidateHosts: entry.value,
          port: entry.key,
          identityPublicKey: device.identityPublicKey,
          identityFingerprint: device.identityFingerprint,
          protocolVersion: device.protocolVersion,
        ),
    ];
  }

  /// Records an endpoint that reached an authenticated [deviceId].
  void rememberEndpoint(String deviceId, LanEndpoint endpoint) {
    if (deviceById(deviceId) == null) {
      return;
    }
    final List<LanEndpoint> previous =
        _endpoints[deviceId] ?? const <LanEndpoint>[];
    if (previous.isNotEmpty && previous.first == endpoint) {
      return;
    }
    final List<LanEndpoint> updated =
        <LanEndpoint>[
          endpoint,
          ...previous.where((LanEndpoint entry) => entry != endpoint),
        ].take(maxEndpointsPerDevice).toList();
    _endpoints[deviceId] = updated;
    if (_repository case final LanEndpointRepository repository) {
      unawaited(
        repository.saveEndpoints(deviceId, updated).catchError((Object error) {
          _logSyncWarning('LAN endpoint save failed: $error');
        }),
      );
    }
  }

  List<LanEndpoint> endpointsFor(String deviceId) =>
      List<LanEndpoint>.unmodifiable(
        _endpoints[deviceId] ?? const <LanEndpoint>[],
      );

  Future<int?> readListenPort() async => switch (_repository) {
    final LanEndpointRepository repository => await repository.readListenPort(),
    _ => null,
  };

  Future<void> saveListenPort(int port) async {
    if (_repository case final LanEndpointRepository repository) {
      await repository.saveListenPort(port);
    }
  }

  void cancelRetries() {
    for (final LanScheduledTask timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _retryAttempts.clear();
  }

  /// After a network change or app resume: drop sessions that no longer answer,
  /// forget the backoff and reconnect at once.
  Future<void> refreshConnections({
    Duration probeTimeout = const Duration(seconds: 3),
  }) async {
    if (!isEnabled) {
      return;
    }
    cancelRetries();
    final Future<void> offline = reconnectTrustedDiscoveredPeers();
    await Future.wait(<Future<void>>[
      offline,
      for (final MapEntry<String, LanPeerSession> entry
          in _sessions.entries.toList())
        _probeSession(entry.key, entry.value, probeTimeout),
    ]);
  }

  Future<void> _probeSession(
    String deviceId,
    LanPeerSession session,
    Duration timeout,
  ) async {
    if (session is! LanProbeableSession ||
        await (session as LanProbeableSession).probe(timeout) ||
        !identical(_sessions[deviceId], session)) {
      return;
    }
    _sessions.remove(deviceId);
    _lastSessionAt[deviceId] = _now;
    // Closing a dead socket can take long; reconnect without waiting.
    unawaited(session.close().catchError((Object _) {}));
    _setConnection(
      deviceId,
      const LanConnectionSnapshot(LanPeerConnectionState.offline),
    );
    await _connectKnown(deviceId);
  }

  /// Cooldown (per device) for the active-broadcast auto-pairing, so repeated
  /// heartbeats from a peer that declined do not spam pairing requests.
  final Map<String, DateTime> _autoPairCooldown = {};
  final Set<String> _declinedAutoPairDeviceIds = {};

  static const Set<LanSharePermission> _defaultPairPermissions = {
    LanSharePermission.downloads,
    LanSharePermission.imageCache,
    LanSharePermission.translationResults,
    LanSharePermission.loginState,
    LanSharePermission.applicationHistory,
    LanSharePermission.applicationSettings,
    LanSharePermission.syncAccountPool,
  };

  /// Reviews an untrusted discovered device with the global trust dialog, so
  /// a newly broadcast device is surfaced everywhere instead of only in the
  /// LAN sharing page. One prompt per session per device; ignoring a device
  /// lets a later broadcast prompt again.
  Future<LanTrustDecision?> _presentTrustDialog(LanDiscoveredPeer peer) {
    final presenter = _trustDialogPresenter;
    if (presenter != null) {
      return presenter(peer);
    }
    return showLanTrustDialog(peer, request: incomingPairingFor(peer.deviceId));
  }

  Future<void> _promptTrust(LanDiscoveredPeer peer) async {
    final LanTrustDecision? decision = await _presentTrustDialog(peer);
    // The peer's own request arrived meanwhile and has its own prompt.
    if (decision == null || incomingPairingFor(peer.deviceId) != null) {
      return;
    }
    if (!decision.trust) {
      ignoreDiscoveredDevice(peer.deviceId);
      return;
    }
    try {
      await trustDiscoveredDevice(
        deviceId: peer.deviceId,
        permissions: decision.permissions,
        autoConnect: decision.autoConnect,
      );
      toast('lanTrustGranted'.tr);
    } on Object catch (error) {
      toast(lanPairingErrorKey(error).tr);
    }
  }

  /// Reviews an incoming pairing request from the global navigator. The
  /// request remains visible in LAN settings when the dialog is dismissed, so
  /// the settings page remains a reliable fallback for a missed prompt.
  void _scheduleIncomingPairingPrompt(LanIncomingPairingRequest request) {
    if (!_globalDialogReady ||
        !_promptingIncomingPairingDeviceIds.add(request.peer.deviceId)) {
      return;
    }
    _incomingPairingPromptQueue = _incomingPairingPromptQueue.then<void>((
      _,
    ) async {
      try {
        final LanTrustDecision? decision = await _presentTrustDialog(
          request.peer,
        );
        final _PendingIncomingPairing? pending =
            _incomingPairings[request.peer.deviceId];
        if (pending == null ||
            pending.request.requestId != request.requestId ||
            decision == null) {
          return;
        }
        if (!decision.trust) {
          declineIncomingPairing(
            request.peer.deviceId,
            requestId: request.requestId,
          );
          return;
        }
        try {
          await acceptIncomingPairing(
            deviceId: request.peer.deviceId,
            permissions: decision.permissions,
            autoConnect: decision.autoConnect,
            requestId: request.requestId,
            acceptInsecureLegacy: decision.acceptInsecureLegacy,
          );
          toast('lanTrustGranted'.tr);
        } on Object catch (error, stack) {
          log.warning(
            'LAN incoming pairing approval failed for '
            '${request.peer.deviceId}: $error',
          );
          log.trace(stack);
          toast('lanPairingFailed'.tr);
        }
      } on Object catch (error, stack) {
        // A dialog cannot be shown during app teardown or before the root
        // navigator is ready. Keep the request in the settings-page queue.
        log.warning('LAN incoming pairing prompt failed: $error');
        log.trace(stack);
      } finally {
        _promptingIncomingPairingDeviceIds.remove(request.peer.deviceId);
        final _PendingIncomingPairing? current =
            _incomingPairings[request.peer.deviceId];
        if (current != null && current.request.requestId != request.requestId) {
          _scheduleIncomingPairingPrompt(current.request);
        }
      }
    });
  }

  /// Active-broadcast mode: proactively sends a pairing request to a
  /// newly-discovered, untrusted device. The peer still decides whether to
  /// accept; a declined or failed attempt is retried after a cooldown.
  Future<void> _autoPairDiscovered(LanDiscoveredPeer peer) async {
    // It already asked us; the user answers that request instead.
    if (incomingPairingFor(peer.deviceId) != null ||
        _declinedAutoPairDeviceIds.contains(peer.deviceId)) {
      return;
    }
    final DateTime now = _now;
    final DateTime? last = _autoPairCooldown[peer.deviceId];
    if (last != null && now.difference(last) < const Duration(minutes: 1)) {
      return;
    }
    _autoPairCooldown[peer.deviceId] = now;
    try {
      log.info(
        'LAN active broadcast: sending pairing request to new device '
        '${peer.deviceId} (${peer.displayName})',
      );
      await trustDiscoveredDevice(
        deviceId: peer.deviceId,
        permissions: _defaultPairPermissions,
        autoConnect: true,
      );
    } on Object catch (error) {
      final String msg = error.toString().toLowerCase();
      if (msg.contains('declined') ||
          msg.contains('rejected') ||
          msg.contains('denied')) {
        _declinedAutoPairDeviceIds.add(peer.deviceId);
      }
      log.warning(
        'LAN active broadcast pairing failed for ${peer.deviceId}: $error',
      );
    }
  }

  Future<void> disconnect(String deviceId) async {
    _retryTimers.remove(deviceId)?.cancel();
    _retryAttempts.remove(deviceId);
    if (_connecting.containsKey(deviceId)) {
      _disconnectRequested.add(deviceId);
    } else {
      _disconnectRequested.remove(deviceId);
    }
    // A deliberate disconnect must not be undone by the next request.
    _lastSessionAt.remove(deviceId);
    log.info('LAN disconnect requested: $deviceId');
    await _closeConnections(deviceId);
    _setConnection(
      deviceId,
      const LanConnectionSnapshot(LanPeerConnectionState.offline),
    );
  }

  Future<void> _connectTrustedPeer(
    List<LanDiscoveredPeer> candidates,
    TrustedLanDevice device,
  ) async {
    LanDiscoveredPeer peer = candidates.first;
    _setConnection(
      peer.deviceId,
      const LanConnectionSnapshot(LanPeerConnectionState.connecting),
    );
    try {
      final LanDeviceCredentials? credentials = await _repository
          .credentialsFor(peer.deviceId);
      if (credentials == null) {
        throw StateError('LAN credentials are unavailable');
      }
      LanPeerSession? connectedSession;
      FormatException? rejection;
      for (int index = 0; connectedSession == null; index++) {
        peer = candidates[index];
        try {
          connectedSession = await _connector!.connect(
            peer: peer,
            accessToken: credentials.remoteAccessToken,
            expectedIdentityPublicKey: device.identityPublicKey,
            expectedIdentityFingerprint: device.identityFingerprint,
          );
        } on Object catch (error) {
          // A device that answered and refused says more than an address that
          // did not answer.
          if (error is FormatException) {
            rejection ??= error;
          }
          if (index == candidates.length - 1 ||
              _disconnectRequested.contains(peer.deviceId) ||
              !isEnabled) {
            if (rejection != null) {
              throw rejection;
            }
            rethrow;
          }
        }
      }
      final LanPeerSession session = connectedSession;
      if (_disconnectRequested.remove(peer.deviceId) ||
          deviceById(peer.deviceId) == null) {
        await session.close();
        _setConnection(
          peer.deviceId,
          const LanConnectionSnapshot(LanPeerConnectionState.offline),
        );
        return;
      }
      rememberEndpoint(
        peer.deviceId,
        (session is LanEndpointSession
                ? (session as LanEndpointSession).remoteEndpoint
                : null) ??
            LanEndpoint(host: peer.host, port: peer.port),
      );
      _trackSession(
        peer.deviceId,
        session,
        outbound: true,
        onLost: () {
          _setConnection(
            peer.deviceId,
            const LanConnectionSnapshot(
              LanPeerConnectionState.failed,
              errorMessage: 'LAN_SESSION_CLOSED',
            ),
          );
          log.warning(
            'LAN session to peer closed: ${peer.deviceId} '
            '(LAN_SESSION_CLOSED)',
          );
          _scheduleRetry(peer.deviceId);
        },
      );
      _retryTimers.remove(peer.deviceId)?.cancel();
      _retryAttempts.remove(peer.deviceId);
      final DateTime connectedAt = _now;
      final TrustedLanDevice connected = (deviceById(peer.deviceId) ?? device)
          .copyWith(
        lastSeenAt: connectedAt,
        lastConnectedAt: connectedAt,
      );
      await _repository.updateDevice(connected);
      _replaceDevice(connected);
      _setConnection(
        peer.deviceId,
        const LanConnectionSnapshot(LanPeerConnectionState.connected),
      );
      log.info(
        'LAN connected to trusted peer: ${peer.deviceId} '
        '(${peer.displayName} ${peer.host}:${peer.port})',
      );
      // Once the trusted session is live, pull the peer's login state and
      // application history so an unlogged device can adopt the account and
      // merge reading records. Fire-and-forget: connection setup must not
      // block on the sync, and each capability is imported independently.
      unawaited(_syncUnifiedStateFrom(peer.deviceId));
      unawaited(rotateTokenIfNeeded(peer.deviceId, session));
    } on Object catch (error, stack) {
      final bool cancelled =
          _disconnectRequested.remove(peer.deviceId) || !isEnabled;
      _setConnection(
        peer.deviceId,
        cancelled
            ? const LanConnectionSnapshot(LanPeerConnectionState.offline)
            : LanConnectionSnapshot(
              LanPeerConnectionState.failed,
              errorMessage: error.toString(),
            ),
      );
      final String errorText = error.toString();
      final bool isPermanentError =
          errorText.contains(LanConnectionSnapshot.authFailedError) ||
          errorText.contains('LAN_IDENTITY_MISMATCH') ||
          errorText.contains('LAN_PROTOCOL_UPGRADE_REQUIRED');
      if (!cancelled && !isPermanentError) {
        _lastConnectFailureAt[peer.deviceId] = _now;
        _scheduleRetry(peer.deviceId);
      } else if (isPermanentError) {
        _retryTimers.remove(peer.deviceId)?.cancel();
        _retryAttempts.remove(peer.deviceId);
      }
      // A device that stays away fails the same way every time.
      final int attempt = _retryAttempts[peer.deviceId] ?? 0;
      final String message =
          'LAN auto-connect to trusted peer failed: ${peer.deviceId} '
          '(attempt $attempt): $error';
      if (attempt <= 1) {
        log.warning(message);
        log.trace(stack);
      } else {
        log.trace(message);
      }
    } finally {
      _connecting.remove(peer.deviceId);
    }
  }

  /// Pulls a newly-connected peer's login state and application history and
  /// applies them locally, so an unlogged device can adopt the peer's account
  /// and merge its reading records. Login state is only adopted when this
  /// device is not already logged in — a logged-in device must not clobber its
  /// own session with the peer's cookies on every reconnect. Each capability
  /// is requested and imported independently: the peer's server still enforces
  /// its own permission grant, and a failure in one flow must not drop the
  /// other.
  Future<void> _syncUnifiedStateFrom(String deviceId) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      return;
    }
    final LanUnifiedStateService unifiedState =
        _unifiedStateOverride ?? lanUnifiedStateService;
    if (session is LanUnifiedStateSession &&
        allowsSync(deviceId, LanSharePermission.loginState)) {
      if (!userSetting.hasLoggedIn()) {
        try {
          final LanLoginStateSnapshot? snapshot = await requestLoginState(
            sourceDeviceId: deviceId,
          );
          if (snapshot == null) {
            _logSyncWarning(
              'LAN login-state sync: peer $deviceId returned no snapshot '
              '(permission denied, peer not logged in, or no response)',
            );
          } else {
            _logSyncInfo(
              'LAN login-state sync: received snapshot from $deviceId',
            );
            final LanLoginImportResult result = await unifiedState
                .importLoginState(snapshot, sourceDeviceId: deviceId);
            _logSyncInfo(
              'LAN login-state sync: import ${result.outcome.name} '
              'from $deviceId${result.failureReason == null ? '' : ' (${result.failureReason})'}',
            );
          }
        } on Object catch (error) {
          _logSyncWarning('LAN login-state sync failed: $error');
        }
      } else {
        // This device is logged in: push its login state to the peer so an
        // unlogged device adopts the account even when this device initiated
        // the connection (the sync must work in both directions).
        final bool pushed = await _pushLoginStateTo(deviceId, unifiedState);
        _logSyncInfo(
          pushed
              ? 'LAN login-state sync: pushed login state to $deviceId'
              : 'LAN login-state sync: login push to $deviceId not supported',
        );
      }
    }
    if (allowsSync(deviceId, LanSharePermission.applicationHistory)) {
      try {
        final LanUnifiedStatePayload? payload = await requestApplicationHistory(
          sourceDeviceId: deviceId,
        );
        if (payload == null) {
          _logSyncWarning(
            'LAN history sync: peer $deviceId returned no payload '
            '(permission denied or no response)',
          );
        } else {
          _logSyncInfo(
            'LAN history sync: received ${payload.records.length} records '
            'from $deviceId',
          );
          final int imported = await unifiedState.importHistory(payload);
          _logSyncInfo(
            'LAN history sync: imported $imported records from $deviceId',
          );
          // Push the merged history back so the peer ALSO ends up with both
          // sides' histories — the sync must be bidirectional even though only
          // the connecting device pulls.
          final bool pushed = await _pushHistoryBack(deviceId, unifiedState);
          _logSyncInfo(
            pushed
                ? 'LAN history sync: pushed merged history back to $deviceId'
                : 'LAN history sync: push-back to $deviceId not supported',
          );
        }
      } on Object catch (error) {
        _logSyncWarning('LAN history sync failed: $error');
      }
    }
    if (allowsSync(deviceId, LanSharePermission.applicationSettings)) {
      try {
        final LanApplicationSettingsPayload? payload =
            await requestApplicationSettings(sourceDeviceId: deviceId);
        if (payload == null) {
          _logSyncWarning(
            'LAN application-settings sync: peer $deviceId returned no payload '
            '(permission denied, unsupported, or no response)',
          );
        } else {
          final int imported = await unifiedState.importApplicationSettings(
            payload,
          );
          _logSyncInfo(
            'LAN application-settings sync: imported $imported configs from '
            '$deviceId',
          );
        }
      } on Object catch (error) {
        _logSyncWarning('LAN application-settings sync failed: $error');
      }
    }
    if (allowsSync(deviceId, LanSharePermission.syncAccountPool)) {
      try {
        final List<Map<String, dynamic>>? remoteEntries =
            await requestAccountPool(sourceDeviceId: deviceId);
        if (remoteEntries != null && remoteEntries.isNotEmpty) {
          final int imported = await importAccountPoolFromLan(remoteEntries);
          _logSyncInfo(
            'LAN account-pool sync: imported $imported accounts from $deviceId',
          );
        }
      } on Object catch (error) {
        _logSyncWarning(
          'LAN account-pool pull failed: ${error.runtimeType}',
        );
      }
      try {
        final List<Map<String, dynamic>> localEntries =
            await exportAccountPoolForLan();
        if (localEntries.isNotEmpty) {
          final bool pushed = await pushAccountPoolToPeer(
            deviceId,
            localEntries,
          );
          _logSyncInfo(
            pushed
                ? 'LAN account-pool sync: pushed ${localEntries.length} accounts to $deviceId'
                : 'LAN account-pool sync: push to $deviceId not supported',
          );
        }
      } on Object catch (error) {
        _logSyncWarning(
          'LAN account-pool push failed: ${error.runtimeType}',
        );
      }
    }
  }

  /// Exports this device's current (merged) application history and sends it
  /// to [deviceId] so the host imports both sides' records.
  Future<bool> pushHistoryToPeer(
    String deviceId,
    LanUnifiedStatePayload payload,
  ) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      return false;
    }
    try {
      return await session.pushHistory(payload);
    } on Object catch (error) {
      _logSyncWarning('LAN history push failed: $error');
      return false;
    }
  }

  Future<bool> _pushHistoryBack(
    String deviceId,
    LanUnifiedStateService unifiedState,
  ) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      return false;
    }
    try {
      final LanUnifiedStatePayload merged = await unifiedState.exportHistory(
        sourceDeviceId: localDeviceId,
      );
      return await session.pushHistory(merged);
    } on Object catch (error) {
      _logSyncWarning('LAN history push-back failed: $error');
      return false;
    }
  }

  /// Exports this device's login state and sends it to [deviceId] so an
  /// unlogged peer adopts the account.
  Future<bool> _pushLoginStateTo(
    String deviceId,
    LanUnifiedStateService unifiedState,
  ) async {
    final LanPeerSession? session = _sessions[deviceId];
    if (session == null) {
      return false;
    }
    try {
      final LanLoginStateSnapshot? snapshot = await unifiedState
          .exportLoginState(sourceDeviceId: localDeviceId);
      if (snapshot == null) {
        return false;
      }
      return await session.pushLoginState(snapshot);
    } on Object catch (error) {
      _logSyncWarning('LAN login-state push failed: $error');
      return false;
    }
  }

  /// Logs a unified-state sync warning without letting the logger take down
  /// the fire-and-forget sync path — the log service may not be initialized
  /// yet when the first LAN connection completes during startup. `log.warning`
  /// is async, so its failure must be caught on the returned future.
  void _logSyncWarning(String message) {
    unawaited(
      log.warning(message).catchError((Object _) {
        // Logging is best-effort here; swallow so the sync can continue.
      }),
    );
  }

  /// Like [_logSyncWarning], for informational sync messages.
  void _logSyncInfo(String message) {
    unawaited(
      log.info(message).catchError((Object _) {
        // Logging is best-effort here; swallow so the sync can continue.
      }),
    );
  }

  void _scheduleRetry(String deviceId) {
    final TrustedLanDevice? device = deviceById(deviceId);
    if (!isEnabled || device == null || !device.autoConnect) {
      return;
    }
    if (_retryTimers.containsKey(deviceId)) {
      return;
    }
    // Trusted devices are never forgotten; a device that is not being
    // announced is simply retried less often.
    final int attempt = (_retryAttempts[deviceId] ?? 0) + 1;
    _retryAttempts[deviceId] = attempt;
    final bool unseen =
        _lostPeerIds.contains(deviceId) ||
        !_discoveredPeers.containsKey(deviceId);
    _retryTimers[deviceId] = _timerScheduler.schedule(
      unseen && attempt > fastRetryAttempts
          ? _slowRetryDelayFor(attempt - fastRetryAttempts)
          : _retryDelayFor(attempt),
      () {
        _retryTimers.remove(deviceId);
        unawaited(_connectKnown(deviceId));
      },
    );
  }

  /// Doubles from [slowRetryDelay] to [maxSlowRetryDelay], with ±20% jitter so
  /// devices on one network do not retry in step.
  Duration _slowRetryDelayFor(int attempt) {
    Duration delay = slowRetryDelay;
    for (int i = 1; i < attempt && delay < maxSlowRetryDelay; i++) {
      delay *= 2;
    }
    if (delay > maxSlowRetryDelay) {
      delay = maxSlowRetryDelay;
    }
    return delay * (0.8 + 0.4 * _jitterRandom.nextDouble());
  }

  Duration _retryDelayFor(int attempt) {
    Duration delay = _retryDelay;
    for (int index = 1; index < attempt && delay < _maxRetryDelay; index++) {
      final Duration doubled = delay * 2;
      delay = doubled > _maxRetryDelay ? _maxRetryDelay : doubled;
    }
    return delay > _maxRetryDelay ? _maxRetryDelay : delay;
  }

  void _replaceDevice(TrustedLanDevice device, {bool notify = true}) {
    trustedDevices.removeWhere((entry) => entry.deviceId == device.deviceId);
    trustedDevices.add(device);
    trustedDevices.sort((a, b) => a.displayName.compareTo(b.displayName));
    if (notify) {
      update([devicesChangedId]);
    }
  }

  void _setConnection(String deviceId, LanConnectionSnapshot snapshot) {
    final wasConnected =
        _connectionStates[deviceId]?.state == LanPeerConnectionState.connected;
    final isConnected = snapshot.state == LanPeerConnectionState.connected;
    _connectionStates[deviceId] = snapshot;
    if (!wasConnected && isConnected) {
      onPeerConnected?.call(deviceId);
    }
    update([
      connectionId(deviceId),
      connectionsChangedId,
      if (wasConnected != isConnected) devicesChangedId,
    ]);
  }

  String _generateDeviceId() => 'jht_${_randomBase64Url(24)}';

  String _generateAccessToken() => _randomBase64Url(32);

  Future<void> _loadOrCreateLocalIdentity() async {
    if (_localIdentityKeyPair != null) {
      return;
    }
    final Ed25519 algorithm = Ed25519();
    String? encodedSeed = await _repository.readLocalIdentitySeed();
    List<int>? seed;
    if (encodedSeed != null) {
      try {
        final List<int> decoded = base64Url.decode(
          base64Url.normalize(encodedSeed),
        );
        if (decoded.length == 32) {
          seed = decoded;
        }
      } on FormatException {
        // Replace damaged key material with a new identity.
      }
    }
    if (seed == null) {
      final SimpleKeyPair generated = await algorithm.newKeyPair();
      seed = List<int>.from(await generated.extractPrivateKeyBytes());
      encodedSeed = base64UrlEncode(seed).replaceAll('=', '');
      await _repository.saveLocalIdentitySeed(encodedSeed);
      generated.destroy();
    }
    _localIdentityKeyPair = await algorithm.newKeyPairFromSeed(seed);
    final SimplePublicKey publicKey =
        await _localIdentityKeyPair!.extractPublicKey();
    localIdentityPublicKey = base64UrlEncode(
      publicKey.bytes,
    ).replaceAll('=', '');
    localIdentityFingerprint = TrustedLanDevice.fingerprintForPublicKey(
      localIdentityPublicKey,
    );
  }

  void _rememberDiscoveredPeer(LanDiscoveredPeer peer) {
    final DateTime now = _now;
    // Broadcasts from the same device repeat; only rebuild the discovered
    // section when the peer's visible fields actually changed, so a busy LAN
    // does not rebuild the page on every heartbeat.
    final LanDiscoveredPeer? existing = _discoveredPeers[peer.deviceId];
    final bool changed =
        existing == null ||
        existing.displayName != peer.displayName ||
        existing.host != peer.host ||
        existing.port != peer.port ||
        existing.identityFingerprint != peer.identityFingerprint ||
        existing.identityPublicKey != peer.identityPublicKey;
    _discoveredPeers[peer.deviceId] = peer;
    _discoveredAt[peer.deviceId] = now;
    final List<String> expired =
        _discoveredAt.entries
            .where(
              (entry) =>
                  now.difference(entry.value) > const Duration(minutes: 5),
            )
            .map((entry) => entry.key)
            .toList();
    for (final String deviceId in expired) {
      _discoveredPeers.remove(deviceId);
      _discoveredAt.remove(deviceId);
    }
    while (_discoveredPeers.length > 64) {
      final String oldest =
          _discoveredAt.entries
              .reduce((a, b) => a.value.isBefore(b.value) ? a : b)
              .key;
      _discoveredPeers.remove(oldest);
      _discoveredAt.remove(oldest);
    }
    if (changed) {
      update([discoveredDevicesChangedId]);
    }
  }

  String _randomBase64Url(int byteCount) {
    final List<int> bytes = List<int>.generate(
      byteCount,
      (_) => _secureRandom.nextInt(256),
      growable: false,
    );
    return base64UrlEncode(bytes).replaceAll('=', '');
  }

  String _defaultDisplayName() {
    try {
      final String name = Platform.localHostname.trim();
      if (!isGenericLanHostname(name)) {
        return name;
      }
    } on Object {
      // A stable device id remains available when the hostname is unavailable.
    }
    return 'JHenTai-Next ${localDeviceId.substring(localDeviceId.length - 6)}';
  }

  /// Persists a custom display name for this device and refreshes the UI.
  /// Returns a human-readable error message, or null on success.
  Future<String?> setLocalDisplayName(String name) async {
    final String trimmed = name.trim();
    if (trimmed.isEmpty) {
      return 'lanDeviceNameRequired'.tr;
    }
    if (trimmed.length > 128) {
      return 'lanDeviceNameTooLong'.tr;
    }
    await _repository.saveLocalDeviceName(trimmed);
    localDisplayName = trimmed;
    // The page's GetBuilders all carry specific ids, so a bare update() would
    // only reach id-less listeners and the new name would not appear until the
    // next unrelated rebuild. Refresh the identity + device sections directly.
    update([identityChangedId, devicesChangedId]);
    unawaited(
      (_broadcaster?.refreshBroadcast() ?? Future<void>.value()).catchError(
        (Object _) {},
      ),
    );
    return null;
  }

  void _validatePeer(LanDiscoveredPeer peer) {
    if (!TrustedLanDevice.deviceIdPattern.hasMatch(peer.deviceId)) {
      throw const FormatException('Invalid LAN peer id');
    }
    if (peer.displayName.trim().isEmpty || peer.displayName.length > 128) {
      throw const FormatException('Invalid LAN peer name');
    }
    final String expectedFingerprint;
    try {
      expectedFingerprint = TrustedLanDevice.fingerprintForPublicKey(
        peer.identityPublicKey,
      );
    } on FormatException {
      throw const FormatException('Invalid LAN peer identity');
    }
    if (!TrustedLanDevice.fingerprintPattern.hasMatch(
          peer.identityFingerprint.toLowerCase(),
        ) ||
        expectedFingerprint != peer.identityFingerprint.toLowerCase()) {
      throw const FormatException('Invalid LAN peer identity');
    }
    if (peer.port < 1 || peer.port > 65535) {
      throw const FormatException('Invalid LAN peer port');
    }
    if (peer.protocolVersion != 1 && peer.protocolVersion != 2) {
      throw const FormatException('Unsupported LAN protocol version');
    }
  }

  bool _isValidAccessToken(String token) =>
      token.length >= 43 &&
      token.length <= 256 &&
      RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(token);

  void _validateChallenge(List<int> challenge) {
    if (challenge.length < 16 || challenge.length > 1024) {
      throw const FormatException('Invalid LAN authentication challenge');
    }
  }

  bool _constantTimeEquals(String left, String right) {
    if (left.isEmpty || right.isEmpty) {
      return false;
    }
    final List<int> a = utf8.encode(left);
    final List<int> b = utf8.encode(right);
    int difference = a.length ^ b.length;
    final int length = max(a.length, b.length);
    for (int i = 0; i < length; i++) {
      difference |= a[i % a.length] ^ b[i % b.length];
    }
    return difference == 0;
  }

  @override
  void onClose() {
    _discoverySubscription?.cancel();
    _trafficUpdateTimer?.cancel();
    _trafficUpdateTimer = null;
    for (final LanScheduledTask timer in _retryTimers.values) {
      timer.cancel();
    }
    _retryTimers.clear();
    _retryAttempts.clear();
    for (final LanScheduledTask timer in _incomingPairingTimers.values) {
      timer.cancel();
    }
    _incomingPairingTimers.clear();
    _promptingIncomingPairingDeviceIds.clear();
    final Set<LanPeerSession> allSessions = <LanPeerSession>{
      ..._sessions.values,
      for (final Set<LanPeerSession> list in _deviceSessions.values) ...list,
    };
    for (final LanPeerSession session in allSessions) {
      unawaited(session.close());
    }
    _sessions.clear();
    _deviceSessions.clear();
    _peerSockets.clear();
    _disconnectRequested.clear();
    _localIdentityKeyPair?.destroy();
    super.onClose();
  }
}
