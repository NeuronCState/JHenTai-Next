import 'dart:async';
import 'dart:convert';
import 'dart:io';

// Retain compatibility with stable Flutter SDKs before the Material package split.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/consts/jh_consts.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_hh_info.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_torrent.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/service/app_release_update/app_release_download.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/app_release_update/release_asset_matcher.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/torrent_download_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/locale_util.dart';
import 'package:path/path.dart' as p;

NativeBridgeService nativeBridgeService = NativeBridgeService();

typedef NativeEventSink = Future<void> Function(Map<String, dynamic> event);

/// Dart-side headless engine bridge connecting JHenTai's shared Dart backend
/// to pure native SwiftUI (iOS/macOS 26+ & iPhone Duo) via
/// [kNativeBridgeChannelName] (MethodChannel) and
/// [kNativeEventsChannelName] (BasicMessageChannel).
class NativeBridgeService {
  static const int _maxStoredSnackActions = 32;

  final MethodChannel _methodChannel;
  final BasicMessageChannel<dynamic> _eventsChannel;
  final NativeImageResolver imageResolver;
  late final NativeReaderSessionManager readerSessionManager;
  final NativeBridgeV3Handlers v3Handlers;
  final NativeEventSink? _customEventSink;

  /// Cached EH API keys (gid -> apikey) populated by `details.fetch` so
  /// `details.rate` and `details.voteComment` avoid redundant detail requests.
  final Map<int, String> _galleryApikeyCache = <int, String>{};

  bool _initialized = false;
  bool _nativeMode = false;
  bool _engineReady = false;
  bool _flutterUiMounted = false;
  Future<void> Function()? _prepareFlutterWindowCallback;
  Future<void> Function()? _mountFlutterUiCallback;
  Future<void>? _pendingFlutterActivation;
  bool _flutterActivationComplete = false;

  final List<Worker> _workers = <Worker>[];
  Timer? _downloadProgressTimer;
  VoidCallback? _lanPairingListenerDisposer;
  VoidCallback? _lanAuthorizationListenerDisposer;
  VoidCallback? _historyListenerDisposer;
  final Set<String> _emittedPairingRequestIds = <String>{};

  int _snackActionSeq = 0;
  final Map<String, VoidCallback> _snackActions = <String, VoidCallback>{};

  bool get isInitialized => _initialized;
  bool get isNativeMode => _nativeMode;
  bool get isEngineReady => _engineReady;
  bool get isFlutterUiMounted => _flutterUiMounted;

  NativeBridgeService({
    MethodChannel? methodChannel,
    BasicMessageChannel<dynamic>? eventsChannel,
    NativeImageResolver? imageResolver,
    NativeReaderSessionManager? readerSessionManager,
    NativeBridgeV3Handlers? v3Handlers,
    NativeEventSink? customEventSink,
  })  : _methodChannel =
            methodChannel ?? const MethodChannel(kNativeBridgeChannelName),
        _eventsChannel = eventsChannel ??
            const BasicMessageChannel<dynamic>(
              kNativeEventsChannelName,
              StandardMessageCodec(),
            ),
        imageResolver = imageResolver ?? NativeImageResolver(),
        v3Handlers = v3Handlers ?? NativeBridgeV3Handlers(),
        _customEventSink = customEventSink {
    this.readerSessionManager = readerSessionManager ??
        NativeReaderSessionManager(
          imageResolver: this.imageResolver,
          nativeReadPrefsLoader: this.v3Handlers.getNativeReadPrefs,
        );
    this.v3Handlers.attachEventEmitter(emitEvent);
  }

  /// Registers the platform channel handler. Safe to call multiple times;
  /// updates flags/callbacks on repeat calls.
  void initialize({
    bool nativeMode = false,
    bool flutterUiMounted = false,
    Future<void> Function()? prepareFlutterWindowCallback,
    Future<void> Function()? mountFlutterUiCallback,
  }) {
    _nativeMode = nativeMode;
    _flutterUiMounted = flutterUiMounted;
    if (prepareFlutterWindowCallback != null) {
      _prepareFlutterWindowCallback = prepareFlutterWindowCallback;
    }
    if (mountFlutterUiCallback != null) {
      _mountFlutterUiCallback = mountFlutterUiCallback;
    }

    if (!_initialized) {
      _methodChannel.setMethodCallHandler(_handleMethodCall);
      _initialized = true;
    }
  }

  /// Marks Flutter UI as mounted (called from `main.dart` when `runApp` runs).
  void markFlutterUiMounted() {
    _flutterUiMounted = true;
  }

  /// Called once all [JHLifeCircleBean]s have completed `initBean()` and
  /// `afterBeanReady()`. Attaches reactive observers and emits `engine.ready`.
  void markEngineReady() {
    if (_engineReady) {
      return;
    }
    _engineReady = true;
    v3Handlers.ensureLanModelHandlersRegistered();
    _attachReactiveObservers();
    emitEvent(NativeBridgeEvent.engineReady, buildBootstrapState());
  }

  void _attachReactiveObservers() {
    if (_workers.isNotEmpty) {
      return;
    }
    _workers.addAll(<Worker>[
      ever(styleSetting.appleVisualStyle, (bool enabled) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'style',
          'key': 'appleVisualStyle',
          'value': enabled,
          'useNativeAppleUI': styleSetting.shouldUseNativeAppleUI,
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(styleSetting.preferNativeAppleUI, (bool enabled) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'style',
          'key': 'preferNativeAppleUI',
          'value': enabled,
          'useNativeAppleUI': styleSetting.shouldUseNativeAppleUI,
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(styleSetting.themeMode, (ThemeMode mode) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'style',
          'key': 'themeMode',
          'value': themeModeToBridgeString(mode),
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(styleSetting.listMode, (ListMode mode) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'style',
          'key': 'listMode',
          'value': mode.name,
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(styleSetting.nativePageListMode, (_) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'style',
          'key': 'pageListMode',
          'value': styleSetting.nativePageListMode
              .map((String route, ListMode mode) => MapEntry(route, mode.name)),
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(preferenceSetting.locale, (Locale locale) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'preference',
          'key': 'locale',
          'value': locale.toString(),
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(ehSetting.site, (String site) {
        emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'eh',
          'key': 'site',
          'value': site,
          'bootstrapState': buildBootstrapState(),
        });
      }),
      ever(securitySetting.enableBlur, (bool enabled) {
        _emitSecuritySettingChanged('enableBlur', enabled);
      }),
      ever(securitySetting.enableBiometricAuth, (bool enabled) {
        _emitSecuritySettingChanged('enableBiometricAuth', enabled);
      }),
      ever(securitySetting.enablePasswordAuth, (bool enabled) {
        _emitSecuritySettingChanged('enablePasswordAuth', enabled);
      }),
      ever(securitySetting.enableAuthOnResume, (bool enabled) {
        _emitSecuritySettingChanged('enableAuthOnResume', enabled);
      }),
    ]);

    _downloadProgressTimer?.cancel();
    _downloadProgressTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _emitActiveDownloadProgress(),
    );

    _lanPairingListenerDisposer?.call();
    _lanAuthorizationListenerDisposer?.call();
    _lanAuthorizationListenerDisposer = lanDeviceTrustService.addListenerId(
      LanDeviceTrustService.devicesChangedId,
      _emitLanAuthorizationChanged,
    );
    _workers.add(
      ever(
        advancedSetting.enableLanSharing,
        (_) => _emitLanAuthorizationChanged(),
      ),
    );
    _workers.addAll([
      ever(
        advancedSetting.lanServerMode,
        (_) => _emitLanAuthorizationChanged(),
      ),
      ever(
        advancedSetting.lanPreferredServerDeviceId,
        (_) => _emitLanAuthorizationChanged(),
      ),
    ]);
    _lanPairingListenerDisposer = lanDeviceTrustService.addListenerId(
      LanDeviceTrustService.incomingPairingsChangedId,
      _emitPendingLanPairingRequests,
    );
    _historyListenerDisposer?.call();
    _historyListenerDisposer = historyService.addListenerId(
      HistoryService.historyUpdateId,
      _emitHistoryChanged,
    );
  }

  void _emitHistoryChanged() {
    emitEvent(NativeBridgeEvent.settingsChanged, const <String, dynamic>{
      'section': 'history',
      'key': 'updated',
    });
  }

  void _emitSecuritySettingChanged(String key, Object? value) {
    emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
      'section': 'security',
      'key': key,
      'value': value,
      'lockEnabled': _isAppLockEnabled,
      'enableAuthOnResume': securitySetting.enableAuthOnResume.value,
      'enableBlur': securitySetting.enableBlur.value,
      'bootstrapState': buildBootstrapState(),
    });
  }

  /// A lock method only counts when it can actually be used: a password lock
  /// needs a stored hash and a biometric lock needs supported hardware.
  /// Otherwise SwiftUI would show a lock screen with no unlock method.
  bool get _isAppLockEnabled {
    return (securitySetting.enablePasswordAuth.isTrue &&
            (securitySetting.encryptedPassword.value?.isNotEmpty ?? false)) ||
        (securitySetting.enableBiometricAuth.isTrue &&
            securitySetting.supportBiometricAuth);
  }

  void _emitLanAuthorizationChanged() {
    emitEvent(NativeBridgeEvent.settingsChanged, {
      'section': 'lan',
      'key': 'authorization',
    });
  }

  void _emitPendingLanPairingRequests() {
    final Set<String> activeIds = <String>{};
    for (final LanOutgoingPairingConfirmation pairing
        in lanDeviceTrustService.outgoingPairingConfirmations) {
      activeIds.add(pairing.requestId);
      if (_emittedPairingRequestIds.add(pairing.requestId)) {
        emitEvent(NativeBridgeEvent.lanPairingRequest, <String, dynamic>{
          'requestId': pairing.requestId,
          'direction': 'outgoing',
          'deviceId': pairing.peer.deviceId,
          'deviceName': pairing.peer.displayName,
          'host': pairing.peer.host,
          if (pairing.verificationCode != null)
            'verificationCode': pairing.verificationCode,
          'legacy': pairing.legacy,
          'permissions': const <String>[],
        });
      }
    }
    for (final LanIncomingPairingRequest req
        in lanDeviceTrustService.incomingPairingRequests) {
      activeIds.add(req.requestId);
      if (_emittedPairingRequestIds.add(req.requestId)) {
        emitEvent(NativeBridgeEvent.lanPairingRequest, <String, dynamic>{
          'requestId': req.requestId,
          'direction': 'incoming',
          if (req.verificationCode != null)
            'verificationCode': req.verificationCode,
          'legacy': req.legacy,
          'deviceId': req.peer.deviceId,
          'deviceName': req.peer.displayName,
          'host': req.peer.host,
          'permissions': const <String>[
            'downloads',
            'imageCache',
            'translationResults',
            'translationCompute',
            'ocrCompute',
            'loginState',
            'applicationHistory',
            'applicationSettings',
          ],
        });
      }
    }
    _emittedPairingRequestIds.retainAll(activeIds);
  }

  void _emitActiveDownloadProgress() {
    if (!_nativeMode || !_engineReady) {
      return;
    }
    try {
      for (final GalleryDownloadInfo info
          in galleryDownloadService.galleryDownloadInfos.values) {
        final DownloadStatus status = info.downloadProgress.downloadStatus;
        if (status == DownloadStatus.downloading) {
          final int total = info.downloadProgress.totalCount;
          final int cur = info.downloadProgress.curCount;
          emitEvent(NativeBridgeEvent.downloadProgress, <String, dynamic>{
            'kind': 'gallery',
            'gid': info.gid,
            'status': status.name,
            'downloadedCount': cur,
            'totalCount': total,
            'speed': info.speedComputer.speed,
            'progress': total > 0 ? cur / total : 0.0,
          });
        }
      }
      for (final ArchiveDownloadedData archive
          in archiveDownloadService.archives) {
        final ArchiveDownloadInfo? info =
            archiveDownloadService.archiveDownloadInfos[archive.gid];
        if (info == null) {
          continue;
        }
        final ArchiveStatus status = info.archiveStatus;
        if (status.code >= ArchiveStatus.unlocking.code &&
            status.code <= ArchiveStatus.unpacking.code) {
          final int total = info.size > 0 ? info.size : archive.size;
          final int downloaded = info.speedComputer.downloadedBytes;
          emitEvent(NativeBridgeEvent.downloadProgress, <String, dynamic>{
            'kind': 'archive',
            'gid': archive.gid,
            'status': status.name,
            'downloadedCount': downloaded,
            'totalCount': total,
            'speed': info.speedComputer.speed,
            'progress': total > 0 ? (downloaded / total).clamp(0.0, 1.0) : 0.0,
          });
        }
      }
    } catch (_) {
      // Download services may not be initialized in isolated unit tests.
    }
  }

  /// Emits a structured event over `jhentai/native_events`.
  void emitEvent(String type, Map<String, dynamic> payload) {
    final Map<String, dynamic> message = <String, dynamic>{
      'type': type,
      'payload': payload,
    };
    final NativeEventSink? sink = _customEventSink;
    if (sink != null) {
      unawaited(sink(message));
      return;
    }
    unawaited(
      _eventsChannel.send(message).catchError((Object _) {
        // Ignore if host hasn't attached a listener yet (e.g. non-Apple OS).
        return null;
      }),
    );
  }

  /// Emits a `ui.toast` event for native SwiftUI presentation.
  void emitToast(
    String message, {
    bool isCenter = true,
    bool isShort = true,
  }) {
    emitEvent(NativeBridgeEvent.uiToast, <String, dynamic>{
      'message': message,
      'isCenter': isCenter,
      'isShort': isShort,
    });
  }

  /// Emits a `ui.snack` event for native SwiftUI presentation and optionally
  /// registers [onPressed] so Swift can invoke it via `ui.invokeSnackAction`.
  void emitSnack(
    String title,
    String message, {
    bool isShort = true,
    VoidCallback? onPressed,
  }) {
    String? actionId;
    if (onPressed != null) {
      _snackActionSeq++;
      actionId = 'snack_$_snackActionSeq';
      _snackActions[actionId] = onPressed;
      while (_snackActions.length > _maxStoredSnackActions) {
        _snackActions.remove(_snackActions.keys.first);
      }
    }
    emitEvent(NativeBridgeEvent.uiSnack, <String, dynamic>{
      'title': title,
      'message': message,
      'isShort': isShort,
      'hasAction': onPressed != null,
      'actionId': actionId,
    });
  }

  /// Builds the bootstrap state map returned by `app.getBootstrapState` and
  /// emitted in `engine.ready`.
  Map<String, dynamic> buildBootstrapState() {
    return <String, dynamic>{
      'protocolVersion': kNativeBridgeProtocolVersion,
      'ready': _engineReady,
      'nativeMode': _nativeMode,
      'appleVisualStyle': styleSetting.appleVisualStyle.value,
      'preferNativeAppleUI': styleSetting.preferNativeAppleUI.value,
      'useNativeAppleUI': styleSetting.shouldUseNativeAppleUI,
      'themeMode': themeModeToBridgeString(styleSetting.themeMode.value),
      'locale': preferenceSetting.locale.value.toString(),
      'hasLoggedIn': userSetting.hasLoggedIn(),
      'userName': userSetting.nickName.value ?? userSetting.userName.value,
      'lockEnabled': _isAppLockEnabled,
      'enablePasswordAuth': securitySetting.enablePasswordAuth.value,
      'enableBiometricAuth': securitySetting.enableBiometricAuth.value,
      'supportBiometricAuth': securitySetting.supportBiometricAuth,
      'encryptedPassword': securitySetting.encryptedPassword.value,
      'enableAuthOnResume': securitySetting.enableAuthOnResume.value,
      'enableBlur': securitySetting.enableBlur.value,
      'silentModeActive': windowService.isSilentModeActive,
      'windowWidth': windowService.windowWidth,
      'windowHeight': windowService.windowHeight,
      'windowMaximized': windowService.isMaximized,
      'windowFullScreen': windowService.isFullScreen ||
          preferenceSetting.launchInFullScreen.isTrue,
      'residentTray': advancedSetting.lanStayResident.value ||
          windowService.isSilentModeActive,
      'isOS26Plus': StyleSetting.isAppleOS26Plus,
      'isLiteEdition': isLiteEdition,
      'logDirPath': log.logDirPath,
      'site': ehSetting.site.value,
      'listMode': styleSetting.listMode.value.name,
      'pageListMode': styleSetting.nativePageListMode
          .map((String route, ListMode mode) => MapEntry(route, mode.name)),
      'favoriteTagNames': List<String>.from(favoriteSetting.favoriteTagNames),
      'autoTranslateGalleryText':
          (Platform.isIOS || Platform.isMacOS) &&
          imageTranslationSetting.autoTranslateGalleryText.value &&
          imageTranslationSetting.usesAppleOnDeviceTranslation,
    };
  }

  /// Public dispatcher entry point (also directly callable from unit tests).
  Future<Map<String, dynamic>> dispatch(
    String method, [
    Map<String, dynamic>? arguments,
  ]) async {
    final Map<String, dynamic> args = arguments ?? const <String, dynamic>{};

    switch (method) {
      // App & Bootstrap
      case NativeBridgeMethod.appGetBootstrapState:
        return buildBootstrapState();
      case NativeBridgeMethod.appSetNativeMode:
        return _handleSetNativeMode(args);
      case NativeBridgeMethod.appSaveWindowGeometry:
        return _handleSaveWindowGeometry(args);
      case NativeBridgeMethod.appSetAppleVisualStyle:
        return _handleSetAppleVisualStyle(args);
      case NativeBridgeMethod.appSetThemeMode:
        return _handleSetThemeMode(args);
      case NativeBridgeMethod.appGetLocalizedStrings:
        return _handleGetLocalizedStrings(args);
      case NativeBridgeMethod.appCheckUpdate:
        return _handleAppCheckUpdate(args);
      case NativeBridgeMethod.appReleaseDownloadAction:
        return _handleAppReleaseDownloadAction(args);
      case NativeBridgeMethod.uiInvokeSnackAction:
        return _handleInvokeSnackAction(args);

      // Images
      case NativeBridgeMethod.imageResolveImagePath:
        return _handleResolveImagePath(args);

      // Gallery & Search
      case NativeBridgeMethod.galleryFetchList:
        return _handleGalleryFetchList(args);
      case NativeBridgeMethod.galleryFileSearch:
        return _handleGalleryFileSearch(args);
      case NativeBridgeMethod.galleryGetListFilter:
        return _handleGetListFilter(args);
      case NativeBridgeMethod.gallerySaveListFilter:
        return _handleSaveListFilter(args);
      case NativeBridgeMethod.galleryGetQuickSearches:
        return _handleGetQuickSearches();
      case NativeBridgeMethod.galleryGetSearchHistory:
        return _handleGetSearchHistory();
      case NativeBridgeMethod.galleryGetTagSuggestions:
        return _handleGetTagSuggestions(args);
      case NativeBridgeMethod.galleryClearSearchHistory:
        return _handleClearSearchHistory();
      case NativeBridgeMethod.galleryDeleteSearchHistoryItem:
        return _handleDeleteSearchHistoryItem(args);
      case NativeBridgeMethod.galleryClearHistory:
        return _handleClearHistory();
      case NativeBridgeMethod.galleryDeleteHistoryItem:
        return _handleDeleteHistoryItem(args);
      case NativeBridgeMethod.gallerySaveQuickSearch:
        return _handleSaveQuickSearch(args);
      case NativeBridgeMethod.galleryDeleteQuickSearch:
        return _handleDeleteQuickSearch(args);

      // Details
      case NativeBridgeMethod.detailsFetch:
        return _handleDetailsFetch(args);
      case NativeBridgeMethod.detailsFetchThumbnails:
        return _handleDetailsFetchThumbnails(args);
      case NativeBridgeMethod.detailsFetchComments:
        return _handleDetailsFetchComments(args);
      case NativeBridgeMethod.detailsToggleFavorite:
        return _handleDetailsToggleFavorite(args);
      case NativeBridgeMethod.detailsRate:
        return _handleDetailsRate(args);
      case NativeBridgeMethod.detailsPostComment:
        return _handleDetailsPostComment(args);
      case NativeBridgeMethod.detailsVoteComment:
        return _handleDetailsVoteComment(args);
      case NativeBridgeMethod.detailsStartDownload:
        return _handleDetailsStartDownload(args);
      case NativeBridgeMethod.detailsStartArchiveDownload:
        return _handleDetailsStartArchiveDownload(args);
      case NativeBridgeMethod.detailsGetHHInfo:
        return _handleDetailsGetHHInfo(args);
      case NativeBridgeMethod.detailsStartHHDownload:
        return _handleDetailsStartHHDownload(args);
      case NativeBridgeMethod.detailsGetTorrents:
        return _handleDetailsGetTorrents(args);
      case NativeBridgeMethod.detailsDownloadTorrentFile:
        return _handleDetailsDownloadTorrentFile(args);
      case NativeBridgeMethod.detailsDownloadTorrentContent:
        return _handleDetailsDownloadTorrentContent(args);
      case NativeBridgeMethod.torrentListTasks:
        return _handleTorrentListTasks();
      case NativeBridgeMethod.torrentControlTask:
        return _handleTorrentControlTask(args);

      case NativeBridgeMethod.bookmarksListGalleries:
        return v3Handlers.handleBookmarksListGalleries();
      case NativeBridgeMethod.readerGetThumbnails:
        return readerSessionManager.getThumbnails(args);
      case NativeBridgeMethod.readerGetLanThumbnails:
        return readerSessionManager.getLanThumbnails(args);
      case NativeBridgeMethod.readerListBookmarks:
        return readerSessionManager.listBookmarks(args);

      // Reader (v2)
      case NativeBridgeMethod.readerOpenSession:
        return readerSessionManager.openSession(args);
      case NativeBridgeMethod.readerGetPageImage:
        return readerSessionManager.getPageImage(args);
      case NativeBridgeMethod.readerPrefetchPages:
        return readerSessionManager.prefetchPages(args);
      case NativeBridgeMethod.readerSaveProgress:
        return readerSessionManager.saveProgress(args);
      case NativeBridgeMethod.readerRemoveBookmark:
        return readerSessionManager.removeBookmark(args);
      case NativeBridgeMethod.readerToggleBookmark:
        return readerSessionManager.toggleBookmark(args);
      case NativeBridgeMethod.readerCloseSession:
        imageTranslationService.cancelBatch(
          ownerId: args['sessionId']?.toString(),
        );
        return readerSessionManager.closeSession(args);
      case NativeBridgeMethod.readerCancelTranslation:
        imageTranslationService.cancelBatch(
          ownerId: args['sessionId']?.toString(),
        );
        return <String, dynamic>{'ok': true};
      case NativeBridgeMethod.readerSetContinuousTranslation:
        return readerSessionManager.setContinuousTranslation(args);
      case NativeBridgeMethod.readerPrepareTranslation:
        return readerSessionManager.prepareTranslation(args);
      case NativeBridgeMethod.readerPredictColorLut:
        return v3Handlers.handleReaderPredictColorLut(args);
      case NativeBridgeMethod.readerEnhanceHdrtvnet:
        return v3Handlers.handleReaderEnhanceHdrtvnet(args);
      case NativeBridgeMethod.readerCancelPageLoad:
        return readerSessionManager.cancelPageLoad(args);
      case NativeBridgeMethod.readerExtractPageSpeechText:
        return readerSessionManager.extractPageSpeechText(args);

      // Downloads
      case NativeBridgeMethod.downloadGetSummary:
        return _handleDownloadGetSummary();
      case NativeBridgeMethod.downloadPauseGallery:
        return _handleDownloadPauseGallery(args);
      case NativeBridgeMethod.downloadResumeGallery:
        return _handleDownloadResumeGallery(args);
      case NativeBridgeMethod.downloadRepairGallery:
        final gid = _requireGid(args, NativeBridgeMethod.downloadRepairGallery);
        final gallery = galleryDownloadService.galleryDownloadInfos[gid];
        final count =
            gallery == null
                ? null
                : await galleryDownloadService.repairBrokenImages(gallery);
        return <String, dynamic>{'count': count};
      case NativeBridgeMethod.downloadRetryGallery:
        return _handleDownloadRetryGallery(args);
      case NativeBridgeMethod.downloadReDownloadGallery:
        return _handleDownloadReDownloadGallery(args);
      case NativeBridgeMethod.downloadDeleteGallery:
        return _handleDownloadDeleteGallery(args);
      case NativeBridgeMethod.downloadChangeGalleryGroup:
        return _handleDownloadChangeGalleryGroup(args);
      case NativeBridgeMethod.downloadGetGroups:
        return _handleDownloadGetGroups();
      case NativeBridgeMethod.downloadPauseAll:
        return _handleDownloadPauseAll();
      case NativeBridgeMethod.downloadResumeAll:
        return _handleDownloadResumeAll();
      case NativeBridgeMethod.downloadPauseArchive:
        return _handleDownloadPauseArchive(args);
      case NativeBridgeMethod.downloadResumeArchive:
        return _handleDownloadResumeArchive(args);
      case NativeBridgeMethod.downloadDeleteArchive:
        return _handleDownloadDeleteArchive(args);
      case NativeBridgeMethod.downloadRefreshLocalGalleries:
        return _handleDownloadRefreshLocalGalleries();
      case NativeBridgeMethod.downloadSearchDownloads:
        return _handleDownloadSearchDownloads(args);
      case NativeBridgeMethod.downloadMaterializeCachedGallery:
        return _handleDownloadMaterializeCachedGallery(args);

      // Settings
      case NativeBridgeMethod.settingsGetSnapshot:
        return _handleSettingsGetSnapshot();
      case NativeBridgeMethod.settingsUpdate:
        return _handleSettingsUpdate(args);
      case NativeBridgeMethod.settingsGetDetailedSection:
        return v3Handlers.handleSettingsGetDetailedSection(args);
      case NativeBridgeMethod.settingsUpdateDetailedSection:
        return _handleSettingsUpdateDetailedSection(args);

      // Account & Auth (v3)
      case NativeBridgeMethod.accountGetStatus:
        return v3Handlers.handleAccountGetStatus();
      case NativeBridgeMethod.accountLoginWithCookies:
        return v3Handlers.handleAccountLoginWithCookies(args);
      case NativeBridgeMethod.accountGetCookies:
        return v3Handlers.handleAccountGetCookies();
      case NativeBridgeMethod.accountLogout:
        return v3Handlers.handleAccountLogout();
      case NativeBridgeMethod.accountGetAccountPool:
        return v3Handlers.handleAccountGetAccountPool();
      case NativeBridgeMethod.accountAccountPoolAction:
        return v3Handlers.handleAccountAccountPoolAction(args);

      // EH & Tag Sets (v3)
      case NativeBridgeMethod.ehGetTagSets:
        return v3Handlers.handleEHGetTagSets(args);
      case NativeBridgeMethod.ehUpdateTagSet:
        return v3Handlers.handleEHUpdateTagSet(args);
      case NativeBridgeMethod.ehDeleteTagSet:
        return v3Handlers.handleEHDeleteTagSet(args);
      case NativeBridgeMethod.ehGetImageLimits:
        return v3Handlers.handleEHGetImageLimits();
      case NativeBridgeMethod.ehResetImageLimits:
        return v3Handlers.handleEHResetImageLimits();

      // Blocking Rules (v3)
      case NativeBridgeMethod.blockingGetRules:
        return v3Handlers.handleBlockingGetRules();
      case NativeBridgeMethod.blockingAddRule:
        return v3Handlers.handleBlockingAddRule(args);
      case NativeBridgeMethod.blockingDeleteRule:
        return v3Handlers.handleBlockingDeleteRule(args);
      case NativeBridgeMethod.blockingToggleRule:
        return v3Handlers.handleBlockingToggleRule(args);

      // Network & Proxy (v3)
      case NativeBridgeMethod.networkGetProxyConfig:
        return v3Handlers.handleNetworkGetProxyConfig();
      case NativeBridgeMethod.networkSaveProxyConfig:
        return v3Handlers.handleNetworkSaveProxyConfig(args);
      case NativeBridgeMethod.networkGetImageRoutes:
        return v3Handlers.handleNetworkGetImageRoutes();
      case NativeBridgeMethod.networkImageRouteAction:
        return v3Handlers.handleNetworkImageRouteAction(args);

      // LAN Sharing (v3 + Handoff)
      case NativeBridgeMethod.lanRemoteDownloadGallery:
        return v3Handlers.handleLanRemoteDownloadGallery(args);
      case NativeBridgeMethod.lanMoveCacheToHost:
        return v3Handlers.handleLanMoveCacheToHost();
      case NativeBridgeMethod.lanMigrateModelsToHost:
        return v3Handlers.handleLanMigrateModelsToHost();
      case NativeBridgeMethod.lanMigrateDownloadsToHost:
        return v3Handlers.handleLanMigrateDownloadsToHost();
      case NativeBridgeMethod.lanGetStatus:
        return v3Handlers.handleLanGetStatus();
      case NativeBridgeMethod.lanSetEnabled:
        return v3Handlers.handleLanSetEnabled(args);
      case NativeBridgeMethod.lanUpdateConfig:
        return v3Handlers.handleLanUpdateConfig(args);
      case NativeBridgeMethod.lanFetchPeerGalleries:
        return v3Handlers.handleLanFetchPeerGalleries(args);
      case NativeBridgeMethod.lanTrustPeer:
        return v3Handlers.handleLanTrustPeer(args);
      case NativeBridgeMethod.lanReconnectPeer:
        return v3Handlers.handleLanReconnectPeer(args);
      case NativeBridgeMethod.lanRevokePeer:
        return v3Handlers.handleLanRevokePeer(args);
      case NativeBridgeMethod.lanRespondPairingRequest:
        return v3Handlers.handleLanRespondPairingRequest(args);
      case NativeBridgeMethod.lanTriggerHandoffSync:
        return v3Handlers.handleLanTriggerHandoffSync();
      case NativeBridgeMethod.lanGetHostDashboardStats:
        return v3Handlers.handleLanGetHostDashboardStats();
      case NativeBridgeMethod.lanSetSilentMode:
        return v3Handlers.handleLanSetSilentMode(args);

      // Download Subpages & Archive Bot (v3)
      case NativeBridgeMethod.downloadGetExtraScanPaths:
        return v3Handlers.handleDownloadGetExtraScanPaths();
      case NativeBridgeMethod.downloadAddExtraScanPath:
        return v3Handlers.handleDownloadAddExtraScanPath(args);
      case NativeBridgeMethod.downloadRemoveExtraScanPath:
        return v3Handlers.handleDownloadRemoveExtraScanPath(args);
      case NativeBridgeMethod.archiveBotGetStatus:
        return v3Handlers.handleArchiveBotGetStatus();
      case NativeBridgeMethod.archiveBotSaveConfig:
        return v3Handlers.handleArchiveBotSaveConfig(args);
      case NativeBridgeMethod.archiveBotCheckIn:
        return v3Handlers.handleArchiveBotCheckIn();

      // AI / Inference / Translation / Super-Res (v3 + Model Management)
      case NativeBridgeMethod.aiGetStatus:
        return v3Handlers.handleAIGetStatus();
      case NativeBridgeMethod.aiUpdateConfig:
        final result = await v3Handlers.handleAIUpdateConfig(args);
        if (args['area'] == 'imageTranslation') {
          emitEvent(NativeBridgeEvent.settingsChanged, {
            'section': 'ai',
            'key': 'imageTranslation',
            'bootstrapState': buildBootstrapState(),
          });
        }
        return result;
      case NativeBridgeMethod.aiTranslateGalleryText:
        return v3Handlers.handleAITranslateGalleryText(args);
      case NativeBridgeMethod.aiListModels:
        return v3Handlers.handleAIListModels(args);
      case NativeBridgeMethod.aiDownloadModel:
        return v3Handlers.handleAIDownloadModel(args);
      case NativeBridgeMethod.aiCancelModelDownload:
        return v3Handlers.handleAICancelModelDownload(args);
      case NativeBridgeMethod.aiDeleteModel:
        return v3Handlers.handleAIDeleteModel(args);
      case NativeBridgeMethod.aiSelectModel:
        return v3Handlers.handleAISelectModel(args);
      case NativeBridgeMethod.aiSpeakText:
        return v3Handlers.handleAISpeakText(args);
      case NativeBridgeMethod.aiStopSpeech:
        return v3Handlers.handleAIStopSpeech();
      case NativeBridgeMethod.aiTranscribeReferenceAudio:
        return v3Handlers.handleAITranscribeReferenceAudio(args);
      case NativeBridgeMethod.lanCancelTask:
        return v3Handlers.handleLanCancelTask(args);
      case NativeBridgeMethod.lanCancelAllTasks:
        return v3Handlers.handleLanCancelAllTasks();

      // Cloud Sync, Logs & Deep Links (v3)
      case NativeBridgeMethod.cloudGetStatus:
        return v3Handlers.handleCloudGetStatus();
      case NativeBridgeMethod.cloudListConfigs:
        return v3Handlers.handleCloudListConfigs();
      case NativeBridgeMethod.cloudUploadConfig:
        return v3Handlers.handleCloudUploadConfig(args);
      case NativeBridgeMethod.cloudDownloadConfig:
        return v3Handlers.handleCloudDownloadConfig(args);
      case NativeBridgeMethod.logsListFiles:
        return v3Handlers.handleLogsListFiles();
      case NativeBridgeMethod.logsReadFile:
        return v3Handlers.handleLogsReadFile(args);
      case NativeBridgeMethod.logsClearAll:
        return v3Handlers.handleLogsClearAll();
      case NativeBridgeMethod.logsUploadToLan:
        return v3Handlers.handleLogsUploadToLan(args);
      case NativeBridgeMethod.galleryResolveImagePageUrl:
        return v3Handlers.handleGalleryResolveImagePageUrl(args);

      default:
        throw PlatformException(
          code: 'UNIMPLEMENTED',
          message: 'Unknown native bridge method: $method',
        );
    }
  }

  Future<dynamic> _handleMethodCall(MethodCall call) async {
    try {
      final Map<String, dynamic> args = coerceBridgeMap(call.arguments);
      return await dispatch(call.method, args);
    } on PlatformException {
      rethrow;
    } catch (e, stack) {
      try {
        log.error('NativeBridge RPC failed: ${call.method}', e, stack);
      } catch (_) {
        // Log bean may not be initialized in unit tests.
      }
      throw PlatformException(
        code: 'BRIDGE_ERROR',
        message: e.toString(),
      );
    }
  }

  // ---------------------------------------------------------------------------
  // App & Bootstrap handlers
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _handleSetNativeMode(
    Map<String, dynamic> args,
  ) async {
    final bool enabled = args['enabled'] == true;
    _nativeMode = enabled;
    if (enabled) {
      _flutterActivationComplete = false;
    } else {
      if (!_flutterActivationComplete) {
        // Publish the shared future before invoking either activation callback.
        final Future<void> activation =
            _pendingFlutterActivation ??= Future<void>.microtask(_activateFlutterUi);
        try {
          await activation;
        } finally {
          if (identical(_pendingFlutterActivation, activation)) {
            _pendingFlutterActivation = null;
          }
        }
      }
      await _reapplyFlutterSideEffects();
    }
    return <String, dynamic>{
      'nativeMode': _nativeMode,
      'flutterUiMounted': _flutterUiMounted,
    };
  }

  Future<void> _reapplyFlutterSideEffects() async {
    if (_nativeMode) {
      return;
    }
    await styleSetting.reapplyFlutterPresentation();
    try {
      relayout();
    } catch (error, stack) {
      try {
        log.warning('Relayout after leaving native mode failed', error, true);
        log.trace(stack);
      } catch (_) {}
    }
    AppleNativeShellService.instance.forceSync();
  }

  Future<Map<String, dynamic>> _handleSaveWindowGeometry(
    Map<String, dynamic> args,
  ) async {
    try {
      await windowService.saveReportedGeometry(
        width: (args['width'] as num?)?.toDouble(),
        height: (args['height'] as num?)?.toDouble(),
        maximized: args['maximized'] is bool ? args['maximized'] as bool : null,
        fullScreen: args['fullScreen'] is bool ? args['fullScreen'] as bool : null,
      );
    } catch (error, stack) {
      try {
        log.warning('Saving native window geometry failed', error, true);
        log.trace(stack);
      } catch (_) {}
    }
    return <String, dynamic>{'ok': true};
  }

  Future<void> _activateFlutterUi() async {
    if (_nativeMode) {
      return;
    }
    await _prepareFlutterWindowCallback?.call();
    if (_nativeMode) {
      return;
    }
    final mount = _mountFlutterUiCallback;
    if (!_flutterUiMounted && mount != null) {
      await mount();
      _flutterUiMounted = true;
    }
    _flutterActivationComplete = !_nativeMode;
  }

  Future<Map<String, dynamic>> _handleSetAppleVisualStyle(
    Map<String, dynamic> args,
  ) async {
    final bool enabled = args['enabled'] == true;
    final bool preferNative =
        args['preferNativeUI'] is bool ? args['preferNativeUI'] as bool : enabled;
    await styleSetting.saveUiPresentationMode(
      appleVisualStyle: enabled,
      preferNativeAppleUI: preferNative,
    );
    return <String, dynamic>{
      'appleVisualStyle': styleSetting.appleVisualStyle.value,
      'preferNativeAppleUI': styleSetting.preferNativeAppleUI.value,
      'useNativeAppleUI': styleSetting.shouldUseNativeAppleUI,
    };
  }

  Future<Map<String, dynamic>> _handleSetThemeMode(
    Map<String, dynamic> args,
  ) async {
    final ThemeMode mode = parseBridgeThemeMode(args['themeMode']);
    await styleSetting.saveThemeMode(mode);
    return <String, dynamic>{
      'themeMode': themeModeToBridgeString(styleSetting.themeMode.value),
    };
  }

  Map<String, dynamic> _handleGetLocalizedStrings(Map<String, dynamic> args) {
    final String localeKey = preferenceSetting.locale.value.toString();
    final Map<String, Map<String, String>> allTranslations = LocaleText().keys;
    final Map<String, String> fallback =
        allTranslations['en_US'] ?? const <String, String>{};
    final Map<String, String> active = allTranslations[localeKey] ?? fallback;

    final Object? requestedKeys = args['keys'];
    final Map<String, String> strings = <String, String>{};
    if (requestedKeys is List && requestedKeys.isNotEmpty) {
      for (final Object? rawKey in requestedKeys) {
        if (rawKey == null) {
          continue;
        }
        final String key = rawKey.toString();
        strings[key] = active[key] ?? fallback[key] ?? key;
      }
    } else {
      strings.addAll(fallback);
      strings.addAll(active);
    }

    return <String, dynamic>{
      'locale': localeKey,
      'strings': strings,
    };
  }

  Future<Map<String, dynamic>> _handleAppCheckUpdate(
    Map<String, dynamic> args,
  ) async {
    final String? channelRaw = args['channel']?.toString();
    final AppReleaseChannel? channelOverride =
        channelRaw == null ? null : AppReleaseChannel.parse(channelRaw);
    final bool force = args['force'] != false;
    final AppReleaseCheckResult result = await appReleaseCheckService.checkNow(
      force: force,
      channelOverride: channelOverride,
    );
    final GithubRelease? release = result.latestRelease;
    final AppReleasePlatform platform = currentAppReleasePlatform();
    final ({GithubReleaseAsset? full, GithubReleaseAsset? lite}) pair =
        release == null
            ? (full: null, lite: null)
            : matchedEditionAssets(
              release.assets,
              platform,
              desktopArchitecture: currentDesktopArchitecture(),
            );

    Future<Map<String, dynamic>?> encodeAsset(GithubReleaseAsset? asset) async {
      if (asset == null || release == null) {
        return null;
      }
      final bool downloaded = await isAppReleaseDownloaded(
        release.tagName,
        asset,
      );
      return <String, dynamic>{
        'name': asset.name,
        'sizeBytes': asset.sizeBytes,
        'downloadUrl': asset.downloadUrl,
        'downloaded': downloaded,
        'filePath': appReleaseTargetFile(release.tagName, asset).path,
      };
    }

    return <String, dynamic>{
      'ok': result.succeeded,
      'currentVersion': result.currentVersion,
      'latestVersion': release?.tagName,
      'hasUpdate': result.hasUpdate,
      'releasesUrl':
          release?.htmlUrl.isNotEmpty == true
              ? release!.htmlUrl
              : JHConsts.releasesUrl,
      'error': result.error,
      'channel': result.channel.name,
      'currentEdition': currentAppReleaseEdition().name,
      'releaseTitle': release?.title,
      'releaseNotes': release?.body,
      'publishedAt': release?.publishedAt,
      'isPrerelease': release?.isPrerelease,
      'fromCache': result.fromCache,
      'issuesUrl': appReleaseCheckService.buildFeedbackUrl(
        releaseTag: release?.tagName,
      ),
      'fullAsset': await encodeAsset(pair.full),
      'liteAsset': await encodeAsset(pair.lite),
    };
  }

  Future<Map<String, dynamic>> _handleAppReleaseDownloadAction(
    Map<String, dynamic> args,
  ) async {
    final String action = args['action']?.toString() ?? 'status';
    final String? tagName = args['tagName']?.toString();
    final String? assetName = args['assetName']?.toString();
    final int sizeBytes = (args['sizeBytes'] as num?)?.toInt() ?? 0;
    final String? downloadUrl = args['downloadUrl']?.toString();

    GithubReleaseAsset? asset;
    if (assetName != null &&
        assetName.isNotEmpty &&
        downloadUrl != null &&
        downloadUrl.isNotEmpty) {
      asset = GithubReleaseAsset(
        name: assetName,
        sizeBytes: sizeBytes,
        downloadUrl: downloadUrl,
      );
    }

    switch (action) {
      case 'start':
        if (tagName != null && asset != null) {
          unawaited(
            appReleaseDownloadService.start(
              tagName: tagName,
              asset: asset,
            ),
          );
        }
        break;
      case 'pause':
        await appReleaseDownloadService.pause();
        break;
      case 'resume':
        await appReleaseDownloadService.resume();
        break;
      case 'cancel':
        await appReleaseDownloadService.cancel();
        break;
      case 'delete':
        if (tagName != null && asset != null) {
          await appReleaseDownloadService.deletePackage(
            tagName: tagName,
            asset: asset,
          );
        }
        break;
      case 'openFolder':
        final String? filePath = args['filePath']?.toString();
        if (filePath != null && filePath.isNotEmpty) {
          await openContainingFolder(filePath);
        } else if (tagName != null && asset != null) {
          await openContainingFolder(
            appReleaseTargetFile(tagName, asset).path,
          );
        }
        break;
      case 'status':
      default:
        break;
    }

    return appReleaseDownloadService.statusJson(
      tagName: tagName,
      assetName: assetName,
    );
  }

  Map<String, dynamic> _handleInvokeSnackAction(Map<String, dynamic> args) {
    final String? actionId = args['actionId']?.toString();
    if (actionId == null || !_snackActions.containsKey(actionId)) {
      return <String, dynamic>{'invoked': false};
    }
    final VoidCallback? cb = _snackActions.remove(actionId);
    cb?.call();
    return <String, dynamic>{'invoked': cb != null};
  }

  // ---------------------------------------------------------------------------
  // Image resolution handler
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _handleResolveImagePath(
    Map<String, dynamic> args,
  ) async {
    final String url = args['url']?.toString() ?? '';
    Map<String, String>? headers;
    if (args['headers'] is Map) {
      headers = <String, String>{};
      (args['headers'] as Map).forEach((Object? k, Object? v) {
        if (k != null && v != null) {
          headers![k.toString()] = v.toString();
        }
      });
    }
    final int? galleryId = (args['galleryId'] as num?)?.toInt();
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    final bool forceRefresh = args['forceRefresh'] == true;

    final NativeImageResolveResult result =
        await imageResolver.resolveImagePath(
      url: url,
      headers: headers,
      galleryId: galleryId,
      pageIndex: pageIndex,
      forceRefresh: forceRefresh,
    );
    return result.toMap();
  }

  // ---------------------------------------------------------------------------
  // Gallery & Search handlers
  // ---------------------------------------------------------------------------

  bool _parseUseCacheIfAvailable(Map<String, dynamic> args) {
    return args['useCacheIfAvailable'] != false && args['forceRefresh'] != true;
  }

  Future<Map<String, dynamic>> _handleGalleryFetchList(
    Map<String, dynamic> args,
  ) async {
    final String source = (args['source']?.toString() ?? 'gallery').toLowerCase();
    final String? prevGid = args['prevGid']?.toString();
    final String? nextGid = args['nextGid']?.toString();
    final int pageIndex = (args['pageIndex'] as num?)?.toInt() ?? 0;
    final String? category = args['category']?.toString();
    final bool useCacheIfAvailable = _parseUseCacheIfAvailable(args);
    final Map<String, dynamic>? rawSearchConfig = args['searchConfig'] is Map
        ? coerceBridgeMap(args['searchConfig'])
        : null;

    if (source == 'history') {
      final bool timeline = args['timeline'] == true;
      if (timeline) {
        final int totalPages = await historyService.getTimelinePageCount();
        final List<
          ({GalleryHistoryModel model, DateTime lastReadTime, String readDate})
        > entries = await historyService.getTimelineEntriesByPageIndex(pageIndex);
        final bool hasMore = pageIndex + 1 < totalPages;
        return <String, dynamic>{
          'source': source,
          'galleries': entries
              .map(
                (entry) => galleryHistoryToBridgeMap(
                  entry.model,
                  lastReadTime: entry.lastReadTime,
                  readDate: entry.readDate,
                ),
              )
              .toList(),
          'prevGid': pageIndex > 0 ? (pageIndex - 1).toString() : null,
          'nextGid': hasMore ? (pageIndex + 1).toString() : null,
          'totalCount': null,
          'totalCountDisplay': null,
          'hasMore': hasMore,
        };
      }
      final int totalPages = await historyService.getPageCount();
      final List<({GalleryHistoryModel model, DateTime lastReadTime})> entries =
          await historyService.getEntriesByPageIndex(pageIndex);
      final bool hasMore = pageIndex + 1 < totalPages;
      return <String, dynamic>{
        'source': source,
        'galleries': entries
            .map(
              (entry) => galleryHistoryToBridgeMap(
                entry.model,
                lastReadTime: entry.lastReadTime,
              ),
            )
            .toList(),
        'prevGid': pageIndex > 0 ? (pageIndex - 1).toString() : null,
        'nextGid': hasMore ? (pageIndex + 1).toString() : null,
        'totalCount': null,
        'totalCountDisplay': null,
        'hasMore': hasMore,
      };
    }

    if (source == 'ranklist') {
      final RanklistType ranklistType =
          parseBridgeRanklistType(args['ranklistType']?.toString());
      final List<dynamic> result = await ehRequest.requestRanklistPage(
        ranklistType: ranklistType,
        pageNo: pageIndex,
        parser: EHSpiderParser.ranklistPage2GalleryPageInfo,
      );
      final List<Gallery> galleries =
          (result[0] as List).cast<Gallery>();
      await _translateGalleryListTagsIfNeeded(galleries);
      final int? prevPage = result[2] as int?;
      final int? nextPage = result[3] as int?;
      final int? parsedTotal = parseBridgeTotalCount(result[1]);
      return <String, dynamic>{
        'source': source,
        'galleries': galleries.map(galleryToBridgeMap).toList(),
        'prevGid': prevPage?.toString(),
        'nextGid': nextPage?.toString(),
        'totalCount': parsedTotal,
        'totalCountDisplay': parsedTotal?.toString(),
        'hasMore': nextPage != null,
      };
    }

    SearchType defaultType;
    switch (source) {
      case 'popular':
        defaultType = SearchType.popular;
        break;
      case 'favorite':
        defaultType = SearchType.favorite;
        break;
      case 'watched':
        defaultType = SearchType.watched;
        break;
      case 'search':
      case 'gallery':
      default:
        defaultType = SearchType.gallery;
        break;
    }

    final SearchConfig searchConfig;
    if (rawSearchConfig == null &&
        _listFilterSubConfigKey(source) != null) {
      final SearchConfig saved =
          await _loadSavedListSearchConfig(source, defaultType);
      searchConfig = category != null && category.trim().isNotEmpty
          ? parseBridgeSearchConfig(
              searchConfigToBridgeMap(saved),
              defaultSearchType: defaultType,
              categoryFilter: category,
            )
          : saved;
    } else {
      searchConfig = parseBridgeSearchConfig(
        rawSearchConfig,
        defaultSearchType: defaultType,
        categoryFilter: category,
      );
    }
    if (source == 'favorite') {
      if (args['favcat'] is num) {
        searchConfig.searchFavoriteCategoryIndex =
            (args['favcat'] as num).toInt();
      } else if (args.containsKey('favcat') && args['favcat'] == null) {
        searchConfig.searchFavoriteCategoryIndex = null;
      }
    }

    final String? rawRedirectUrl = args['redirectUrl']?.toString().trim();
    final String? redirectUrl =
        (rawRedirectUrl != null && rawRedirectUrl.isNotEmpty)
            ? rawRedirectUrl
            : null;

    final GalleryPageInfo pageInfo =
        await ehRequest.requestGalleryPage<GalleryPageInfo>(
      url: redirectUrl,
      prevGid: prevGid,
      nextGid: nextGid,
      searchConfig: searchConfig,
      useCacheIfAvailable: useCacheIfAvailable,
      parser: EHSpiderParser.galleryPage2GalleryPageInfo,
    );

    if (source == 'search' &&
        redirectUrl == null &&
        searchConfig.keyword != null &&
        searchConfig.keyword!.trim().isNotEmpty) {
      unawaited(searchHistoryService.writeHistory(searchConfig.keyword!.trim()));
    }

    await _translateGalleryListTagsIfNeeded(pageInfo.galleries);

    final String? totalCountDisplay = pageInfo.totalCount?.count;
    return <String, dynamic>{
      'source': source,
      'galleries': pageInfo.galleries.map(galleryToBridgeMap).toList(),
      'prevGid': pageInfo.prevGid,
      'nextGid': pageInfo.nextGid,
      'totalCount': parseBridgeTotalCount(totalCountDisplay),
      'totalCountDisplay': totalCountDisplay,
      'hasMore': pageInfo.nextGid != null,
    };
  }

  Future<Map<String, dynamic>> _handleGalleryFileSearch(
    Map<String, dynamic> args,
  ) async {
    final String imagePath = args['imagePath']?.toString().trim() ?? '';
    if (imagePath.isEmpty || !File(imagePath).existsSync()) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.fileSearch requires an existing imagePath',
      );
    }
    final String rawName = args['imageName']?.toString().trim() ?? '';
    final String imageName =
        rawName.isNotEmpty ? rawName : p.basename(imagePath);
    final String redirectUrl = await ehRequest.requestLookup<String>(
      imagePath: imagePath,
      imageName: imageName,
      parser: EHSpiderParser.imageLookup2RedirectUrl,
    );
    return <String, dynamic>{'redirectUrl': redirectUrl};
  }

  String? _listFilterSubConfigKey(String source) {
    switch (source) {
      case 'gallery':
        return 'GalleryPageLogic';
      case 'watched':
        return 'WatchedPageLogic';
      case 'favorite':
        return 'FavoritePageLogic';
      default:
        return null;
    }
  }

  SearchType _listFilterSearchType(String source) {
    switch (source) {
      case 'watched':
        return SearchType.watched;
      case 'favorite':
        return SearchType.favorite;
      case 'gallery':
      default:
        return SearchType.gallery;
    }
  }

  Future<SearchConfig> _loadSavedListSearchConfig(
    String source,
    SearchType defaultType,
  ) async {
    final String? primaryKey = _listFilterSubConfigKey(source);
    if (primaryKey == null) {
      return SearchConfig(searchType: defaultType);
    }
    try {
      String? raw = await localConfigService.read(
        configKey: ConfigEnum.searchConfig,
        subConfigKey: primaryKey,
      );
      if ((raw == null || raw.isEmpty) && source == 'gallery') {
        raw = await localConfigService.read(
          configKey: ConfigEnum.searchConfig,
          subConfigKey: 'DashboardPageLogic',
        );
      }
      if (raw != null && raw.isNotEmpty) {
        final Object? decoded = jsonDecode(raw);
        if (decoded is Map) {
          final SearchConfig config =
              SearchConfig.fromJson(coerceBridgeMap(decoded));
          config.searchType = defaultType;
          return config;
        }
      }
    } catch (_) {
      // Uninitialized localConfigService or malformed legacy JSON: use default.
    }
    return SearchConfig(searchType: defaultType);
  }

  Future<Map<String, dynamic>> _handleGetListFilter(
    Map<String, dynamic> args,
  ) async {
    final String source = (args['source']?.toString() ?? '').toLowerCase();
    if (_listFilterSubConfigKey(source) == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message:
            'gallery.getListFilter requires source in [gallery, watched, favorite]',
      );
    }
    final SearchConfig config = await _loadSavedListSearchConfig(
      source,
      _listFilterSearchType(source),
    );
    return <String, dynamic>{
      'source': source,
      'searchConfig': searchConfigToBridgeMap(config),
    };
  }

  Future<Map<String, dynamic>> _handleSaveListFilter(
    Map<String, dynamic> args,
  ) async {
    final String source = (args['source']?.toString() ?? '').toLowerCase();
    final String? primaryKey = _listFilterSubConfigKey(source);
    if (primaryKey == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message:
            'gallery.saveListFilter requires source in [gallery, watched, favorite]',
      );
    }
    final SearchType defaultType = _listFilterSearchType(source);
    final Map<String, dynamic>? rawConfig =
        args['searchConfig'] is Map ? coerceBridgeMap(args['searchConfig']) : null;
    SearchConfig config = parseBridgeSearchConfig(
      rawConfig,
      defaultSearchType: defaultType,
    );
    if (source == 'watched' || source == 'favorite') {
      config = config.copyWith(keyword: '', tags: []);
    }
    await localConfigService.write(
      configKey: ConfigEnum.searchConfig,
      subConfigKey: primaryKey,
      value: jsonEncode(config),
    );
    return <String, dynamic>{
      'ok': true,
      'source': source,
      'searchConfig': searchConfigToBridgeMap(config),
    };
  }

  Map<String, dynamic> _handleGetQuickSearches() {
    final List<Map<String, dynamic>> items = quickSearchService
        .quickSearchConfigs.entries
        .map(
          (MapEntry<String, SearchConfig> entry) => <String, dynamic>{
            'name': entry.key,
            'searchConfig': searchConfigToBridgeMap(entry.value),
          },
        )
        .toList();
    return <String, dynamic>{'items': items};
  }

  Map<String, dynamic> _handleGetSearchHistory() {
    final List<Map<String, dynamic>> items = searchHistoryService.histories
        .map(
          (history) => <String, dynamic>{
            'rawKeyword': history.rawKeyword,
            'translatedKeyword': history.translatedKeyword,
          },
        )
        .toList();
    return <String, dynamic>{'items': items};
  }

  Future<Map<String, dynamic>> _handleGetTagSuggestions(
    Map<String, dynamic> args,
  ) async {
    final String query = args['query']?.toString().trim() ?? '';
    final int limit = (args['limit'] as num?)?.toInt() ?? 20;
    if (query.isEmpty) {
      return <String, dynamic>{'items': const <Map<String, dynamic>>[]};
    }

    final List<TagAutoCompletionMatch> matches =
        await tagTranslationService.searchTags(query, limit: limit);
    return <String, dynamic>{
      'items': matches.map((m) => tagDataToBridgeMap(m.tagData)).toList(),
    };
  }

  Future<Map<String, dynamic>> _handleClearSearchHistory() async {
    await searchHistoryService.clearHistory();
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> _handleDeleteSearchHistoryItem(
    Map<String, dynamic> args,
  ) async {
    final String rawKeyword = args['rawKeyword']?.toString() ?? '';
    if (rawKeyword.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.deleteSearchHistoryItem requires rawKeyword',
      );
    }
    final matching = searchHistoryService.histories
        .where((h) => h.rawKeyword == rawKeyword)
        .toList();
    for (final item in matching) {
      await searchHistoryService.deleteHistory(item);
    }
    return <String, dynamic>{'ok': matching.isNotEmpty};
  }

  Future<Map<String, dynamic>> _handleClearHistory() async {
    await historyService.deleteAll();
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> _handleDeleteHistoryItem(
    Map<String, dynamic> args,
  ) async {
    final dynamic rawGid = args['gid'];
    final int? gid = rawGid is num
        ? rawGid.toInt()
        : int.tryParse(rawGid?.toString() ?? '');
    if (gid == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.deleteHistoryItem requires gid',
      );
    }
    final String? readDate = args['readDate']?.toString();
    final bool deleted = await historyService.delete(
      gid,
      readDate: (readDate != null && readDate.isNotEmpty) ? readDate : null,
    );
    return <String, dynamic>{'ok': deleted};
  }

  Future<Map<String, dynamic>> _handleSaveQuickSearch(
    Map<String, dynamic> args,
  ) async {
    final String name = args['name']?.toString().trim() ?? '';
    if (name.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.saveQuickSearch requires non-empty name',
      );
    }
    final Map<String, dynamic>? rawConfig = args['searchConfig'] is Map
        ? coerceBridgeMap(args['searchConfig'])
        : null;
    final SearchConfig config = parseBridgeSearchConfig(rawConfig);
    await quickSearchService.addQuickSearch(name, config);
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> _handleDeleteQuickSearch(
    Map<String, dynamic> args,
  ) async {
    final String name = args['name']?.toString().trim() ?? '';
    if (name.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.deleteQuickSearch requires non-empty name',
      );
    }
    final bool existed = quickSearchService.quickSearchConfigs.containsKey(name);
    if (existed) {
      await quickSearchService.removeQuickSearch(name);
    }
    return <String, dynamic>{'ok': existed};
  }

  // ---------------------------------------------------------------------------
  // Details handlers
  // ---------------------------------------------------------------------------

  String _resolveGalleryUrl(Map<String, dynamic> args) {
    final String? explicitUrl = args['galleryUrl']?.toString();
    if (explicitUrl != null && explicitUrl.isNotEmpty) {
      return explicitUrl;
    }
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    if (gid == null || token == null || token.length != 10) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'Requires valid galleryUrl or (gid, 10-char token)',
      );
    }
    final GalleryUrl galleryUrl = GalleryUrl(
      isEH: ehSetting.site.value == 'EH',
      gid: gid,
      token: token,
    );
    return galleryUrl.url;
  }

  Future<void> _translateGalleryListTagsIfNeeded(
    List<Gallery> galleries,
  ) {
    return tagTranslationService.translateGalleryTagsIfNeeded(
      galleries.map((gallery) => gallery.tags),
    );
  }

  Future<Map<String, dynamic>> _handleDetailsFetch(
    Map<String, dynamic> args,
  ) async {
    final String galleryUrl = _resolveGalleryUrl(args);
    final bool useCacheIfAvailable = _parseUseCacheIfAvailable(args);
    final ({GalleryDetail galleryDetails, String apikey}) parsed =
        await ehRequest.requestDetailPage(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: 0,
      useCacheIfAvailable: useCacheIfAvailable,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    );
    if (parsed.apikey.isNotEmpty) {
      _galleryApikeyCache[parsed.galleryDetails.galleryUrl.gid] = parsed.apikey;
    }
    await tagTranslationService.translateTagsIfNeeded(parsed.galleryDetails.tags);
    try {
      unawaited(
        historyService.record(
          galleryDetail2GalleryHistoryModel(parsed.galleryDetails),
        ),
      );
    } catch (_) {
      // HistoryService / DB may not be initialized in isolated unit tests.
    }
    final Map<String, dynamic> map =
        galleryDetailToBridgeMap(parsed.galleryDetails);
    map['favoriteTagNames'] = List<String>.from(favoriteSetting.favoriteTagNames);
    map['totalAvailableCredits'] = accountPoolService.totalAvailableCredits;
    map['totalAvailableGp'] = accountPoolService.totalAvailableGp;
    map['preferredArchiveAccount'] = accountPoolService.preferredArchiveAccount;
    return map;
  }

  Future<Map<String, dynamic>> _handleDetailsFetchThumbnails(
    Map<String, dynamic> args,
  ) async {
    final String galleryUrl = _resolveGalleryUrl(args);
    final int pageIndex = (args['pageIndex'] as num?)?.toInt() ?? 0;
    final bool useCacheIfAvailable = _parseUseCacheIfAvailable(args);
    final List<GalleryThumbnail> thumbnails =
        await ehRequest.requestDetailPage<List<GalleryThumbnail>>(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: pageIndex,
      useCacheIfAvailable: useCacheIfAvailable,
      parser: EHSpiderParser.detailPage2Thumbnails,
    );
    return <String, dynamic>{
      'pageIndex': pageIndex,
      'thumbnails': thumbnails.map(thumbnailToBridgeMap).toList(),
    };
  }

  Future<Map<String, dynamic>> _handleDetailsFetchComments(
    Map<String, dynamic> args,
  ) async {
    final String galleryUrl = _resolveGalleryUrl(args);
    final bool useCacheIfAvailable = _parseUseCacheIfAvailable(args);
    final List<GalleryComment> comments =
        await ehRequest.requestDetailPage<List<GalleryComment>>(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: 0,
      useCacheIfAvailable: useCacheIfAvailable,
      parser: EHSpiderParser.detailPage2Comments,
    );
    return <String, dynamic>{
      'comments': comments.map(commentToBridgeMap).toList(),
    };
  }

  void _invalidateGalleryDetailCache(String galleryUrl) {
    try {
      unawaited(
        ehRequest.removeCacheByGalleryUrlAndPage(galleryUrl, 0).catchError(
          (_) {},
        ),
      );
    } catch (_) {
      // Cache manager may not be initialized in unit tests.
    }
  }

  Future<Map<String, dynamic>> _handleDetailsToggleFavorite(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    if (gid == null || token == null || token.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.toggleFavorite requires gid and token',
      );
    }
    if (!userSetting.hasLoggedIn()) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required to manage favorites',
      );
    }
    final int? favIndex = (args['favIndex'] as num?)?.toInt();
    final String note = args['note']?.toString() ?? '';
    final String galleryUrl = _resolveGalleryUrl(args);

    if (favIndex == null) {
      await ehRequest.requestRemoveFavorite(gid, token);
      _invalidateGalleryDetailCache(galleryUrl);
      return <String, dynamic>{
        'gid': gid,
        'isFavorite': false,
        'favoriteTagIndex': null,
        'favoriteTagName': null,
      };
    }

    if (favIndex < 0 || favIndex > 9) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.toggleFavorite favIndex must be between 0 and 9',
      );
    }

    await ehRequest.requestAddFavorite(gid, token, favIndex, note);
    favoriteSetting.incrementFavByIndex(favIndex);
    _invalidateGalleryDetailCache(galleryUrl);
    final String? tagName = favIndex >= 0 &&
            favIndex < favoriteSetting.favoriteTagNames.length
        ? favoriteSetting.favoriteTagNames[favIndex]
        : null;
    return <String, dynamic>{
      'gid': gid,
      'isFavorite': true,
      'favoriteTagIndex': favIndex,
      'favoriteTagName': tagName,
    };
  }

  Future<String> _resolveGalleryApikey(int gid, String galleryUrl) async {
    final String? cached = _galleryApikeyCache[gid];
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }
    final ({GalleryDetail galleryDetails, String apikey}) parsed =
        await ehRequest.requestDetailPage(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: 0,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    );
    if (parsed.apikey.isEmpty) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Could not obtain gallery apikey (login required)',
      );
    }
    _galleryApikeyCache[gid] = parsed.apikey;
    return parsed.apikey;
  }

  Future<Map<String, dynamic>> _handleDetailsRate(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    final double? rating = (args['rating'] as num?)?.toDouble();
    final int? apiuid = userSetting.ipbMemberId.value;
    if (gid == null || token == null || token.isEmpty || rating == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.rate requires gid, token, and rating',
      );
    }
    if (apiuid == null) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required to rate a gallery',
      );
    }

    final String galleryUrl = _resolveGalleryUrl(args);
    final String apikey = await _resolveGalleryApikey(gid, galleryUrl);
    final int ehRating = (rating * 2).round().clamp(1, 10);

    final Map<String, dynamic> info =
        await ehRequest.requestSubmitRating<Map<String, dynamic>>(
      gid,
      token,
      apiuid,
      apikey,
      ehRating,
      EHSpiderParser.galleryRatingResponse2RatingInfo,
    );

    return <String, dynamic>{
      'gid': gid,
      'rating': (info['rating_avg'] as num?)?.toDouble() ?? rating,
      'ratingCount': (info['rating_cnt'] as num?)?.toInt(),
      'hasRated': true,
    };
  }

  Future<Map<String, dynamic>> _handleDetailsPostComment(
    Map<String, dynamic> args,
  ) async {
    final String content = args['content']?.toString().trim() ?? '';
    if (content.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.postComment requires non-empty content',
      );
    }
    final String galleryUrl = _resolveGalleryUrl(args);
    final String? errorMsg = await ehRequest.requestSendComment<String?>(
      galleryUrl: galleryUrl,
      content: content,
      parser: EHSpiderParser.sendComment2ErrorMsg,
    );
    return <String, dynamic>{
      'ok': errorMsg == null || errorMsg.isEmpty,
      'errorMessage': errorMsg,
    };
  }

  Future<Map<String, dynamic>> _handleDetailsVoteComment(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    final int? commentId = (args['commentId'] as num?)?.toInt();
    final bool isVoteUp = args['isVoteUp'] == true;
    final int? apiuid = userSetting.ipbMemberId.value;
    if (gid == null || token == null || token.isEmpty || commentId == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.voteComment requires gid, token, and commentId',
      );
    }
    if (apiuid == null) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required to vote on comments',
      );
    }

    final String galleryUrl = _resolveGalleryUrl(args);
    final String apikey = await _resolveGalleryApikey(gid, galleryUrl);

    final int? score = await ehRequest.voteComment<int?>(
      gid,
      token,
      apiuid,
      apikey,
      commentId,
      isVoteUp,
      parser: EHSpiderParser.votingCommentResponse2Score,
    );

    return <String, dynamic>{
      'commentId': commentId,
      'score': score,
      'votedUp': isVoteUp,
      'votedDown': !isVoteUp,
    };
  }

  Future<Map<String, dynamic>> _handleDetailsStartDownload(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    if (gid == null || token == null || token.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.startDownload requires gid and token',
      );
    }
    final String galleryUrl = _resolveGalleryUrl(args);
    final requestedGroup = args['group']?.toString().trim();
    final String group =
        requestedGroup != null && requestedGroup.isNotEmpty
            ? requestedGroup
            : downloadSetting.defaultGalleryGroup.value ??
                downloadSetting.preferredGalleryGroups
                    .where(galleryDownloadService.allGroups.contains)
                    .firstOrNull ??
                'default'.tr;

    if (galleryDownloadService.containGallery(gid)) {
      final GalleryDownloadInfo? existingInfo =
          galleryDownloadService.galleryDownloadInfos[gid];
      final String existingGroup = existingInfo?.group ?? group;
      if (existingInfo?.downloadProgress.downloadStatus == DownloadStatus.paused) {
        unawaited(galleryDownloadService.resumeDownloadGalleryByGid(gid));
        return <String, dynamic>{
          'started': true,
          'alreadyExists': false,
          'gid': gid,
          'group': existingGroup,
        };
      }
      return <String, dynamic>{
        'started': false,
        'alreadyExists': true,
        'gid': gid,
        'group': existingGroup,
      };
    }

    final bool downloadOriginal =
        args['downloadOriginal'] is bool
            ? args['downloadOriginal'] as bool
            : downloadSetting.downloadOriginalImageByDefault.value;

    String title = args['title']?.toString() ?? '';
    String category = args['category']?.toString() ?? 'Misc';
    int pageCount = (args['pageCount'] as num?)?.toInt() ?? 0;
    String? uploader;
    String publishTime = DateTime.now().toString();
    String tags = '';

    if (title.isEmpty || pageCount <= 0) {
      final ({GalleryDetail galleryDetails, String apikey}) parsed =
          await ehRequest.requestDetailPage(
        galleryUrl: galleryUrl,
        thumbnailsPageIndex: 0,
        parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
      );
      final GalleryDetail d = parsed.galleryDetails;
      title = title.isEmpty ? (d.japaneseTitle ?? d.rawTitle) : title;
      category = d.category;
      pageCount = d.pageCount;
      uploader = d.uploader;
      publishTime = d.publishTime;
      tags = tagMap2TagString(d.tags);
    }

    final GalleryDownloadRequest request = GalleryDownloadRequest(
      gid: gid,
      token: token,
      title: title,
      category: category,
      pageCount: pageCount,
      galleryUrl: galleryUrl,
      uploader: uploader,
      publishTime: publishTime,
      downloadOriginalImage: downloadOriginal,
      group: group,
      tags: tags,
      tagRefreshTime: DateTime.now().toString(),
    );

    if (lanSharingRuntime.isMobileOffloadActive) {
      final TrustedLanDevice? host = lanSharingRuntime.trustService
          .connectedOffloadPeer(
            permissions: const {LanSharePermission.downloads},
          );
      if (host == null) {
        throw PlatformException(
          code: 'LAN_HOST_REQUIRED',
          message: '移动端不本地存储下载内容，请先连接具备下载权限的局域网主机',
        );
      }
      final bool ok = await lanSharingRuntime.trustService
          .requestDownloadGallery(
            host.deviceId,
            LanRemoteDownloadRequest(
              gid: gid,
              token: token,
              galleryUrl: galleryUrl,
              title: title,
              category: category,
              pageCount: pageCount,
              uploader: uploader,
              publishTime: publishTime,
              tags:
                  tags.isEmpty
                      ? const <String>[]
                      : tags
                          .split(',')
                          .map((String s) => s.trim())
                          .where((String s) => s.isNotEmpty)
                          .toList(growable: false),
              downloadOriginalImage: downloadOriginal,
            ),
          );
      return <String, dynamic>{
        'started': ok,
        'remote': true,
        'hostName': host.displayName,
        'alreadyExists': false,
        'gid': gid,
        'group': group,
      };
    }

    unawaited(downloadSetting.saveRecentGalleryGroup(group));
    unawaited(galleryDownloadService.downloadGallery(request));
    return <String, dynamic>{
      'started': true,
      'alreadyExists': false,
      'gid': gid,
      'group': group,
    };
  }

  Future<Map<String, dynamic>> _handleDetailsStartArchiveDownload(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    if (gid == null || token == null || token.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.startArchiveDownload requires gid and token',
      );
    }
    final bool useArchiveBot = args['useArchiveBot'] == true;
    if (useArchiveBot && !archiveBotSetting.isReady) {
      throw PlatformException(
        code: 'ARCHIVE_BOT_NOT_READY',
        message: 'Archive Bot is not configured',
      );
    }
    if (!useArchiveBot &&
        !userSetting.hasLoggedIn() &&
        accountPoolService.pickArchiveSlot() == null) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required for official archive download',
      );
    }
    final String galleryUrl = _resolveGalleryUrl(args);
    final String? requestedGroup = args['group']?.toString().trim();
    final String? defaultArchiveGroup =
        downloadSetting.defaultArchiveGroup.value?.trim();
    final String group =
        requestedGroup != null && requestedGroup.isNotEmpty
            ? requestedGroup
            : (defaultArchiveGroup != null && defaultArchiveGroup.isNotEmpty
                ? defaultArchiveGroup
                : 'default'.tr);
    final bool isOriginal = args['isOriginal'] != false;

    if (archiveDownloadService.containArchive(gid)) {
      final ArchiveDownloadInfo? existingInfo =
          archiveDownloadService.archiveDownloadInfos[gid];
      final String existingGroup = existingInfo?.group ?? group;
      if (existingInfo?.archiveStatus == ArchiveStatus.paused) {
        unawaited(archiveDownloadService.resumeDownloadArchive(gid));
        return <String, dynamic>{
          'started': true,
          'alreadyExists': false,
          'gid': gid,
          'group': existingGroup,
        };
      }
      return <String, dynamic>{
        'started': false,
        'alreadyExists': true,
        'gid': gid,
        'group': existingGroup,
      };
    }

    final ({GalleryDetail galleryDetails, String apikey}) parsed =
        await ehRequest.requestDetailPage(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: 0,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    );
    final GalleryDetail d = parsed.galleryDetails;
    final String title =
        args['title']?.toString().isNotEmpty == true
            ? args['title'].toString()
            : (d.japaneseTitle ?? d.rawTitle);

    final ArchiveDownloadedData archive = ArchiveDownloadedData(
      gid: gid,
      token: token,
      title: title,
      category: d.category,
      pageCount: d.pageCount,
      galleryUrl: d.galleryUrl.url,
      uploader: d.uploader,
      size: 0,
      coverUrl: d.cover.url,
      publishTime: d.publishTime,
      archiveStatusCode: ArchiveStatus.unlocking.code,
      archivePageUrl: d.archivePageUrl,
      isOriginal: isOriginal,
      insertTime: DateTime.now().toString(),
      sortOrder: 0,
      groupName: group,
      tags: tagMap2TagString(d.tags),
      tagRefreshTime: DateTime.now().toString(),
      parseSource: useArchiveBot
          ? ArchiveParseSource.bot.code
          : ArchiveParseSource.official.code,
    );

    unawaited(archiveDownloadService.downloadArchive(archive));
    return <String, dynamic>{
      'started': true,
      'alreadyExists': false,
      'gid': gid,
      'group': group,
    };
  }

  Future<String> _resolveArchivePageUrlForHH(Map<String, dynamic> args) async {
    final String? direct = args['archivePageUrl']?.toString().trim();
    if (direct != null && direct.isNotEmpty) {
      return direct;
    }
    final String galleryUrl = _resolveGalleryUrl(args);
    final ({GalleryDetail galleryDetails, String apikey}) parsed =
        await ehRequest.requestDetailPage(
      galleryUrl: galleryUrl,
      thumbnailsPageIndex: 0,
      parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
    );
    return parsed.galleryDetails.archivePageUrl;
  }

  Future<Map<String, dynamic>> _handleDetailsGetHHInfo(
    Map<String, dynamic> args,
  ) async {
    if (!userSetting.hasLoggedIn()) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required for H@H download',
      );
    }
    final String archivePageUrl = await _resolveArchivePageUrlForHH(args);
    final GalleryHHInfo hhInfo = await ehRequest.get<GalleryHHInfo>(
      url: archivePageUrl,
      parser: EHSpiderParser.archivePage2HHInfo,
    );
    return <String, dynamic>{
      'archivePageUrl': archivePageUrl,
      'gpCount': hhInfo.gpCount,
      'creditCount': hhInfo.creditCount,
      'archives': hhInfo.archives
          .map(
            (a) => <String, dynamic>{
              'resolutionDesc': a.resolutionDesc,
              'resolution': a.resolution,
              'size': a.size,
              'cost': a.cost,
            },
          )
          .toList(),
    };
  }

  Future<Map<String, dynamic>> _handleDetailsStartHHDownload(
    Map<String, dynamic> args,
  ) async {
    if (!userSetting.hasLoggedIn()) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required for H@H download',
      );
    }
    final String resolution = args['resolution']?.toString().trim() ?? '';
    if (resolution.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.startHHDownload requires resolution',
      );
    }
    final String archivePageUrl = await _resolveArchivePageUrlForHH(args);
    final String result = await ehRequest.requestHHDownload<String>(
      url: archivePageUrl,
      resolution: resolution,
      parser: EHSpiderParser.downloadHHPage2Result,
    );
    return <String, dynamic>{'ok': true, 'message': result};
  }

  Future<Map<String, dynamic>> _handleDetailsGetTorrents(
    Map<String, dynamic> args,
  ) async {
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    if (gid == null || token == null || token.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.getTorrents requires gid and token',
      );
    }
    final List<GalleryTorrent> torrents =
        await ehRequest.requestTorrentPage<List<GalleryTorrent>>(
      gid,
      token,
      EHSpiderParser.torrentPage2GalleryTorrent,
    );
    final bool aria2Available = await torrentDownloadService.isAria2Available();
    return <String, dynamic>{
      'aria2Available': aria2Available,
      'torrents': torrents
          .map(
            (GalleryTorrent t) => <String, dynamic>{
              'title': t.title,
              'postTime': t.postTime,
              'size': t.size,
              'seeds': t.seeds,
              'peers': t.peers,
              'downloads': t.downloads,
              'uploader': t.uploader,
              'torrentUrl': t.torrentUrl,
              'magnetUrl': t.magnetUrl,
              'outdated': t.outdated,
            },
          )
          .toList(),
    };
  }

  Future<Map<String, dynamic>> _handleDetailsDownloadTorrentFile(
    Map<String, dynamic> args,
  ) async {
    final String torrentUrl = args['torrentUrl']?.toString().trim() ?? '';
    final String title = args['title']?.toString().trim() ?? '';
    if (torrentUrl.isEmpty || title.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'details.downloadTorrentFile requires torrentUrl and title',
      );
    }
    final int? gid = (args['gid'] as num?)?.toInt();
    final String filePath = await torrentDownloadService.downloadTorrentFile(
      torrentUrl: torrentUrl,
      title: title,
      galleryId: gid,
    );
    return <String, dynamic>{'ok': true, 'filePath': filePath};
  }

  Future<Map<String, dynamic>> _handleDetailsDownloadTorrentContent(
    Map<String, dynamic> args,
  ) async {
    final String title = args['title']?.toString().trim() ?? '';
    final String? torrentUrl = args['torrentUrl']?.toString().trim();
    final String? magnetUrl = args['magnetUrl']?.toString().trim();
    if (title.isEmpty ||
        ((torrentUrl == null || torrentUrl.isEmpty) &&
            (magnetUrl == null || magnetUrl.isEmpty))) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message:
            'details.downloadTorrentContent requires title and torrentUrl or magnetUrl',
      );
    }
    final int? gid = (args['gid'] as num?)?.toInt();
    final status = await torrentDownloadService.startTorrentContentDownload(
      title: title,
      torrentUrl: torrentUrl,
      magnetUrl: magnetUrl,
      galleryId: gid,
    );
    return <String, dynamic>{'ok': true, 'task': status.toBridgeMap()};
  }

  Future<Map<String, dynamic>> _handleTorrentListTasks() async {
    final bool aria2Available = await torrentDownloadService.isAria2Available();
    final tasks = await torrentDownloadService.listTasks();
    return <String, dynamic>{
      'aria2Available': aria2Available,
      'tasks': tasks.map((t) => t.toBridgeMap()).toList(),
    };
  }

  Future<Map<String, dynamic>> _handleTorrentControlTask(
    Map<String, dynamic> args,
  ) async {
    final String gid = args['gid']?.toString().trim() ?? '';
    final String action = args['action']?.toString().trim() ?? '';
    if (gid.isEmpty || action.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'torrent.controlTask requires gid and action',
      );
    }
    await torrentDownloadService.controlTask(gid, action);
    return <String, dynamic>{'ok': true};
  }

  // ---------------------------------------------------------------------------
  // Download summary handler
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> _handleDownloadGetSummary() async {
    final indices = await readProgressService.loadSavedReadIndices();
    final List<Map<String, dynamic>> galleries =
        galleryDownloadService.galleries
            .map(
              (gallery) => {
                ...downloadedGalleryToBridgeMap(gallery),
                'readIndex': indices[gallery.gid.toString()],
              },
            )
            .toList();

    final List<Map<String, dynamic>> archives = archiveDownloadService.archives
        .map(
          (ArchiveDownloadedData a) => downloadedArchiveToBridgeMap(
            a,
            archiveDownloadService.archiveDownloadInfos[a.gid],
          ),
        )
        .toList();

    final List<Map<String, dynamic>> localGalleries = localGalleryService
        .allGalleries
        .map(
          (LocalGallery g) => localGalleryToBridgeMap(
            g,
            isFromEHViewer:
                localGalleryService.gid2EHViewerGallery.values.contains(g),
          ),
        )
        .toList();

    List<Map<String, dynamic>> cachedGalleries = const <Map<String, dynamic>>[];
    try {
      await cachedGalleryService.refresh();
      final Duration retention = networkSetting.effectiveCacheImageExpireDuration;
      cachedGalleries =
          cachedGalleryService.entries
              .map(
                (CachedGalleryEntry entry) => cachedGalleryToBridgeMap(
                  entry,
                  retention: retention,
                ),
              )
              .toList();
    } on Object {
      // CachedGalleryService may not be initialized in isolated unit tests.
    }

    final Set<String> groups = <String>{
      ...galleryDownloadService.allGroups,
      ...archiveDownloadService.allGroups,
    };

    return <String, dynamic>{
      'galleries': galleries,
      'archives': archives,
      'localGalleries': localGalleries,
      'cachedGalleries': cachedGalleries,
      'groups': groups.toList(),
    };
  }

  Future<Map<String, dynamic>> _handleDownloadMaterializeCachedGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(
      args,
      NativeBridgeMethod.downloadMaterializeCachedGallery,
    );
    CachedGalleryEntry? match =
        cachedGalleryService.entries.firstWhereOrNull((e) => e.gid == gid);
    if (match == null) {
      await cachedGalleryService.refresh(force: true);
      match =
          cachedGalleryService.entries.firstWhereOrNull((e) => e.gid == gid);
    }
    if (match == null) {
      return <String, dynamic>{'ok': false, 'gid': gid};
    }
    final bool ok = await cachedGalleryService.materializeGallery(match);
    return <String, dynamic>{'ok': ok, 'gid': gid};
  }

  int _requireGid(Map<String, dynamic> args, String method) {
    final int? gid = (args['gid'] as num?)?.toInt();
    if (gid == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: '$method requires integer gid',
      );
    }
    return gid;
  }

  Future<Map<String, dynamic>> _handleDownloadPauseGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadPauseGallery);
    await galleryDownloadService.pauseDownloadGalleryByGid(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadResumeGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadResumeGallery);
    await galleryDownloadService.resumeDownloadGalleryByGid(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadRetryGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadRetryGallery);
    await galleryDownloadService.pauseDownloadGalleryByGid(gid);
    await galleryDownloadService.resumeDownloadGalleryByGid(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadReDownloadGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid =
        _requireGid(args, NativeBridgeMethod.downloadReDownloadGallery);
    await galleryDownloadService.reDownloadGalleryByGid(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadDeleteGallery(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadDeleteGallery);
    final bool deleteImages = args['deleteImages'] != false;
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[gid];
    if (info != null) {
      await galleryDownloadService.deleteGallery(
        info,
        deleteImages: deleteImages,
      );
    }
    return <String, dynamic>{'ok': info != null, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadChangeGalleryGroup(
    Map<String, dynamic> args,
  ) async {
    final int gid =
        _requireGid(args, NativeBridgeMethod.downloadChangeGalleryGroup);
    final String group = args['group']?.toString().trim() ?? '';
    if (group.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'download.changeGalleryGroup requires non-empty group',
      );
    }
    final bool ok = await galleryDownloadService.updateGroupByGid(gid, group);
    return <String, dynamic>{'ok': ok, 'gid': gid, 'group': group};
  }

  Map<String, dynamic> _handleDownloadGetGroups() {
    final List<String> galleryGroups =
        List<String>.from(galleryDownloadService.allGroups);
    final List<String> archiveGroups =
        List<String>.from(archiveDownloadService.allGroups);
    final List<String> allGroups = <String>{
      ...galleryGroups,
      ...archiveGroups,
    }.toList();
    return <String, dynamic>{
      'galleryGroups': galleryGroups,
      'archiveGroups': archiveGroups,
      'allGroups': allGroups,
    };
  }

  Future<Map<String, dynamic>> _handleDownloadPauseAll() async {
    await galleryDownloadService.pauseAllDownloadGallery();
    await archiveDownloadService.pauseAllDownloadArchive();
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> _handleDownloadResumeAll() async {
    await galleryDownloadService.resumeAllDownloadGallery();
    await archiveDownloadService.resumeAllDownloadArchive();
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> _handleDownloadPauseArchive(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadPauseArchive);
    await archiveDownloadService.pauseDownloadArchive(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadResumeArchive(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadResumeArchive);
    await archiveDownloadService.resumeDownloadArchive(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadDeleteArchive(
    Map<String, dynamic> args,
  ) async {
    final int gid = _requireGid(args, NativeBridgeMethod.downloadDeleteArchive);
    await archiveDownloadService.deleteArchive(gid);
    return <String, dynamic>{'ok': true, 'gid': gid};
  }

  Future<Map<String, dynamic>> _handleDownloadRefreshLocalGalleries() async {
    await localGalleryService.refreshLocalGalleries();
    return <String, dynamic>{
      'ok': true,
      'count': localGalleryService.allGalleries.length,
    };
  }

  Map<String, dynamic> _handleDownloadSearchDownloads(
    Map<String, dynamic> args,
  ) {
    final String query = (args['query']?.toString() ?? '').trim().toLowerCase();
    final String? groupFilter = args['group']?.toString();
    final String kind = (args['kind']?.toString() ?? 'all').toLowerCase();

    bool matchesText(Iterable<String?> fields) {
      if (query.isEmpty) {
        return true;
      }
      final List<String> terms = query
          .split(RegExp(r'\s+'))
          .where((t) => t.isNotEmpty)
          .toList();
      final String combined = fields
          .whereType<String>()
          .join(' ')
          .toLowerCase();
      return terms.every(combined.contains);
    }

    final List<Map<String, dynamic>> galleries =
        (kind == 'all' || kind == 'gallery')
            ? galleryDownloadService.galleries
                .where((GalleryDownloadInfo info) {
                  if (groupFilter != null &&
                      groupFilter.isNotEmpty &&
                      info.group != groupFilter) {
                    return false;
                  }
                  return matchesText(<String?>[
                    info.title,
                    info.tags,
                    info.uploader,
                    info.category,
                    info.group,
                    info.gid.toString(),
                  ]);
                })
                .map(downloadedGalleryToBridgeMap)
                .toList()
            : <Map<String, dynamic>>[];

    final List<Map<String, dynamic>> archives =
        (kind == 'all' || kind == 'archive')
            ? archiveDownloadService.archives
                .where((ArchiveDownloadedData archive) {
                  final ArchiveDownloadInfo? info =
                      archiveDownloadService.archiveDownloadInfos[archive.gid];
                  final String effectiveGroup =
                      info?.group ?? archive.groupName;
                  if (groupFilter != null &&
                      groupFilter.isNotEmpty &&
                      effectiveGroup != groupFilter) {
                    return false;
                  }
                  return matchesText(<String?>[
                    archive.title,
                    archive.tags,
                    archive.uploader,
                    archive.category,
                    effectiveGroup,
                    archive.gid.toString(),
                  ]);
                })
                .map(
                  (ArchiveDownloadedData archive) =>
                      downloadedArchiveToBridgeMap(
                    archive,
                    archiveDownloadService.archiveDownloadInfos[archive.gid],
                  ),
                )
                .toList()
            : <Map<String, dynamic>>[];

    final List<Map<String, dynamic>> localGalleries =
        (kind == 'all' || kind == 'local')
            ? localGalleryService.allGalleries
                .where((LocalGallery g) {
                  return matchesText(<String?>[g.title, g.path]);
                })
                .map(
                  (LocalGallery g) => localGalleryToBridgeMap(
                    g,
                    isFromEHViewer: localGalleryService
                        .gid2EHViewerGallery.values
                        .contains(g),
                  ),
                )
                .toList()
            : <Map<String, dynamic>>[];

    return <String, dynamic>{
      'galleries': galleries,
      'archives': archives,
      'localGalleries': localGalleries,
    };
  }

  // ---------------------------------------------------------------------------
  // Settings handlers
  // ---------------------------------------------------------------------------

  Map<String, dynamic> _safeDecodeConfig(String Function() encoder) {
    try {
      final dynamic decoded = jsonDecode(encoder());
      if (decoded is Map) {
        return coerceBridgeMap(decoded);
      }
    } catch (_) {}
    return <String, dynamic>{};
  }

  Map<String, dynamic> _handleSettingsGetSnapshot() {
    final Map<String, dynamic> styleMap =
        _safeDecodeConfig(styleSetting.toConfigString);
    styleMap['themeMode'] =
        themeModeToBridgeString(styleSetting.themeMode.value);
    styleMap['listMode'] = styleSetting.listMode.value.name;

    final Map<String, dynamic> userMap = <String, dynamic>{
      'hasLoggedIn': userSetting.hasLoggedIn(),
      'userName': userSetting.userName.value,
      'nickName': userSetting.nickName.value,
      'ipbMemberId': userSetting.ipbMemberId.value,
      'avatarImgUrl': userSetting.avatarImgUrl.value,
      'defaultFavoriteIndex': userSetting.defaultFavoriteIndex.value,
    };

    final Map<String, dynamic> securityMap = <String, dynamic>{
      'enableBlur': securitySetting.enableBlur.value,
      'enablePasswordAuth': securitySetting.enablePasswordAuth.value,
      'enableBiometricAuth': securitySetting.enableBiometricAuth.value,
      'enableAuthOnResume': securitySetting.enableAuthOnResume.value,
      'hideImagesInAlbum': securitySetting.hideImagesInAlbum.value,
      'supportBiometricAuth': securitySetting.supportBiometricAuth,
    };

    return <String, dynamic>{
      'style': styleMap,
      'preference': _safeDecodeConfig(preferenceSetting.toConfigString),
      'site': _safeDecodeConfig(siteSetting.toConfigString),
      'eh': _safeDecodeConfig(ehSetting.toConfigString),
      'network': _safeDecodeConfig(networkSetting.toConfigString)
        ..remove('proxyPassword'),
      'download': _safeDecodeConfig(downloadSetting.toConfigString),
      'read': _safeDecodeConfig(readSetting.toConfigString),
      'security': securityMap,
      'user': userMap,
    };
  }

  static const Set<String> _reactiveObservedSettingKeys = <String>{
    'style.appleVisualStyle',
    'style.preferNativeAppleUI',
    'style.themeMode',
    'style.listMode',
    'preference.locale',
    'eh.site',
    'security.enableBlur',
    'security.enableBiometricAuth',
    'security.enablePasswordAuth',
    'security.enableAuthOnResume',
  };

  Future<Map<String, dynamic>> _handleSettingsUpdateDetailedSection(
    Map<String, dynamic> args,
  ) async {
    final Map<String, Object?> previousSecurityValues = <String, Object?>{
      'enableBlur': securitySetting.enableBlur.value,
      'enableBiometricAuth': securitySetting.enableBiometricAuth.value,
      'enablePasswordAuth': securitySetting.enablePasswordAuth.value,
      'enableAuthOnResume': securitySetting.enableAuthOnResume.value,
    };
    final Map<String, dynamic> result =
        await v3Handlers.handleSettingsUpdateDetailedSection(args);
    if (args['section']?.toString() == 'security') {
      final List<String> updatedKeys =
          (result['updatedKeys'] as List<dynamic>? ?? const <dynamic>[])
              .map((dynamic e) => e.toString())
              .toList();
      final Map<String, dynamic> values = args['values'] is Map
          ? Map<String, dynamic>.from(args['values'] as Map)
          : const <String, dynamic>{};
      for (final String key in updatedKeys) {
        final bool workerAlreadyEmitted = _workers.isNotEmpty &&
            previousSecurityValues.containsKey(key) &&
            _readObservedSettingValue('security', key) !=
                previousSecurityValues[key];
        if (!workerAlreadyEmitted) {
          // Never echo a raw PIN through the settings.changed payload.
          _emitSecuritySettingChanged(key, key == 'password' ? null : values[key]);
        }
      }
    }
    return result;
  }

  Future<Map<String, dynamic>> _handleSettingsUpdate(
    Map<String, dynamic> args,
  ) async {
    final String section = args['section']?.toString() ?? '';
    final String key = args['key']?.toString() ?? '';
    final Object? value = args['value'];

    final bool observedByWorker = _workers.isNotEmpty &&
        _reactiveObservedSettingKeys.contains('$section.$key');
    final Object? previousObservedValue =
        observedByWorker ? _readObservedSettingValue(section, key) : null;

    bool updated = false;

    switch (section) {
      case 'style':
        updated = await _updateStyleSetting(key, value);
        break;
      case 'preference':
        updated = await _updatePreferenceSetting(key, value);
        break;
      case 'eh':
        updated = await _updateEHSetting(key, value);
        break;
      case 'network':
        updated = await _updateNetworkSetting(key, value);
        break;
      case 'read':
        updated = await _updateReadSetting(key, value);
        break;
      case 'security':
        updated = await _updateSecuritySetting(key, value);
        break;
      default:
        throw PlatformException(
          code: 'INVALID_SECTION',
          message: 'Unsupported settings section: $section',
        );
    }

    if (!updated) {
      throw PlatformException(
        code: 'INVALID_KEY',
        message: 'Unsupported setting key: $section.$key',
      );
    }

    // Reactive `ever(...)` workers already emit `settings.changed` when an
    // observed Rx value changes. Only emit here for non-observed keys (or if
    // workers are not yet attached / the value did not change).
    final bool workerAlreadyEmitted = observedByWorker &&
        _readObservedSettingValue(section, key) != previousObservedValue;
    if (!workerAlreadyEmitted) {
      emitEvent(NativeBridgeEvent.settingsChanged, <String, dynamic>{
        'section': section,
        'key': key,
        'value': value,
        'bootstrapState': buildBootstrapState(),
      });
    }

    return <String, dynamic>{
      'ok': true,
      'section': section,
      'key': key,
      'value': value,
    };
  }

  Object? _readObservedSettingValue(String section, String key) {
    switch ('$section.$key') {
      case 'style.appleVisualStyle':
        return styleSetting.appleVisualStyle.value;
      case 'style.preferNativeAppleUI':
        return styleSetting.preferNativeAppleUI.value;
      case 'style.themeMode':
        return styleSetting.themeMode.value;
      case 'style.listMode':
        return styleSetting.listMode.value;
      case 'preference.locale':
        return preferenceSetting.locale.value;
      case 'eh.site':
        return ehSetting.site.value;
      case 'security.enableBlur':
        return securitySetting.enableBlur.value;
      case 'security.enableBiometricAuth':
        return securitySetting.enableBiometricAuth.value;
      case 'security.enablePasswordAuth':
        return securitySetting.enablePasswordAuth.value;
      case 'security.enableAuthOnResume':
        return securitySetting.enableAuthOnResume.value;
      default:
        return null;
    }
  }

  Future<bool> _updateStyleSetting(String key, Object? value) async {
    switch (key) {
      case 'appleVisualStyle':
        await styleSetting.saveAppleVisualStyle(value == true);
        return true;
      case 'preferNativeAppleUI':
        await styleSetting.savePreferNativeAppleUI(value == true);
        return true;
      case 'themeMode':
        await styleSetting.saveThemeMode(parseBridgeThemeMode(value));
        return true;
      case 'listMode':
        if (value is String) {
          for (final ListMode mode in ListMode.values) {
            if (mode.name == value) {
              await styleSetting.saveListMode(mode);
              return true;
            }
          }
        } else if (value is int &&
            value >= 0 &&
            value < ListMode.values.length) {
          await styleSetting.saveListMode(ListMode.values[value]);
          return true;
        }
        return false;
      case 'moveCover2RightSide':
        await styleSetting.saveMoveCover2RightSide(value == true);
        return true;
      default:
        return false;
    }
  }

  Future<bool> _updatePreferenceSetting(String key, Object? value) async {
    switch (key) {
      case 'locale':
        if (value is String) {
          await preferenceSetting.saveLanguage(localeCode2Locale(value));
          return true;
        }
        return false;
      case 'enableTagZHTranslation':
        await preferenceSetting.saveEnableTagZHTranslation(value == true);
        return true;
      case 'showAllGalleryTitles':
        await preferenceSetting.saveShowAllGalleryTitles(value == true);
        return true;
      case 'showComments':
        await preferenceSetting.saveShowComments(value == true);
        return true;
      case 'showAllComments':
        await preferenceSetting.saveShowAllComments(value == true);
        return true;
      case 'showUtcTime':
        await preferenceSetting.saveShowUtcTime(value == true);
        return true;
      case 'showR18GImageDirectly':
        await preferenceSetting.saveShowR18GImageDirectly(value == true);
        return true;
      default:
        return false;
    }
  }

  Future<bool> _updateEHSetting(String key, Object? value) async {
    switch (key) {
      case 'site':
        final String site = value?.toString().toUpperCase() ?? 'EH';
        if (site == 'EH' || site == 'EX') {
          await ehSetting.saveSite(site);
          return true;
        }
        return false;
      case 'redirect2Eh':
        await ehSetting.saveRedirect2Eh(value == true);
        return true;
      default:
        return false;
    }
  }

  Future<bool> _updateNetworkSetting(String key, Object? value) async {
    switch (key) {
      case 'enableDomainFronting':
        await networkSetting.saveEnableDomainFronting(value == true);
        return true;
      case 'enableSmartCache':
        await networkSetting.saveEnableSmartCache(value == true);
        return true;
      case 'connectTimeout':
        if (value is num) {
          await networkSetting.saveConnectTimeout(value.toInt());
          return true;
        }
        return false;
      case 'receiveTimeout':
        if (value is num) {
          await networkSetting.saveReceiveTimeout(value.toInt());
          return true;
        }
        return false;
      default:
        return false;
    }
  }

  Future<bool> _updateReadSetting(String key, Object? value) async {
    switch (key) {
      case 'enableImmersiveMode':
        await readSetting.saveEnableImmersiveMode(value == true);
        return true;
      case 'keepScreenAwakeWhenReading':
        await readSetting.saveKeepScreenAwakeWhenReading(value == true);
        return true;
      case 'showThumbnails':
        await readSetting.saveShowThumbnails(value == true);
        return true;
      case 'showStatusInfo':
        await readSetting.saveShowStatusInfo(value == true);
        return true;
      default:
        return false;
    }
  }

  Future<bool> _updateSecuritySetting(String key, Object? value) async {
    switch (key) {
      case 'enableBlur':
        await securitySetting.saveEnableBlur(value == true);
        return true;
      case 'enableBiometricAuth':
        await securitySetting.saveEnableBiometricAuth(value == true);
        return true;
      case 'enableAuthOnResume':
        await securitySetting.saveEnableAuthOnResume(value == true);
        return true;
      default:
        return false;
    }
  }

  void dispose() {
    readerSessionManager.closeAllSessions();
    for (final Worker worker in _workers) {
      worker.dispose();
    }
    _workers.clear();
    _downloadProgressTimer?.cancel();
    _downloadProgressTimer = null;
    _lanPairingListenerDisposer?.call();
    _lanPairingListenerDisposer = null;
    _lanAuthorizationListenerDisposer?.call();
    _lanAuthorizationListenerDisposer = null;
    _historyListenerDisposer?.call();
    _historyListenerDisposer = null;
    _emittedPairingRequestIds.clear();
    if (_initialized) {
      _methodChannel.setMethodCallHandler(null);
      _initialized = false;
    }
  }
}
