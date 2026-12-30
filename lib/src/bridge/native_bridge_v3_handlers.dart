import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:get/get_utils/src/extensions/internacionalization.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/consts/eh_consts.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/image_route_service.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/archive_bot_response/archive_bot_response.dart';
import 'package:jhentai/src/model/config.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/jh_response/jh_response.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/network/archive_bot_request.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/jh_request.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/remote_super_resolve_tasks.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/cloud_service.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart'
    hide SuperResolutionEngine;
import 'package:jhentai/src/service/engine/engine_contract.dart'
    as engine_contract show SuperResolutionEngine, EngineTask, ImageProcessingRequest;
import 'package:jhentai/src/service/engine/engine_registry.dart';
import 'package:jhentai/src/service/engine/gguf_model_store.dart';
import 'package:jhentai/src/service/engine/fish_audio_host_probe.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/inference/native_image_decoder.dart';
import 'package:jhentai/src/service/inference/hdrtvnet_color.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/lan_compute_protocol.dart';
import 'package:jhentai/src/service/lan_compute_runtime.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/inference/onnx_whisper_asr_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart'
    show ProxyLane, ProxyNode;
import 'package:jhentai/src/service/proxy_core/proxy_exit_checker.dart';
import 'package:jhentai/src/service/proxy_core/proxy_subscription_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as path;
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/color_util.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/jh_response_parser.dart';
import 'package:jhentai/src/utils/locale_util.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:retry/retry.dart';

typedef NativeBridgeEventEmitter =
    void Function(String type, Map<String, dynamic> payload);

/// Modular v3/v4 RPC handlers covering Account/Auth, EH Tag Sets, Blocking
/// Rules, Network/Proxy, Full LAN Sharing & Handoff, Extra Scan Paths,
/// Archive Bot, AI Model Download & Config, Cloud Sync, Logs, Detailed
/// Settings sections, and Image-Page Deep Links.
class NativeBridgeV3Handlers {
  final LanSharingRuntime? _lanRuntime;
  LanSharingRuntime get _runtime => _lanRuntime ?? lanSharingRuntime;
  bool get _isLanClient =>
      advancedSetting.enableLanSharing.value &&
      !advancedSetting.lanServerMode.value;
  Future<int>? _cacheMigration;

  final Future<List<ReaderBookmark>> Function()? bookmarkRowsLoader;
  final Future<Map<String, dynamic>?> Function(String)? bookmarkMetadataLoader;

  final Future<Directory?> Function()? _logsDirectoryProvider;
  NativeBridgeEventEmitter? _eventEmitter;

  /// Active model downloads & progress (`modelId -> 0.0..1.0`).
  final Map<String, double> _activeModelDownloads = <String, double>{};

  /// Active model download live telemetry (`modelId -> stats map`).
  final Map<String, Map<String, dynamic>> _activeModelDownloadStats =
      <String, Map<String, dynamic>>{};

  String _formatBytesCompact(int bytes) {
    if (bytes <= 0) return '0 B';
    const double kb = 1024.0;
    const double mb = kb * 1024.0;
    const double gb = mb * 1024.0;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(1)} MB';
    if (bytes >= kb) return '${(bytes / kb).toStringAsFixed(0)} KB';
    return '$bytes B';
  }

  String _formatSpeedCompact(double bps) {
    if (bps <= 0) return '';
    const double kb = 1024.0;
    const double mb = kb * 1024.0;
    if (bps >= mb) return '${(bps / mb).toStringAsFixed(1)} MB/s';
    if (bps >= kb) return '${(bps / kb).toStringAsFixed(0)} KB/s';
    return '${bps.toStringAsFixed(0)} B/s';
  }

  void _emitThrottledModelProgress({
    required String id,
    required String area,
    required double progress,
    required int receivedBytes,
    required int totalBytes,
    double? speedOverride,
  }) {
    final int nowMs = DateTime.now().millisecondsSinceEpoch;
    final Map<String, dynamic> prev =
        _activeModelDownloadStats[id] ?? <String, dynamic>{};
    final int lastMs = (prev['lastEmitMs'] as int?) ?? 0;
    final int lastBytes = (prev['lastSpeedBytes'] as int?) ?? receivedBytes;
    final int lastSpeedMs = (prev['lastSpeedMs'] as int?) ?? nowMs;
    double speedBps = (prev['speedBytesPerSecond'] as double?) ?? 0.0;

    if (speedOverride != null && speedOverride >= 0) {
      speedBps =
          speedBps == 0 ? speedOverride : speedBps * 0.6 + speedOverride * 0.4;
      prev['lastSpeedBytes'] = receivedBytes;
      prev['lastSpeedMs'] = nowMs;
    } else if (nowMs - lastSpeedMs >= 200) {
      final double elapsed = (nowMs - lastSpeedMs) / 1000.0;
      final int delta = receivedBytes - lastBytes;
      if (delta >= 0 && elapsed > 0) {
        final double instant = delta / elapsed;
        speedBps = speedBps == 0 ? instant : speedBps * 0.7 + instant * 0.3;
      }
      prev['lastSpeedBytes'] = receivedBytes;
      prev['lastSpeedMs'] = nowMs;
    }

    prev['verifying'] = false;
    prev['progress'] = progress;
    prev['receivedBytes'] = receivedBytes;
    prev['totalBytes'] = totalBytes;
    prev['speedBytesPerSecond'] = speedBps;
    _activeModelDownloads[id] = progress;
    _activeModelDownloadStats[id] = prev;

    if (nowMs - lastMs < 300) {
      return;
    }
    prev['lastEmitMs'] = nowMs;
    _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
      'id': id,
      'area': area,
      'progress': progress,
      'status': 'downloading',
      'error': null,
      'receivedBytes': receivedBytes,
      'totalBytes': totalBytes,
      'speedBytesPerSecond': speedBps,
    });
  }

  final Set<String> _cancelledModelDownloads = <String>{};

  /// Why the last runtime installation for a voice model failed.
  final Map<String, String> _voiceRuntimeErrors = <String, String>{};

  /// Downloads a voice model and what it needs to run. For a model that is
  /// already installed only the missing runtime is added.
  Future<void> _downloadVoiceModel(FishAudioModelDescriptor model) async {
    const String area = 'voice';
    final String id = model.id;
    final FishAudioModelStore store = FishAudioModelStore.instance;
    _voiceRuntimeErrors.remove(id);
    try {
      if (await store.installState(id) != ModelInstallState.ready) {
        await store.download(
          id,
          preferDomesticMirror: fishAudioSetting.preferDomesticMirror.value,
          bypassProxyForMirror: fishAudioSetting.bypassProxyForMirror.value,
          threads: fishAudioSetting.downloadThreads.value,
          autoConfigure: true,
          endpointUrl: fishAudioSetting.endpointUrl.value,
          onVerifying: () => _emitModelVerifying(id, area),
          onProgress: (FishAudioDownloadProgress p) {
            _emitThrottledModelProgress(
              id: id,
              area: area,
              progress: p.fraction.clamp(0.0, 0.99),
              receivedBytes: p.receivedBytes,
              totalBytes: p.totalBytes,
              speedOverride: p.speedBytesPerSecond,
            );
          },
        );
        await fishAudioSetting.saveSelectedModelId(id);
        await fishAudioSetting.saveEnabled(true);
      }
    } on Object catch (error) {
      _emitModelDownloadEnded(id, area, error);
      return;
    }
    try {
      await store.ensureRuntime(
        model,
        endpointUrl: fishAudioSetting.endpointUrl.value,
        preferDomesticMirror: fishAudioSetting.preferDomesticMirror.value,
        bypassProxyForMirror: fishAudioSetting.bypassProxyForMirror.value,
        onProgress:
            (double? fraction) => _emitVoiceRuntimeProgress(id, fraction),
      );
    } on Object catch (error) {
      // The model itself is fine, so this is not a failed download.
      if (!_cancelledModelDownloads.contains(id)) {
        _voiceRuntimeErrors[id] = error.toString();
        log.warning('Voice runtime installation failed: $error');
      }
    }
    _cancelledModelDownloads.remove(id);
    _activeModelDownloads.remove(id);
    _activeModelDownloadStats.remove(id);
    _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
      'id': id,
      'area': area,
      'progress': 1.0,
      'status': 'installed',
      'error': null,
    });
  }

  void _emitVoiceRuntimeProgress(String id, double? fraction) {
    final Map<String, dynamic> stats =
        _activeModelDownloadStats[id] ??= <String, dynamic>{};
    // The download is small; most of the time goes into the set-up after it.
    final double progress = fraction == null ? 0.5 : fraction * 0.5;
    if (stats['installingRuntime'] == true &&
        progress - (_activeModelDownloads[id] ?? 0) < 0.01) {
      return;
    }
    stats['installingRuntime'] = true;
    stats['verifying'] = false;
    stats['speedBytesPerSecond'] = 0.0;
    _activeModelDownloads[id] = progress;
    _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
      'id': id,
      'area': 'voice',
      'progress': progress,
      'status': 'installing_runtime',
      'error': null,
    });
  }

  /// Hashing a large file takes a while after its last byte arrived.
  void _emitModelVerifying(String id, String area) {
    final Map<String, dynamic> stats =
        _activeModelDownloadStats[id] ??= <String, dynamic>{};
    if (stats['verifying'] == true) {
      return;
    }
    stats['verifying'] = true;
    stats['speedBytesPerSecond'] = 0.0;
    _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
      'id': id,
      'area': area,
      'progress': _activeModelDownloads[id] ?? 0.0,
      'status': 'verifying',
      'error': null,
    });
  }

  /// A cancelled download is not a failure.
  void _emitModelDownloadEnded(String id, String area, Object error) {
    final bool cancelled = _cancelledModelDownloads.remove(id);
    _activeModelDownloads.remove(id);
    _activeModelDownloadStats.remove(id);
    _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
      'id': id,
      'area': area,
      'progress': 0.0,
      'status': cancelled ? 'not_installed' : 'failed',
      'error': cancelled ? null : error.toString(),
    });
  }

  Future<Map<String, dynamic>> handleAICancelModelDownload(
    Map<String, dynamic> args,
  ) async {
    final String id = args['id']?.toString().trim() ?? '';
    if (!_activeModelDownloads.containsKey(id)) {
      return <String, dynamic>{'ok': false, 'id': id};
    }
    _cancelledModelDownloads.add(id);
    if (OnnxModelStore.instance.manifestOf(id) != null) {
      OnnxModelStore.instance.cancelDownload(id);
    } else if (FishAudioModelCatalog.find(id) != null) {
      await FishAudioModelStore.instance.cancel(id);
    } else {
      await GgufModelStore.instance.cancel(id);
    }
    return <String, dynamic>{'ok': true, 'id': id};
  }

  /// Active local AI inference tasks (`taskId -> dashboard task map`).
  final Map<String, Map<String, dynamic>> _activeInferenceTasks =
      <String, Map<String, dynamic>>{};
  final Map<String, void Function()> _activeTaskCancellers =
      <String, void Function()>{};
  /// Task ids by the LAN session that asked for them.
  final Map<String, Set<String>> _peerActiveTaskIds = <String, Set<String>>{};
  final RemoteSuperResolveTasks _remoteSrTasks = RemoteSuperResolveTasks();

  void _registerActiveTaskCanceller(
    String taskId,
    void Function() cancel, {
    String? sessionKey,
  }) {
    _activeTaskCancellers[taskId] = cancel;
    if (sessionKey != null && sessionKey.isNotEmpty) {
      (_peerActiveTaskIds[sessionKey] ??= <String>{}).add(taskId);
    }
  }

  void _unregisterActiveTaskCanceller(String taskId, {String? sessionKey}) {
    _activeTaskCancellers.remove(taskId);
    if (sessionKey != null && sessionKey.isNotEmpty) {
      final Set<String>? set = _peerActiveTaskIds[sessionKey];
      set?.remove(taskId);
      if (set != null && set.isEmpty) {
        _peerActiveTaskIds.remove(sessionKey);
      }
    }
  }

  Future<Map<String, dynamic>> handleLanCancelTask(
    Map<String, dynamic> args,
  ) async {
    final String id = args['id']?.toString().trim() ?? '';
    if (id.isEmpty) {
      return <String, dynamic>{'ok': false, 'error': 'id required'};
    }
    bool cancelled = false;
    if (id.startsWith('compute:')) {
      final String taskId = id.substring('compute:'.length);
      cancelled = _runtime.cancelComputeTask(taskId);
    } else if (id.startsWith('download:')) {
      final int? gid = int.tryParse(id.substring('download:'.length));
      if (gid != null) {
        final GalleryDownloadInfo? info =
            galleryDownloadService.galleryDownloadInfos[gid];
        if (info != null) {
          await galleryDownloadService.pauseDownloadGallery(info);
          cancelled = true;
        }
      }
    } else if (id.startsWith('model:')) {
      final String modelId = id.substring('model:'.length);
      final Map<String, dynamic> res = await handleAICancelModelDownload(
        <String, dynamic>{'id': modelId},
      );
      cancelled = res['ok'] == true;
    } else {
      final void Function()? canceller = _activeTaskCancellers.remove(id);
      if (canceller != null) {
        canceller();
        cancelled = true;
      }
      _activeInferenceTasks.remove(id);
    }
    _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
      'section': 'lan',
      'key': 'tasks',
      'value': 'cancelled',
    });
    return <String, dynamic>{'ok': cancelled, 'id': id};
  }

  Future<Map<String, dynamic>> handleLanCancelAllTasks() async {
    int count = 0;
    for (final LanComputeHostTaskSnapshot snap in _runtime.activeComputeTasks) {
      if (_runtime.cancelComputeTask(snap.taskId)) {
        count++;
      }
    }
    final List<void Function()> cancellers =
        _activeTaskCancellers.values.toList(growable: false);
    _activeTaskCancellers.clear();
    _peerActiveTaskIds.clear();
    for (final void Function() cancel in cancellers) {
      try {
        cancel();
        count++;
      } on Object {
        // Ignore already-completed task cancellers.
      }
    }
    _activeInferenceTasks.clear();
    _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
      'section': 'lan',
      'key': 'tasks',
      'value': 'cancelled_all',
    });
    return <String, dynamic>{'ok': true, 'cancelledCount': count};
  }

  DateTime? _dashboardSizesCachedAt;
  int _cachedLocalDownloadBytes = 0;
  int _cachedLocalCacheBytes = 0;

  void _invalidateDashboardSizesCache() {
    _dashboardSizesCachedAt = null;
  }

  static const String _nativeLanPrefsSubKey = 'nativeLanPrefs';
  static const String _nativeReadPrefsSubKey = 'nativeReadPrefs';
  static const String _aiDeviceProfilesSubKey = 'aiDeviceProfiles';

  /// User-facing LAN sharing capability preferences persisted in
  /// [localConfigService] under `(ConfigEnum.advancedSetting, 'nativeLanPrefs')`.
  /// Covers all 8 [LanSharePermission] capabilities.
  bool _lanPrefsLoaded = false;
  bool _shareDownloads = true;
  bool _shareImageCache = true;
  bool _shareTranslationResults = true;
  bool _shareTranslationCompute = true;
  bool _shareOcrCompute = true;
  bool _shareSuperResolutionCompute = true;
  bool _shareModelManagement = false;
  bool _shareLoginState = false;
  bool _shareAccountPool = true;
  bool _shareApplicationHistory = true;
  bool _shareApplicationSettings = true;

  /// Native reader preferences persisted in [localConfigService] under
  /// `(ConfigEnum.readSetting, 'nativeReadPrefs')`.
  bool _readPrefsLoaded = false;
  bool _enableTappingToTurnPage = true;
  bool _reverseTurnPageDirection = false;
  bool _enableKeyboardNavigation = true;

  Future<Map<String, bool>> getNativeReadPrefs() async {
    await _ensureReadPrefsLoaded();
    return <String, bool>{
      'enableTappingToTurnPage': _enableTappingToTurnPage,
      'reverseTurnPageDirection': _reverseTurnPageDirection,
      'enableKeyboardNavigation': _enableKeyboardNavigation,
    };
  }

  Future<void> _ensureLanPrefsLoaded() async {
    if (_lanPrefsLoaded) {
      return;
    }
    _lanPrefsLoaded = true;
    try {
      final String? raw = await localConfigService.read(
        configKey: ConfigEnum.advancedSetting,
        subConfigKey: _nativeLanPrefsSubKey,
      );
      if (raw != null && raw.isNotEmpty) {
        final Map<String, dynamic> map = coerceBridgeMap(jsonDecode(raw));
        if (map['shareDownloads'] is bool) {
          _shareDownloads = map['shareDownloads'] as bool;
        }
        if (map['shareImageCache'] is bool) {
          _shareImageCache = map['shareImageCache'] as bool;
        }
        if (map['shareTranslationResults'] is bool) {
          _shareTranslationResults = map['shareTranslationResults'] as bool;
        }
        if (map['shareTranslationCompute'] is bool) {
          _shareTranslationCompute = map['shareTranslationCompute'] as bool;
        } else if (map['computeWorkerEnabled'] is bool) {
          _shareTranslationCompute = map['computeWorkerEnabled'] as bool;
        }
        if (map['shareOcrCompute'] is bool) {
          _shareOcrCompute = map['shareOcrCompute'] as bool;
        } else if (map['computeWorkerEnabled'] is bool) {
          _shareOcrCompute = map['computeWorkerEnabled'] as bool;
        }
        if (map['shareSuperResolutionCompute'] is bool) {
          _shareSuperResolutionCompute =
              map['shareSuperResolutionCompute'] as bool;
        }
        if (map['shareModelManagement'] is bool) {
          _shareModelManagement = map['shareModelManagement'] as bool;
        }
        if (map['shareLoginState'] is bool) {
          _shareLoginState = map['shareLoginState'] as bool;
        }
        if (map['shareAccountPool'] is bool) {
          _shareAccountPool = map['shareAccountPool'] as bool;
        }
        if (map['shareApplicationHistory'] is bool) {
          _shareApplicationHistory = map['shareApplicationHistory'] as bool;
        } else if (map['shareReadProgress'] is bool) {
          _shareApplicationHistory = map['shareReadProgress'] as bool;
        }
        if (map['shareApplicationSettings'] is bool) {
          _shareApplicationSettings = map['shareApplicationSettings'] as bool;
        }
      }
    } catch (_) {
      // Safe fallback when DB is not initialized in isolated unit tests.
    }
  }

  Future<void> _persistLanPrefs() async {
    try {
      await localConfigService.write(
        configKey: ConfigEnum.advancedSetting,
        subConfigKey: _nativeLanPrefsSubKey,
        value: jsonEncode(<String, dynamic>{
          'shareDownloads': _shareDownloads,
          'shareImageCache': _shareImageCache,
          'shareTranslationResults': _shareTranslationResults,
          'shareTranslationCompute': _shareTranslationCompute,
          'shareOcrCompute': _shareOcrCompute,
          'shareSuperResolutionCompute': _shareSuperResolutionCompute,
          'shareModelManagement': _shareModelManagement,
          'shareLoginState': _shareLoginState,
          'shareAccountPool': _shareAccountPool,
          'shareApplicationHistory': _shareApplicationHistory,
          'shareApplicationSettings': _shareApplicationSettings,
          'computeWorkerEnabled': _shareTranslationCompute || _shareOcrCompute,
          'shareReadProgress': _shareApplicationHistory,
        }),
      );
    } catch (_) {
      // Safe fallback in isolated unit tests.
    }
  }

  Future<void> _ensureReadPrefsLoaded() async {
    if (_readPrefsLoaded) {
      return;
    }
    _readPrefsLoaded = true;
    try {
      final String? raw = await localConfigService.read(
        configKey: ConfigEnum.readSetting,
        subConfigKey: _nativeReadPrefsSubKey,
      );
      if (raw != null && raw.isNotEmpty) {
        final Map<String, dynamic> map = coerceBridgeMap(jsonDecode(raw));
        if (map['enableTappingToTurnPage'] is bool) {
          _enableTappingToTurnPage = map['enableTappingToTurnPage'] as bool;
        }
        if (map['reverseTurnPageDirection'] is bool) {
          _reverseTurnPageDirection = map['reverseTurnPageDirection'] as bool;
        }
        if (map['enableKeyboardNavigation'] is bool) {
          _enableKeyboardNavigation = map['enableKeyboardNavigation'] as bool;
        }
      }
    } catch (_) {
      // Safe fallback when DB is not initialized in isolated unit tests.
    }
  }

  Future<void> _persistReadPrefs() async {
    try {
      await localConfigService.write(
        configKey: ConfigEnum.readSetting,
        subConfigKey: _nativeReadPrefsSubKey,
        value: jsonEncode(<String, dynamic>{
          'enableTappingToTurnPage': _enableTappingToTurnPage,
          'reverseTurnPageDirection': _reverseTurnPageDirection,
          'enableKeyboardNavigation': _enableKeyboardNavigation,
        }),
      );
    } catch (_) {
      // Safe fallback in isolated unit tests.
    }
  }

  NativeBridgeV3Handlers({
    LanSharingRuntime? lanRuntime,
    this.bookmarkRowsLoader,
    this.bookmarkMetadataLoader,
    Future<Directory?> Function()? logsDirectoryProvider,
    NativeBridgeEventEmitter? eventEmitter,
  }) : _lanRuntime = lanRuntime,
       _logsDirectoryProvider = logsDirectoryProvider,
       _eventEmitter = eventEmitter {
    try {
      ensureLanModelHandlersRegistered();
    } catch (_) {
      // Safe fallback in isolated unit tests.
    }
  }

  void attachEventEmitter(NativeBridgeEventEmitter emitter) {
    _eventEmitter = emitter;
  }

  void _emit(String type, Map<String, dynamic> payload) {
    _eventEmitter?.call(type, payload);
  }

  // ---------------------------------------------------------------------------
  // Account & Auth
  // ---------------------------------------------------------------------------

  Map<String, dynamic> handleAccountGetStatus() {
    int cookieCount = 0;
    try {
      cookieCount = ehRequest.cookies.length;
    } catch (_) {}

    return <String, dynamic>{
      'hasLoggedIn': userSetting.hasLoggedIn(),
      'userName': userSetting.userName.value,
      'nickName': userSetting.nickName.value,
      'ipbMemberId': userSetting.ipbMemberId.value,
      'avatarImgUrl': userSetting.avatarImgUrl.value,
      'site': ehSetting.site.value,
      'cookieCount': cookieCount,
      'dailyClaim': preferenceSetting.showDawnInfo.value,
      'lastDailyReward': preferenceSetting.lastDawnReward.value,
    };
  }

  Future<Map<String, dynamic>> handleAccountLoginWithCookies(
    Map<String, dynamic> args,
  ) async {
    final Object? rawCookies = args['cookies'];
    final List<Cookie> cookies = <Cookie>[];

    if (rawCookies is List) {
      for (final Object? item in rawCookies) {
        if (item is Map) {
          final String name = item['name']?.toString().trim() ?? '';
          final String value = item['value']?.toString() ?? '';
          if (name.isEmpty) {
            continue;
          }
          final Cookie cookie = Cookie(name, value);
          final String? domain = item['domain']?.toString();
          if (domain != null && domain.isNotEmpty) {
            cookie.domain = domain;
          }
          final String? path = item['path']?.toString();
          if (path != null && path.isNotEmpty) {
            cookie.path = path;
          }
          cookies.add(cookie);
        }
      }
    } else if (rawCookies is Map) {
      rawCookies.forEach((Object? key, Object? value) {
        final String name = key?.toString().trim() ?? '';
        if (name.isNotEmpty && value != null) {
          cookies.add(Cookie(name, value.toString()));
        }
      });
    }

    if (cookies.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'account.loginWithCookies requires non-empty cookies',
      );
    }

    int? ipbMemberId;
    String? ipbPassHash;
    for (final Cookie c in cookies) {
      if (c.name == 'ipb_member_id') {
        ipbMemberId = int.tryParse(c.value);
      } else if (c.name == 'ipb_pass_hash') {
        ipbPassHash = c.value;
      }
    }

    if (ipbMemberId == null || ipbPassHash == null || ipbPassHash.isEmpty) {
      throw PlatformException(
        code: 'INVALID_COOKIES',
        message: 'Cookies must include ipb_member_id and ipb_pass_hash',
      );
    }

    await ehRequest.storeEHCookies(cookies);
    await userSetting.saveUserInfo(
      userName: userSetting.userName.value ?? 'EHUser',
      ipbMemberId: ipbMemberId,
      ipbPassHash: ipbPassHash,
    );

    // Best-effort profile lookup for display name / avatar.
    try {
      final Map<String, String?>? profile = await ehRequest.requestForum(
        ipbMemberId,
        EHSpiderParser.profilePage2UserInfo,
      );
      if (profile != null) {
        await userSetting.saveUserNameAndAvatarAndNickName(
          userName:
              profile['userName'] ?? userSetting.userName.value ?? 'EHUser',
          avatarImgUrl: profile['avatarImgUrl'],
          nickName:
              profile['nickName'] ??
              profile['userName'] ??
              userSetting.userName.value ??
              'EHUser',
        );
      }
    } catch (_) {}

    return <String, dynamic>{
      'ok': true,
      'hasLoggedIn': userSetting.hasLoggedIn(),
      'userName': userSetting.nickName.value ?? userSetting.userName.value,
      'ipbMemberId': userSetting.ipbMemberId.value,
    };
  }

  Map<String, dynamic> handleAccountGetCookies() {
    List<Cookie> cookies = <Cookie>[];
    try {
      cookies = ehRequest.cookies;
    } catch (_) {}

    return <String, dynamic>{
      'cookies':
          cookies
              .map(
                (Cookie c) => <String, dynamic>{
                  'name': c.name,
                  'value': c.value,
                  'domain': c.domain,
                  'path': c.path,
                },
              )
              .toList(),
    };
  }

  Future<Map<String, dynamic>> handleAccountLogout() async {
    await ehRequest.requestLogout();
    accountPoolService.rebindRoutes();
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleAccountGetAccountPool() async {
    await accountPoolService.load();
    accountPoolService.rebindRoutes();
    return accountPoolService.toBridgeState();
  }

  Future<Map<String, dynamic>> handleAccountAccountPoolAction(
    Map<String, dynamic> args,
  ) async {
    await accountPoolService.load();
    final String action = args['action']?.toString().trim() ?? '';
    log.info('[AccountPool] bridge action: $action');

    try {
      switch (action) {
        case 'addByCookies':
          final AccountPoolSlot added = await accountPoolService
              .addAccountByCookies(
                args['cookies'],
                userName: args['userName']?.toString(),
              );
          return <String, dynamic>{
            'ok': true,
            'addedId': added.id,
            'slotNumber': added.slotNumber,
            ...accountPoolService.toBridgeState(),
          };
        case 'remove':
          final String id = args['id']?.toString().trim() ?? '';
          if (id.isEmpty) {
            throw PlatformException(
              code: 'INVALID_ARGS',
              message: 'remove requires id',
            );
          }
          await accountPoolService.removeAccount(id);
          return <String, dynamic>{
            'ok': true,
            ...accountPoolService.toBridgeState(),
          };
        case 'setEnabled':
          final String id = args['id']?.toString().trim() ?? '';
          final Object? enabledRaw = args['enabled'];
          if (id.isEmpty || enabledRaw is! bool) {
            throw PlatformException(
              code: 'INVALID_ARGS',
              message: 'setEnabled requires id and bool enabled',
            );
          }
          await accountPoolService.setAccountEnabled(id, enabledRaw);
          return <String, dynamic>{
            'ok': true,
            ...accountPoolService.toBridgeState(),
          };
        case 'setAutoExchange':
          final String id = args['id']?.toString().trim() ?? '';
          final Object? enabledRaw = args['enabled'];
          if (id.isEmpty || enabledRaw is! bool) {
            throw PlatformException(
              code: 'INVALID_ARGS',
              message: 'setAutoExchange requires id and bool enabled',
            );
          }
          await accountPoolService.setAutoExchangeCreditsToGp(id, enabledRaw);
          return <String, dynamic>{
            'ok': true,
            ...accountPoolService.toBridgeState(),
          };
        case 'exchangeCreditsToGp':
          final String id = args['id']?.toString().trim() ?? '';
          if (id.isEmpty) {
            throw PlatformException(
              code: 'INVALID_ARGS',
              message: 'exchangeCreditsToGp requires id',
            );
          }
          final GpExchangeResult result = await accountPoolService
              .exchangeCreditsToGp(id, force: args['force'] == true);
          return <String, dynamic>{
            'ok': true,
            'exchanged': result.exchanged,
            'boughtKgp': result.boughtKgp,
            'askPricePerKgp': result.askPricePerKgp,
            'creditsAfter': result.creditsAfter,
            'gpAfter': result.gpAfter,
            'message': result.message,
            ...accountPoolService.toBridgeState(),
          };
        case 'claimDaily':
          final String? id = args['id']?.toString().trim();
          final bool force = args['force'] == true;
          if (id != null && id.isNotEmpty) {
            await accountPoolService.claimDailyBonus(id, force: force);
          } else {
            await accountPoolService.claimDailyBonusAll(force: force);
          }
          return <String, dynamic>{
            'ok': true,
            ...accountPoolService.toBridgeState(),
          };
        case 'refresh':
          final String? id = args['id']?.toString().trim();
          if (id != null && id.isNotEmpty) {
            await accountPoolService.refreshAccount(id);
          } else {
            await accountPoolService.refreshAll();
          }
          return <String, dynamic>{
            'ok': true,
            ...accountPoolService.toBridgeState(),
          };
        case 'openWebViewLogin':
          // Native WebView cookie handoff: if cookies are provided, add the
          // account directly; otherwise return login URL metadata so the
          // native shell can open an isolated WebView session.
          if (args['cookies'] != null) {
            final AccountPoolSlot added = await accountPoolService
                .addAccountByCookies(
                  args['cookies'],
                  userName: args['userName']?.toString(),
                );
            return <String, dynamic>{
              'ok': true,
              'addedId': added.id,
              'slotNumber': added.slotNumber,
              ...accountPoolService.toBridgeState(),
            };
          }
          final Set<String> occupiedRouteIds = <String>{
            for (final AccountPoolSlot slot in accountPoolService.slots)
              if (slot.enabled && slot.boundRouteId != null)
                slot.boundRouteId!,
          };
          final ProxyLane? loginLane = proxySubscriptionService.pickLiveLane(
            occupiedRouteIds: occupiedRouteIds,
          );
          final JProxyType configuredType = networkSetting.proxyType.value;
          String? configuredHost;
          int? configuredPort;
          if (configuredType == JProxyType.http ||
              configuredType == JProxyType.socks5) {
            final String rawAddr = networkSetting.proxyAddress.value.trim();
            final int colonIdx = rawAddr.lastIndexOf(':');
            if (colonIdx > 0 && colonIdx < rawAddr.length - 1) {
              String hostPart = rawAddr.substring(0, colonIdx).trim();
              if (hostPart.startsWith('[') && hostPart.endsWith(']')) {
                hostPart = hostPart.substring(1, hostPart.length - 1);
              }
              final int? portPart = int.tryParse(
                rawAddr.substring(colonIdx + 1).trim(),
              );
              if (hostPart.isNotEmpty &&
                  portPart != null &&
                  portPart > 0 &&
                  portPart <= 65535) {
                configuredHost = hostPart;
                configuredPort = portPart;
              }
            }
          }
          final String? configuredUser = networkSetting.proxyUsername.value;
          final String? configuredPass = networkSetting.proxyPassword.value;
          return <String, dynamic>{
            'ok': true,
            'loginUrl': EHConsts.ELogin,
            'targetHosts': const <String>[
              'e-hentai.org',
              'exhentai.org',
              'forums.e-hentai.org',
            ],
            'configuredProxyType': configuredType.name,
            if (configuredHost != null &&
                configuredPort != null) ...<String, dynamic>{
              'configuredProxyHost': configuredHost,
              'configuredProxyPort': configuredPort,
              if (configuredUser != null && configuredUser.isNotEmpty)
                'configuredProxyUsername': configuredUser,
              if (configuredPass != null && configuredPass.isNotEmpty)
                'configuredProxyPassword': configuredPass,
            },
            if (loginLane != null) ...<String, dynamic>{
              'proxyHost': '127.0.0.1',
              'proxyPort': loginLane.port,
              'proxyUsername': loginLane.username,
              'proxyPassword': loginLane.password,
            },
            ...accountPoolService.toBridgeState(),
          };
        default:
          throw PlatformException(
            code: 'INVALID_ARGUMENT',
            message: 'Unknown account pool action: $action',
          );
      }
    } on AccountPoolException catch (e) {
      throw PlatformException(code: e.code.toUpperCase(), message: e.message);
    }
  }

  // ---------------------------------------------------------------------------
  // EH & Tag Sets
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> handleEHGetTagSets(
    Map<String, dynamic> args,
  ) async {
    final int tagSetNo = (args['tagSetNo'] as num?)?.toInt() ?? 1;
    final parsed = await ehRequest.requestMyTagsPage(
      tagSetNo: tagSetNo,
      parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey,
    );

    final List<String> names =
        parsed.tagSets.map((({String name, int number}) s) => s.name).toList();
    final bool enabled = parsed.tagSetEnable;
    final String? color = parsed.tagSetBackgroundColor
        ?.toARGB32()
        .toRadixString(16);
    final List<WatchedTag> tagSets = parsed.tags;

    return <String, dynamic>{
      'tagSetNo': tagSetNo,
      'tagSetNames': names,
      'enabled': enabled,
      'color': color,
      'tags':
          tagSets
              .map(
                (WatchedTag t) => <String, dynamic>{
                  'tagId': t.tagId,
                  'namespace': t.tagData.namespace,
                  'key': t.tagData.key,
                  'translatedNamespace': t.tagData.translatedNamespace,
                  'tagName': t.tagData.tagName,
                  'color': t.backgroundColor?.toARGB32().toRadixString(16),
                  'weight': t.weight,
                  'watched': t.watched,
                  'hidden': t.hidden,
                },
              )
              .toList(),
    };
  }

  Future<Map<String, dynamic>> handleEHUpdateTagSet(
    Map<String, dynamic> args,
  ) async {
    final int tagSetNo = (args['tagSetNo'] as num?)?.toInt() ?? 1;
    final int? tagId = (args['tagId'] as num?)?.toInt();

    if (tagId != null) {
      final int? apiuid = userSetting.ipbMemberId.value;
      if (apiuid == null) {
        throw PlatformException(
          code: 'AUTH_REQUIRED',
          message: 'Login required to update watched tag',
        );
      }
      final parsed = await ehRequest.requestMyTagsPage(
        tagSetNo: tagSetNo,
        parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey,
      );
      WatchedTag? existing;
      for (final WatchedTag tag in parsed.tags) {
        if (tag.tagId == tagId) {
          existing = tag;
          break;
        }
      }
      final ({int weight, bool watched, bool hidden, String? tagColor}) resolved =
          resolveWatchedTagUpdate(args, existing);
      await ehRequest.requestUpdateWatchedTag(
        apiuid: apiuid,
        apikey: parsed.apikey,
        tagId: tagId,
        tagColor: resolved.tagColor,
        tagWeight: resolved.weight,
        watch: resolved.watched,
        hidden: resolved.hidden,
      );
      return <String, dynamic>{'ok': true};
    }

    final bool colorProvided = args.containsKey('color');
    final bool enableProvided = args.containsKey('enable');
    String? color = colorProvided ? args['color']?.toString() : null;
    bool enable = enableProvided ? args['enable'] != false : true;
    if (!colorProvided || !enableProvided) {
      final parsed = await ehRequest.requestMyTagsPage(
        tagSetNo: tagSetNo,
        parser: EHSpiderParser.myTagsPage2TagSetNamesAndTagSetsAndApikey,
      );
      final ({bool enable, String? color}) resolved = resolveTagSetUpdate(
        args: args,
        existingEnable: parsed.tagSetEnable,
        existingColor: parsed.tagSetBackgroundColor,
      );
      color = resolved.color;
      enable = resolved.enable;
    }
    await ehRequest.requestUpdateTagSet(
      tagSetNo: tagSetNo,
      enable: enable,
      color: color,
    );
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleEHDeleteTagSet(
    Map<String, dynamic> args,
  ) async {
    final int tagSetNo = (args['tagSetNo'] as num?)?.toInt() ?? 1;
    final int? watchedTagId = (args['watchedTagId'] as num?)?.toInt();
    if (watchedTagId == null) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'eh.deleteTagSet requires watchedTagId',
      );
    }
    await ehRequest.requestDeleteWatchedTag(
      watchedTagId: watchedTagId,
      tagSetNo: tagSetNo,
    );
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleEHGetImageLimits() async {
    if (!userSetting.hasLoggedIn()) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required to fetch image limits',
      );
    }
    final ({
      bool isDonator,
      int? currentConsumption,
      int? totalLimit,
      int? resetCost,
    }) result = await retry(
      () => ehRequest.requestHomePage(
        parser: EHSpiderParser.homePage2ImageLimit,
      ),
      retryIf: (e) => e is DioException,
      maxAttempts: 3,
    );
    return <String, dynamic>{
      'isDonator': result.isDonator,
      'currentConsumption': result.currentConsumption ?? 0,
      'totalLimit': result.totalLimit ?? 0,
      'resetCost': result.resetCost ?? 0,
    };
  }

  Future<Map<String, dynamic>> handleEHResetImageLimits() async {
    if (!userSetting.hasLoggedIn()) {
      throw PlatformException(
        code: 'AUTH_REQUIRED',
        message: 'Login required to reset image limits',
      );
    }
    await ehRequest.requestResetImageLimit();
    final Map<String, dynamic> limits = await handleEHGetImageLimits();
    return <String, dynamic>{...limits, 'ok': true};
  }

  Future<Map<String, dynamic>> handleReaderPredictColorLut(
    Map<String, dynamic> args,
  ) async {
    if (isLiteEdition) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
        'liteRestricted': true,
      };
    }
    final String imagePath = args['imagePath']?.toString() ?? '';
    if (imagePath.isEmpty) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
      };
    }
    final OnnxModelStore store = OnnxModelStore.instance;
    final OnnxModelInstallState? installState =
        store.installStates[OnnxModelStore.adaptive3dLutManifestId];
    final Map<String, String>? paths =
        store.manifestFilePaths(OnnxModelStore.adaptive3dLutManifestId);
    final String? classifierPath = paths?['classifier'];
    final String? lutsPath = paths?['luts'];
    if (installState != OnnxModelInstallState.ready ||
        classifierPath == null ||
        lutsPath == null ||
        !File(classifierPath).existsSync() ||
        !File(lutsPath).existsSync()) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
      };
    }
    final File imageFile = File(imagePath);
    if (!await imageFile.exists()) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
      };
    }

    final Uint8List bytes = await imageFile.readAsBytes();
    final img.Image? decoded = await decodeImageFast(bytes);
    if (decoded == null) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
      };
    }
    final img.Image resized = img.copyResize(
      img.bakeOrientation(decoded),
      width: 256,
      height: 256,
      interpolation: img.Interpolation.linear,
    );
    const int plane = 256 * 256;
    final Float32List input = Float32List(plane * 3);
    for (int y = 0; y < 256; y++) {
      for (int x = 0; x < 256; x++) {
        final img.Pixel pixel = resized.getPixel(x, y);
        final int idx = y * 256 + x;
        input[idx] = pixel.rNormalized.toDouble();
        input[plane + idx] = pixel.gNormalized.toDouble();
        input[plane * 2 + idx] = pixel.bNormalized.toDouble();
      }
    }

    final OnnxRuntime runtime = OnnxRuntime.instance;
    if (!runtime.isAvailable) {
      await runtime.initialize();
    }
    final String fingerprint =
        store.fingerprintOf(OnnxModelStore.adaptive3dLutManifestId) ??
        OnnxModelStore.adaptive3dLutManifestId;
    final ort.OrtSession? session = await runtime.session(
      classifierPath,
      modelFingerprint: fingerprint,
      providers: const <ort.OrtProvider>[ort.OrtProvider.CPU],
      intraOpNumThreads: 1,
      interOpNumThreads: 1,
    );
    if (session == null) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
      };
    }
    final ort.OrtValue inputTensor = await ort.OrtValue.fromList(
      input,
      const <int>[1, 3, 256, 256],
    );
    Map<String, ort.OrtValue>? outputs;
    try {
      outputs = await runtime.run(session, <String, ort.OrtValue>{
        'input': inputTensor,
      });
      final ort.OrtValue? result =
          outputs['weights'] ??
          (outputs.isNotEmpty ? outputs.values.first : null);
      if (result == null) {
        return const <String, dynamic>{
          'ready': false,
          'modelId': OnnxModelStore.adaptive3dLutManifestId,
        };
      }
      final List<dynamic> flat = await result.asFlattenedList();
      if (flat.length < 3) {
        return const <String, dynamic>{
          'ready': false,
          'modelId': OnnxModelStore.adaptive3dLutManifestId,
        };
      }
      final List<double> weights = <double>[
        (flat[0] as num).toDouble(),
        (flat[1] as num).toDouble(),
        (flat[2] as num).toDouble(),
      ];
      return <String, dynamic>{
        'ready': true,
        'modelId': OnnxModelStore.adaptive3dLutManifestId,
        'weights': weights,
        'lutsPath': lutsPath,
      };
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue output in outputs.values) {
          await output.dispose();
        }
      }
      await inputTensor.dispose();
    }
  }

  Future<String?>? _hdrtvnetExtractInFlight;
  Future<void> _hdrtvnetInferenceTail = Future<void>.value();

  Future<T> _runHdrtvnetSerialized<T>(Future<T> Function() task) {
    final Completer<T> completer = Completer<T>();
    final Future<void> next = _hdrtvnetInferenceTail.then((_) async {
      try {
        completer.complete(await task());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _hdrtvnetInferenceTail = next;
    return completer.future;
  }

  Future<String?> _ensureHdrtvnetModelPath(String expectedPath) async {
    // Automatically replace the legacy bundled 2.46 MB Ensemble model, which
    // spikes >2.5 GB RAM on CPU fallback and triggers iOS Jetsam OOM kills.
    const int legacyBundledEnsembleBytes = 2461040;
    final File preferred = File(expectedPath);
    if (await preferred.exists()) {
      final int existingSize = await preferred.length();
      if (existingSize > 0 && existingSize != legacyBundledEnsembleBytes) {
        return preferred.path;
      }
    }
    final Directory modelDir = preferred.parent;
    if (await modelDir.exists()) {
      await for (final FileSystemEntity entity in modelDir.list()) {
        if (entity is File && entity.path.toLowerCase().endsWith('.onnx')) {
          final int size = await entity.length();
          if (size > 0 && size != legacyBundledEnsembleBytes) {
            return entity.path;
          }
        }
      }
    }
    final Future<String?>? inFlight = _hdrtvnetExtractInFlight;
    if (inFlight != null) {
      return inFlight;
    }
    final Future<String?> task = () async {
      try {
        final ByteData bundled = await rootBundle.load(
          'assets/models/hdrtvnet-pp/hdrtvnetpp.onnx',
        );
        final File target = File(expectedPath);
        await target.parent.create(recursive: true);
        if (await target.exists()) {
          final int targetSize = await target.length();
          if (targetSize > 0 && targetSize != legacyBundledEnsembleBytes) {
            return target.path;
          }
        }
        final File tmp = File(
          '$expectedPath.${DateTime.now().microsecondsSinceEpoch}.tmp',
        );
        await tmp.writeAsBytes(
          bundled.buffer.asUint8List(
            bundled.offsetInBytes,
            bundled.lengthInBytes,
          ),
          flush: true,
        );
        await tmp.rename(target.path);
        return target.path;
      } on Object catch (e) {
        log.warning('[HDRTVNet++] bundled asset extract failed: $e');
        return null;
      }
    }();
    _hdrtvnetExtractInFlight = task;
    return task.whenComplete(() {
      if (identical(_hdrtvnetExtractInFlight, task)) {
        _hdrtvnetExtractInFlight = null;
      }
    });
  }

  /// Runs bundled lightweight HDRTVNet++ AGCM (or user-supplied ONNX)
  /// SDR-to-HDR tone mapping (Full edition only) with single-flight extraction
  /// and global serial inference.
  Future<Map<String, dynamic>> handleReaderEnhanceHdrtvnet(
    Map<String, dynamic> args,
  ) async {
    if (isLiteEdition) {
      return const <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.hdrtvnetManifestId,
        'liteRestricted': true,
      };
    }
    final String imagePath = args['imagePath']?.toString() ?? '';
    final OnnxModelStore store = OnnxModelStore.instance;
    final String expectedPath = store.hdrtvnetModelFilePath();
    final String? modelPath = await _ensureHdrtvnetModelPath(expectedPath);
    if (modelPath == null) {
      return <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.hdrtvnetManifestId,
        'expectedPath': expectedPath,
      };
    }
    if (imagePath.isEmpty) {
      return <String, dynamic>{
        'ready': true,
        'modelId': OnnxModelStore.hdrtvnetManifestId,
        'expectedPath': expectedPath,
      };
    }

    final File imageFile = File(imagePath);
    if (!await imageFile.exists()) {
      return <String, dynamic>{
        'ready': false,
        'modelId': OnnxModelStore.hdrtvnetManifestId,
        'expectedPath': expectedPath,
      };
    }

    final FileStat srcStat = await imageFile.stat();
    final String cacheKey =
        sha256
            .convert(
              utf8.encode(
                '$imagePath|${srcStat.modified.millisecondsSinceEpoch}|${srcStat.size}|$modelPath|agcm-pq-fullres-v4',
              ),
            )
            .toString();
    final Directory cacheDir = Directory(
      p.join(pathService.tempDir.path, 'hdrtvnet_cache'),
    );
    final File outFile = File(p.join(cacheDir.path, '$cacheKey.jpg'));
    if (await outFile.exists() && await outFile.length() > 0) {
      return <String, dynamic>{
        'ready': true,
        'modelId': OnnxModelStore.hdrtvnetManifestId,
        'enhancedPath': outFile.path,
      };
    }

    return _runHdrtvnetSerialized<Map<String, dynamic>>(() async {
      if (await outFile.exists() && await outFile.length() > 0) {
        return <String, dynamic>{
          'ready': true,
          'modelId': OnnxModelStore.hdrtvnetManifestId,
          'enhancedPath': outFile.path,
        };
      }

      final Uint8List bytes = await imageFile.readAsBytes();
      final img.Image? decodedRaw = await decodeImageFast(bytes);
      if (decodedRaw == null) {
        return <String, dynamic>{
          'ready': false,
          'modelId': OnnxModelStore.hdrtvnetManifestId,
          'expectedPath': expectedPath,
        };
      }

      final img.Image origFull = img.bakeOrientation(decodedRaw);
      img.Image working = origFull;
      final int maxSide = (Platform.isIOS || Platform.isAndroid) ? 1024 : 1600;
      if (origFull.width > maxSide || origFull.height > maxSide) {
        if (origFull.width >= origFull.height) {
          working = img.copyResize(
            origFull,
            width: maxSide,
            interpolation: img.Interpolation.linear,
          );
        } else {
          working = img.copyResize(
            origFull,
            height: maxSide,
            interpolation: img.Interpolation.linear,
          );
        }
      }

      final OnnxRuntime runtime = OnnxRuntime.instance;
      if (!runtime.isAvailable) {
        await runtime.initialize();
      }
      final ort.OrtSession? session = await runtime.session(
        modelPath,
        modelFingerprint: '${OnnxModelStore.hdrtvnetManifestId}:$modelPath',
        providers: const <ort.OrtProvider>[
          ort.OrtProvider.CORE_ML,
          ort.OrtProvider.CPU,
        ],
        intraOpNumThreads: 2,
        interOpNumThreads: 1,
      );
      if (session == null) {
        return <String, dynamic>{
          'ready': false,
          'modelId': OnnxModelStore.hdrtvnetManifestId,
          'expectedPath': expectedPath,
        };
      }

      final int w = working.width;
      final int h = working.height;
      final int plane = w * h;
      final Float32List input = Float32List(plane * 3);
      for (int y = 0; y < h; y++) {
        final int rowOffset = y * w;
        for (int x = 0; x < w; x++) {
          final img.Pixel pixel = working.getPixel(x, y);
          final int idx = rowOffset + x;
          input[idx] = pixel.rNormalized.toDouble();
          input[plane + idx] = pixel.gNormalized.toDouble();
          input[plane * 2 + idx] = pixel.bNormalized.toDouble();
        }
      }

      final String inputName =
          session.inputNames.isNotEmpty ? session.inputNames.first : 'input';
      final ort.OrtValue inputTensor = await ort.OrtValue.fromList(
        input,
        <int>[1, 3, h, w],
      );
      Map<String, ort.OrtValue>? outputs;
      try {
        outputs = await runtime.run(session, <String, ort.OrtValue>{
          inputName: inputTensor,
        });
        final ort.OrtValue? result =
            outputs.isNotEmpty ? outputs.values.first : null;
        if (result == null) {
          return <String, dynamic>{
            'ready': false,
            'modelId': OnnxModelStore.hdrtvnetManifestId,
            'expectedPath': expectedPath,
          };
        }
        final List<dynamic> flat = await result.asFlattenedList();
        if (flat.length < plane * 3) {
          return <String, dynamic>{
            'ready': false,
            'modelId': OnnxModelStore.hdrtvnetManifestId,
            'expectedPath': expectedPath,
          };
        }
        final img.Image enhSmall = img.Image(width: w, height: h);
        for (int y = 0; y < h; y++) {
          final int rowOffset = y * w;
          for (int x = 0; x < w; x++) {
            final int idx = rowOffset + x;
            final ({int r, int g, int b}) rgb = decodeHdrtvnetPqBt2020Pixel(
              (flat[idx] as num).toDouble(),
              (flat[plane + idx] as num).toDouble(),
              (flat[plane * 2 + idx] as num).toDouble(),
            );
            enhSmall.setPixelRgb(x, y, rgb.r, rgb.g, rgb.b);
          }
        }
        final img.Image finalImage =
            (w != origFull.width || h != origFull.height)
                ? applyHdrtvnetGainToFullRes(
                  origFull: origFull,
                  origSmall: working,
                  enhSmall: enhSmall,
                )
                : enhSmall;
        if (!await cacheDir.exists()) {
          await cacheDir.create(recursive: true);
        }
        final File tmpOut = File(
          '${outFile.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
        );
        await tmpOut.writeAsBytes(
          img.encodeJpg(finalImage, quality: 92),
          flush: true,
        );
        await tmpOut.rename(outFile.path);
        return <String, dynamic>{
          'ready': true,
          'modelId': OnnxModelStore.hdrtvnetManifestId,
          'enhancedPath': outFile.path,
        };
      } finally {
        if (outputs != null) {
          for (final ort.OrtValue output in outputs.values) {
            await output.dispose();
          }
        }
        await inputTensor.dispose();
      }
    });
  }

  // ---------------------------------------------------------------------------
  // Blocking Rules
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> handleBlockingGetRules() async {
    final List<LocalBlockRule> allRules =
        await localBlockRuleService.getBlockRules();
    final Map<String, List<Map<String, dynamic>>> grouped =
        <String, List<Map<String, dynamic>>>{};

    for (final LocalBlockRule r in allRules) {
      final String groupId = r.groupId ?? 'default';
      (grouped[groupId] ??= <Map<String, dynamic>>[]).add(<String, dynamic>{
        'id': r.id,
        'groupId': groupId,
        'target': r.target.name,
        'attribute': r.attribute.name,
        'pattern': r.pattern.name,
        'expression': r.expression,
      });
    }

    final List<Map<String, dynamic>> groups =
        grouped.entries
            .map(
              (MapEntry<String, List<Map<String, dynamic>>> e) =>
                  <String, dynamic>{'groupId': e.key, 'rules': e.value},
            )
            .toList();

    return <String, dynamic>{'groups': groups};
  }

  Future<Map<String, dynamic>> handleBlockingAddRule(
    Map<String, dynamic> args,
  ) async {
    final String expression = args['expression']?.toString().trim() ?? '';
    if (expression.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'blocking.addRule requires non-empty expression',
      );
    }

    final String groupId =
        args['groupId']?.toString().isNotEmpty == true
            ? args['groupId'].toString()
            : 'group_${DateTime.now().microsecondsSinceEpoch}';

    final LocalBlockTargetEnum target = _parseBlockRuleEnum(
      LocalBlockTargetEnum.values,
      args['target'],
      LocalBlockTargetEnum.gallery,
      'target',
    );
    final LocalBlockAttributeEnum attribute = _parseBlockRuleEnum(
      LocalBlockAttributeEnum.values,
      args['attribute'],
      LocalBlockAttributeEnum.title,
      'attribute',
    );
    final LocalBlockPatternEnum pattern = _parseBlockRuleEnum(
      LocalBlockPatternEnum.values,
      args['pattern'],
      LocalBlockPatternEnum.like,
      'pattern',
    );
    if (attribute.target != target) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message:
            'blocking.addRule attribute ${attribute.name} is not valid for target ${target.name}',
      );
    }
    if (!pattern.attributes.contains(attribute)) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message:
            'blocking.addRule pattern ${pattern.name} is not valid for attribute ${attribute.name}',
      );
    }

    final ({bool success, String? msg}) result = await localBlockRuleService
        .upsertBlockRule(
          LocalBlockRule(
            groupId: groupId,
            target: target,
            attribute: attribute,
            pattern: pattern,
            expression: expression,
          ),
        );

    if (!result.success) {
      throw PlatformException(
        code: 'INVALID_RULE',
        message: result.msg ?? 'Invalid blocking rule',
      );
    }

    return <String, dynamic>{'ok': true, 'groupId': groupId};
  }

  Future<Map<String, dynamic>> handleBlockingDeleteRule(
    Map<String, dynamic> args,
  ) async {
    final String groupId = args['groupId']?.toString() ?? '';
    if (groupId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'blocking.deleteRule requires groupId',
      );
    }
    final ({bool success, String? msg}) res = await localBlockRuleService
        .removeLocalBlockRulesByGroupId(groupId);
    return <String, dynamic>{'ok': res.success};
  }

  Future<Map<String, dynamic>> handleBlockingToggleRule(
    Map<String, dynamic> args,
  ) async {
    final String groupId = args['groupId']?.toString() ?? '';
    if (groupId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'blocking.toggleRule requires groupId',
      );
    }
    final bool enabled = args['enabled'] == true;
    try {
      final bool exists = await localBlockRuleService.existsGroup(groupId);
      if (!exists) {
        throw PlatformException(
          code: 'NOT_FOUND',
          message: 'Blocking rule group not found: $groupId',
        );
      }
      if (!enabled) {
        // Stored rules have no disabled flag. Deleting the group here made
        // "turn off" destroy every rule in the group.
        throw PlatformException(
          code: 'UNSUPPORTED',
          message:
              'Local blocking rules stay active while stored. Delete the group to remove it.',
        );
      }
      return <String, dynamic>{
        'ok': true,
        'groupId': groupId,
        'enabled': true,
      };
    } on PlatformException {
      rethrow;
    } catch (error) {
      throw PlatformException(
        code: 'NOT_FOUND',
        message: 'Blocking rule group not found: $groupId ($error)',
      );
    }
  }

  // ---------------------------------------------------------------------------
  // Network & Proxy
  // ---------------------------------------------------------------------------

  Map<String, dynamic> handleNetworkGetProxyConfig() {
    return <String, dynamic>{
      'proxyType': networkSetting.proxyType.value.name,
      'proxyAddress': networkSetting.proxyAddress.value,
      'proxyUsername': networkSetting.proxyUsername.value,
      'hasProxyPassword':
          networkSetting.proxyPassword.value?.isNotEmpty == true,
      'enableDomainFronting': networkSetting.enableDomainFronting.value,
      'connectTimeout': networkSetting.connectTimeout.value,
      'receiveTimeout': networkSetting.receiveTimeout.value,
      'enableSmartCache': networkSetting.enableSmartCache.value,
      'smartCacheMaxSizeMB': networkSetting.smartCacheMaxSizeMB.value,
    };
  }

  Future<Map<String, dynamic>> handleNetworkSaveProxyConfig(
    Map<String, dynamic> args,
  ) async {
    final bool touchesProxy = args.containsKey('proxyType') ||
        args.containsKey('proxyAddress') ||
        args.containsKey('proxyUsername') ||
        args.containsKey('proxyPassword') ||
        args['clearProxyUsername'] == true ||
        args['clearProxyPassword'] == true;
    if (touchesProxy) {
      final JProxyType type = _parseEnumByName(
        JProxyType.values,
        args['proxyType']?.toString(),
        networkSetting.proxyType.value,
      );
      await networkSetting.saveProxy(
        type,
        args.containsKey('proxyAddress')
            ? args['proxyAddress']?.toString() ?? ''
            : networkSetting.proxyAddress.value,
        resolveBridgeCredential(
          args: args,
          valueKey: 'proxyUsername',
          clearKey: 'clearProxyUsername',
          current: networkSetting.proxyUsername.value,
        ),
        resolveBridgeCredential(
          args: args,
          valueKey: 'proxyPassword',
          clearKey: 'clearProxyPassword',
          current: networkSetting.proxyPassword.value,
        ),
      );
    }
    if (args['enableDomainFronting'] is bool) {
      await networkSetting.saveEnableDomainFronting(
        args['enableDomainFronting'] as bool,
      );
    }
    if (args['connectTimeout'] is num) {
      await networkSetting.saveConnectTimeout(
        (args['connectTimeout'] as num).toInt(),
      );
    }
    if (args['receiveTimeout'] is num) {
      await networkSetting.saveReceiveTimeout(
        (args['receiveTimeout'] as num).toInt(),
      );
    }
    if (args['enableSmartCache'] is bool) {
      await networkSetting.saveEnableSmartCache(
        args['enableSmartCache'] as bool,
      );
    }
    if (args['smartCacheMaxSizeMB'] is num) {
      await networkSetting.saveSmartCacheMaxSizeMB(
        (args['smartCacheMaxSizeMB'] as num).toInt(),
      );
    }
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleNetworkGetImageRoutes() async {
    if (ProxySubscriptionService.isSupported) {
      await proxySubscriptionService.load();
    }
    return _imageRoutesState();
  }

  /// Returns at once; the native page polls the state while a task runs.
  Map<String, dynamic> handleNetworkImageRouteAction(
    Map<String, dynamic> args,
  ) {
    final ProxySubscriptionService service = proxySubscriptionService;
    log.info('[Route] action: ${args['action']}');
    switch (args['action']) {
      case 'import':
        unawaited(service.importAndCheck(args['url']?.toString() ?? ''));
      case 'check':
        unawaited(service.check());
      case 'remove':
        unawaited(service.remove());
      case 'cancel':
        service.cancel();
      case 'measureLocal':
        unawaited(imageRouteService.measure());
      case 'setConcurrency' when args['value'] is num:
        unawaited(service.setConcurrency((args['value'] as num).toInt()));
      default:
        throw PlatformException(
          code: 'INVALID_ARGUMENT',
          message: 'Unknown image route action',
        );
    }
    return _imageRoutesState();
  }

  Map<String, dynamic> _imageRoutesState() {
    Map<String, dynamic> row(
      String id,
      String kind,
      ProxyNodeResult? result, {
      String? name,
      required bool active,
      required bool pending,
      bool sameExit = false,
      AccountPoolSlot? assignedSlot,
    }) => <String, dynamic>{
      'id': id,
      'name': name,
      'kind': kind,
      'status': result?.status.name,
      'latencyMs': result?.latency?.inMilliseconds,
      'bytesPerSecond': result?.bytesPerSecond,
      'active': active,
      'sameExit': sameExit,
      'pending': pending && result == null,
      'assignedAccount': assignedSlot?.displayLabel,
      'assignedSlotNumber': assignedSlot?.slotNumber,
    };
    final ProxySubscriptionService service = proxySubscriptionService;
    return <String, dynamic>{
      'concurrency': networkSetting.routeConcurrency.value,
      'maxConcurrency': NetworkSetting.maxRouteConcurrency,
      'isMeasuring': imageRouteService.isMeasuring,
      'testedAtMs': imageRouteService.testedAt?.millisecondsSinceEpoch,
      'local': <Map<String, dynamic>>[
        for (final NetworkRoute route in imageRouteService.localRoutes)
          row(
            route.id,
            imageRouteService.isDirect(route)
                ? 'direct'
                // Next to a direct route this is the way through a VPN.
                : networkSetting.proxyType.value == JProxyType.direct
                ? JProxyType.system.name
                : networkSetting.proxyType.value.name,
            imageRouteService.results[route],
            active: imageRouteService.isActive(route),
            pending: imageRouteService.isMeasuring,
            assignedSlot: accountPoolService.assignedAccountForRouteId(
              route.id,
            ),
          ),
      ],
      if (ProxySubscriptionService.isSupported)
        'subscription': <String, dynamic>{
          'phase': service.phase.name,
          'error': service.error?.name,
          'host': service.host,
          'url': service.subscriptionUrl,
          'coreProgress': service.coreProgress,
          'nodeCount': service.nodeCount,
          'checkedCount': service.checkedCount,
          'testedAtMs': service.testedAt?.millisecondsSinceEpoch,
          'isRetesting': service.isRetesting,
          'rows': <Map<String, dynamic>>[
            for (final (ProxyNode node, ProxyNodeResult? result)
                in service.rows)
              row(
                node.name,
                'node',
                result,
                name: node.name,
                active: result != null && service.isActive(result),
                pending: service.isBusy,
                sameExit: result != null && service.isSameExit(result),
                assignedSlot: () {
                  final int? laneIdx = service.laneIndexForNode(node.name);
                  if (laneIdx != null) {
                    return accountPoolService.assignedAccountForRouteId(
                      'lane-$laneIdx',
                    );
                  }
                  return accountPoolService.assignedAccountForNodeName(
                    node.name,
                  );
                }(),
              ),
          ],
        },
    };
  }

  // ---------------------------------------------------------------------------
  // LAN Sharing & LAN Handoff (局域网接力与共享)
  // ---------------------------------------------------------------------------

  List<String> _permissionsToBridgeKeys(Set<LanSharePermission> perms) {
    final List<String> keys =
        perms.map((LanSharePermission p) => p.name).toList()..sort();
    return keys;
  }

  Set<LanSharePermission> _bridgeKeysToPermissions(Object? raw) {
    if (raw is! List || raw.isEmpty) {
      return <LanSharePermission>{
        if (_shareDownloads) LanSharePermission.downloads,
        if (_shareImageCache) LanSharePermission.imageCache,
        if (_shareTranslationResults) LanSharePermission.translationResults,
        if (_shareTranslationCompute) LanSharePermission.translationCompute,
        if (_shareOcrCompute) LanSharePermission.ocrCompute,
        if (_shareSuperResolutionCompute)
          LanSharePermission.superResolutionCompute,
        if (_shareModelManagement) LanSharePermission.modelManagement,
        if (_shareLoginState) LanSharePermission.loginState,
        if (_shareAccountPool) LanSharePermission.syncAccountPool,
        if (_shareApplicationHistory) LanSharePermission.applicationHistory,
        if (_shareApplicationSettings) LanSharePermission.applicationSettings,
      };
    }
    final Set<LanSharePermission> result = <LanSharePermission>{};
    for (final Object? item in raw) {
      switch (item?.toString()) {
        case 'downloads':
          result.add(LanSharePermission.downloads);
          break;
        case 'imageCache':
          result.add(LanSharePermission.imageCache);
          break;
        case 'translationResults':
          result.add(LanSharePermission.translationResults);
          break;
        case 'translationCompute':
          result.add(LanSharePermission.translationCompute);
          break;
        case 'ocrCompute':
          result.add(LanSharePermission.ocrCompute);
          break;
        case 'superResolutionCompute':
          result.add(LanSharePermission.superResolutionCompute);
          break;
        case 'modelManagement':
          result.add(LanSharePermission.modelManagement);
          break;
        case 'compute':
          result.add(LanSharePermission.translationCompute);
          result.add(LanSharePermission.ocrCompute);
          break;
        case 'loginState':
          result.add(LanSharePermission.loginState);
          break;
        case 'syncAccountPool':
          result.add(LanSharePermission.syncAccountPool);
          break;
        case 'readProgress':
        case 'applicationHistory':
          result.add(LanSharePermission.applicationHistory);
          break;
        case 'applicationSettings':
          result.add(LanSharePermission.applicationSettings);
          break;
      }
    }
    return result;
  }

  Future<List<Map<String, dynamic>>> _collectHandoffItems() async {
    final List<Map<String, dynamic>> items = <Map<String, dynamic>>[];
    if (!_shareApplicationHistory) {
      return items;
    }
    try {
      final List<GalleryHistoryModel> recent = await historyService
          .getByPageIndex(0);
      final String deviceId = lanDeviceTrustService.localDeviceId;
      final String deviceName =
          lanDeviceTrustService.localDisplayName.isEmpty
              ? 'This Device'
              : lanDeviceTrustService.localDisplayName;
      for (final GalleryHistoryModel h in recent.take(8)) {
        final int pageIndex = await readProgressService.getReadProgress(
          h.galleryUrl.gid,
        );
        items.add(<String, dynamic>{
          'deviceId': deviceId,
          'deviceName': deviceName,
          'gid': h.galleryUrl.gid,
          'token': h.galleryUrl.token,
          'title': h.title,
          'coverUrl': h.coverUrl,
          'pageIndex': pageIndex,
          'totalPages': h.pageCount,
          'updatedAt': h.publishTime,
        });
      }
    } catch (_) {
      // History/DB may not be initialized in isolated unit tests.
    }
    return items;
  }

  Future<Map<String, dynamic>> handleLanRemoteDownloadGallery(
    Map<String, dynamic> args,
  ) async {
    final gid = args['gid'];
    final token = args['token'];
    if (gid is! int ||
        gid <= 0 ||
        token is! String ||
        !RegExp(r'^[a-z0-9]{10}$').hasMatch(token)) {
      return {'ok': false, 'error': 'lanInvalidGallery'};
    }
    final suppliedUrl = args['galleryUrl'] as String?;
    final parsed =
        suppliedUrl == null || suppliedUrl.isEmpty
            ? GalleryUrl(
              isEH: ehSetting.site.value == 'EH',
              gid: gid,
              token: token,
            )
            : GalleryUrl.tryParse(suppliedUrl);
    if (parsed == null || parsed.gid != gid || parsed.token != token) {
      return {'ok': false, 'error': 'lanInvalidGallery'};
    }
    final host =
        _isLanClient
            ? _runtime.trustService.connectedOffloadPeer(
              permissions: {LanSharePermission.downloads},
              targetDeviceId: args['targetDeviceId'] as String?,
            )
            : null;
    if (host == null) {
      return {'ok': false, 'error': 'lanNoDownloadHost'};
    }
    final ok = await _runtime.trustService.requestDownloadGallery(
      host.deviceId,
      LanRemoteDownloadRequest(
        gid: gid,
        token: token,
        galleryUrl: parsed.url,
        title: args['title'] as String? ?? 'Gallery $gid',
        category: args['category'] as String? ?? '',
        pageCount: args['pageCount'] as int? ?? 0,
        uploader: args['uploader'] as String?,
        publishTime: args['publishTime'] as String? ?? '',
        tags: (args['tags'] as List?)?.whereType<String>().toList() ?? const [],
        downloadOriginalImage:
            args['downloadOriginalImage'] as bool? ??
            downloadSetting.downloadOriginalImageByDefault.value,
      ),
    );
    return {
      'ok': ok,
      'deviceName': host.displayName,
      if (!ok) 'error': 'lanDownloadRejected',
    };
  }

  Future<Map<String, dynamic>> handleLanMoveCacheToHost() async {
    final host =
        _isLanClient
            ? _runtime.trustService.connectedOffloadPeer(
              permissions: {LanSharePermission.imageCache},
              requiresIndexedCache: true,
            )
            : null;
    if (host == null) {
      return {'ok': false, 'message': 'lanNoCacheHost'};
    }
    final migration =
        _cacheMigration ??= _runtime.pushIndexedImageCacheToServer(
          sourceDeviceId: host.deviceId,
          removeUploadedFiles: true,
        );
    try {
      return {'ok': true, 'movedCount': await migration};
    } on Object catch (error) {
      log.warning('LAN cache migration failed: $error');
      return {'ok': false, 'message': 'lanCacheMoveFailed'};
    } finally {
      if (identical(_cacheMigration, migration)) {
        _cacheMigration = null;
      }
    }
  }

  Future<Map<String, dynamic>> handleLanMigrateModelsToHost() async {
    final TrustedLanDevice? host =
        _runtime.trustService.connectedOffloadPeer(
          permissions: const {
            LanSharePermission.imageCache,
            LanSharePermission.downloads,
            LanSharePermission.ocrCompute,
            LanSharePermission.translationCompute,
          },
        ) ??
        _runtime.trustService.trustedDevices
            .cast<TrustedLanDevice?>()
            .firstWhere(
              (TrustedLanDevice? d) =>
                  d != null &&
                  _runtime.trustService.connectionFor(d.deviceId).state ==
                      LanPeerConnectionState.connected,
              orElse: () => null,
            );
    if (host == null) {
      return <String, dynamic>{'ok': false, 'message': 'lanNoComputeHost'};
    }
    final Set<String> remoteInstalled = <String>{};
    try {
      final List<Map<String, dynamic>>? remoteList =
          await _runtime.trustService.listRemoteModels(host.deviceId);
      if (remoteList != null) {
        for (final Map<String, dynamic> m in remoteList) {
          if (m['isInstalled'] == true && m['id'] != null) {
            remoteInstalled.add(m['id'].toString());
          }
        }
      }
    } catch (_) {}

    // Local files go only once the host reports the model as installed. A model
    // it still has to download stays here until the next run.
    int migratedCount = 0;
    int pendingCount = 0;
    int failedCount = 0;

    for (final OnnxModelManifest manifest in OnnxModelStore.manifests) {
      if (manifest.kind == 'asr') {
        continue;
      }
      OnnxModelInstallState state =
          OnnxModelStore.instance.installStates[manifest.id] ??
          OnnxModelInstallState.notInstalled;
      if (state != OnnxModelInstallState.ready) {
        try {
          if (OnnxModelStore.instance.isManifestDownloaded(manifest.id)) {
            state = OnnxModelInstallState.ready;
            OnnxModelStore.instance.installStates[manifest.id] = state;
          }
        } catch (_) {}
      }
      if (state != OnnxModelInstallState.ready) {
        continue;
      }
      final String area = _mapOnnxKindToArea(manifest.kind);
      if (remoteInstalled.contains(manifest.id)) {
        try {
          await OnnxModelStore.instance.deleteManifest(manifest.id);
          migratedCount++;
        } catch (error) {
          log.warning('LAN model migration cleanup failed: $error');
          failedCount++;
        }
        continue;
      }
      final bool ok = await _runtime.trustService.requestRemoteModelDownload(
        host.deviceId,
        id: manifest.id,
        area: area,
      );
      if (ok) {
        pendingCount++;
      } else {
        failedCount++;
      }
    }

    for (final ModelDescriptor model
        in GgufModelStore.instance.catalog.models) {
      ModelInstallState state = ModelInstallState.notInstalled;
      try {
        state = await GgufModelStore.instance.installState(model.id);
      } catch (_) {}
      if (state != ModelInstallState.ready) {
        continue;
      }
      if (remoteInstalled.contains(model.id)) {
        try {
          await GgufModelStore.instance.delete(model.id);
          OnnxModelStore.instance.installStates[model.id] =
              OnnxModelInstallState.notInstalled;
          migratedCount++;
        } catch (error) {
          log.warning('LAN model migration cleanup failed: $error');
          failedCount++;
        }
        continue;
      }
      final bool ok = await _runtime.trustService.requestRemoteModelDownload(
        host.deviceId,
        id: model.id,
        area: 'translation',
      );
      if (ok) {
        pendingCount++;
      } else {
        failedCount++;
      }
    }

    return <String, dynamic>{
      'ok': true,
      'migratedCount': migratedCount,
      'skippedCount': 0,
      'pendingCount': pendingCount,
      'failedCount': failedCount,
      'deviceName': host.displayName,
    };
  }

  Future<Map<String, dynamic>> handleLanMigrateDownloadsToHost() async {
    final TrustedLanDevice? host = _runtime.trustService.connectedOffloadPeer(
      permissions: const {LanSharePermission.downloads},
    );
    if (host == null) {
      return <String, dynamic>{'ok': false, 'message': 'lanNoDownloadHost'};
    }
    final List<GalleryDownloadedData> snapshot =
        List<GalleryDownloadedData>.from(galleryDownloadService.galleries);
    // A gallery taken down upstream can never be downloaded again, so the local
    // files go only after the host confirmed that it holds every page.
    int migratedCount = 0;
    int pendingCount = 0;
    int failedCount = 0;

    for (final GalleryDownloadedData gallery in snapshot) {
      if (await _runtime.trustService.peerHasCompleteGallery(
        host.deviceId,
        gid: gallery.gid,
        pageCount: gallery.pageCount,
        original: gallery.downloadOriginalImage,
      )) {
        final GalleryDownloadInfo? info =
            galleryDownloadService.galleryDownloadInfos[gallery.gid];
        try {
          if (info != null) {
            await galleryDownloadService.deleteGallery(
              info,
              deleteImages: true,
            );
          }
          migratedCount++;
        } catch (error) {
          log.warning(
            'LAN download migration cleanup failed for ${gallery.gid}: $error',
          );
          failedCount++;
        }
        continue;
      }
      final bool ok = await _runtime.trustService.requestDownloadGallery(
        host.deviceId,
        LanRemoteDownloadRequest(
          gid: gallery.gid,
          token: gallery.token,
          galleryUrl: gallery.galleryUrl,
          title: gallery.title,
          category: gallery.category,
          pageCount: gallery.pageCount,
          uploader: gallery.uploader,
          publishTime: gallery.publishTime,
          tags: parseStoredGalleryTags(gallery.tags),
          downloadOriginalImage: gallery.downloadOriginalImage,
        ),
      );
      if (ok) {
        pendingCount++;
      } else {
        failedCount++;
      }
    }

    return <String, dynamic>{
      'ok': true,
      'migratedCount': migratedCount,
      'pendingCount': pendingCount,
      'failedCount': failedCount,
      'deviceName': host.displayName,
    };
  }

  /// Splits the comma separated tag column of a downloaded gallery.
  @visibleForTesting
  static List<String> parseStoredGalleryTags(String raw) => raw
      .split(',')
      .map((String tag) => tag.trim())
      .where((String tag) => tag.isNotEmpty)
      .toList(growable: false);

  Future<Map<String, dynamic>> handleLanGetStatus() async {
    await _ensureLanPrefsLoaded();
    final trust = _runtime.trustService;
    unawaited(trust.reconnectTrustedDiscoveredPeers());
    final List<Map<String, dynamic>> peers =
        trust.discoveredPeers
            .map(
              (LanDiscoveredPeer peer) => <String, dynamic>{
                'peerId': peer.deviceId,
                'name': peer.displayName,
                'host': peer.host,
                'port': peer.port,
                'trusted': trust.trustedDevices.any(
                  (d) => d.deviceId == peer.deviceId,
                ),
                'isLiteEdition': peer.isLiteEdition,
                'galleryCount': null,
              },
            )
            .toList();

    final List<Map<String, dynamic>> trusted =
        trust.trustedDevices
            .map(
              (TrustedLanDevice d) => <String, dynamic>{
                'deviceId': d.deviceId,
                'name': d.displayName,
                'trustedAt': d.pairedAt.toUtc().toIso8601String(),
                'permissions': _permissionsToBridgeKeys(d.permissions),
                'connected':
                    trust.connectionFor(d.deviceId).state ==
                    LanPeerConnectionState.connected,
                'state': trust.connectionFor(d.deviceId).state.name,
                'issue': trust.connectionFor(d.deviceId).issue?.name,
                'lastConnectedAt':
                    d.lastConnectedAt?.toUtc().toIso8601String(),
                'sentBytes': trust.sentBytesFor(d.deviceId),
                'receivedBytes': trust.receivedBytesFor(d.deviceId),
                'transferredBytes': trust.transferredBytesFor(d.deviceId),
                'isLiteEdition': d.isLiteEdition,
              },
            )
            .toList();

    final int connectedPeerCount =
        trust.trustedDevices
            .where(
              (TrustedLanDevice d) =>
                  trust.connectionFor(d.deviceId).state ==
                  LanPeerConnectionState.connected,
            )
            .length;

    final List<Map<String, dynamic>> pendingPairings =
        trust.incomingPairingRequests
            .map(
              (LanIncomingPairingRequest req) => <String, dynamic>{
                'requestId': req.requestId,
                'direction': 'incoming',
                if (req.verificationCode != null)
                  'verificationCode': req.verificationCode,
                'legacy': req.legacy,
                'deviceId': req.peer.deviceId,
                'deviceName': req.peer.displayName,
                'host': req.peer.host,
                'isLiteEdition': req.peer.isLiteEdition,
                'permissions': const <String>[
                  'downloads',
                  'imageCache',
                  'translationResults',
                  'translationCompute',
                  'ocrCompute',
                  'loginState',
                  'syncAccountPool',
                  'applicationHistory',
                  'applicationSettings',
                ],
              },
            )
            .toList();
    pendingPairings.addAll(
      trust.outgoingPairingConfirmations.map(
        (LanOutgoingPairingConfirmation pairing) => <String, dynamic>{
          'requestId': pairing.requestId,
          'direction': 'outgoing',
          'deviceId': pairing.peer.deviceId,
          'deviceName': pairing.peer.displayName,
          'host': pairing.peer.host,
          'isLiteEdition': pairing.peer.isLiteEdition,
          if (pairing.verificationCode != null)
            'verificationCode': pairing.verificationCode,
          'legacy': pairing.legacy,
          'permissions': const <String>[],
        },
      ),
    );

    final List<Map<String, dynamic>> handoffItems =
        await _collectHandoffItems();

    final activeHost = _isLanClient ? trust.connectedOffloadPeer() : null;
    final downloadHost =
        _isLanClient
            ? trust.connectedOffloadPeer(
              permissions: {LanSharePermission.downloads},
            )
            : null;
    return <String, dynamic>{
      'enabled': advancedSetting.enableLanSharing.value,
      'serverRunning': _runtime.isRunning,
      'serverPort': _runtime.serverPort,
      'deviceName': trust.localDisplayName,
      'deviceId': trust.localDeviceId,
      'hostRoleEnabled': advancedSetting.lanServerMode.value,
      'zeroStorage': advancedSetting.lanZeroStorage.value,
      'hasActiveHost': activeHost != null,
      'activeHostName': activeHost?.displayName,
      'activeHostDeviceId': activeHost?.deviceId,
      'downloadHostDeviceId': downloadHost?.deviceId,
      'computeWorkerEnabled': _shareTranslationCompute || _shareOcrCompute,
      'shareDownloads': _shareDownloads,
      'shareImageCache': _shareImageCache,
      'shareTranslationResults': _shareTranslationResults,
      'shareTranslationCompute': _shareTranslationCompute,
      'shareOcrCompute': _shareOcrCompute,
      'shareSuperResolutionCompute': _shareSuperResolutionCompute,
      'shareModelManagement': _shareModelManagement,
      'shareLoginState': _shareLoginState,
      'shareAccountPool': _shareAccountPool,
      'localIsLite': isLiteEdition,
      'anyConnectedPeerIsLite': trust.hasConnectedLitePeer,
      'shareApplicationHistory': _shareApplicationHistory,
      'shareApplicationSettings': _shareApplicationSettings,
      'shareReadProgress': _shareApplicationHistory,
      'peers': peers,
      'trustedDevices': trusted,
      'connectedPeerCount': connectedPeerCount,
      'sentBytes': trust.sentBytes,
      'receivedBytes': trust.receivedBytes,
      'totalTransferredBytes': trust.totalTransferredBytes,
      'pendingPairingRequests': pendingPairings,
      'handoffItems': handoffItems,
    };
  }

  Future<Map<String, dynamic>> handleLanGetHostDashboardStats() async {
    await _ensureLanPrefsLoaded();
    final trust = _runtime.trustService;

    final int downloadedGalleryCount = galleryDownloadService.galleries.length;
    final int localGalleryCount = localGalleryService.allGalleries.length;
    final int totalGalleryCount = downloadedGalleryCount + localGalleryCount;

    int localDownloadBytes = _cachedLocalDownloadBytes;
    int localCacheBytes = _cachedLocalCacheBytes;
    final DateTime now = DateTime.now();
    final bool cacheFresh =
        _dashboardSizesCachedAt != null &&
        now.difference(_dashboardSizesCachedAt!) < const Duration(seconds: 15);
    if (!cacheFresh) {
      int computedDownloadBytes = 0;
      try {
        final Set<String> dirsToSum = <String>{};
        final List<String> candidates = <String>[
          downloadSetting.downloadPath.value.trim(),
          pathService.jhOcrModelDir.path,
          pathService.jhTranslationModelDir.path,
          pathService.jhFishAudioModelDir.path,
          pathService.jhSrModelDir.path,
        ];
        for (final String raw in candidates) {
          if (raw.isEmpty) {
            continue;
          }
          final String normalized = path.normalize(raw);
          if (dirsToSum.any(
            (String existing) =>
                existing == normalized || path.isWithin(existing, normalized),
          )) {
            continue;
          }
          dirsToSum.removeWhere(
            (String existing) => path.isWithin(normalized, existing),
          );
          dirsToSum.add(normalized);
        }
        for (final String dirPath in dirsToSum) {
          computedDownloadBytes += await compute(
            _computeDirectorySizeBytes,
            dirPath,
          );
        }
      } catch (error) {
        log.warning('Failed to compute host storage size: $error');
      }

      int computedCacheBytes = 0;
      try {
        final int pageCacheBytes = await DioCacheDao.getTotalSize();
        final String smartCacheDir = path.join(
          pathService.tempDir.path,
          PathService.smartCacheFolderName,
        );
        final int imageCacheBytes = await compute(
          _computeDirectorySizeBytes,
          smartCacheDir,
        );
        computedCacheBytes = pageCacheBytes + imageCacheBytes;
      } catch (error) {
        log.warning('Failed to compute host cache size: $error');
      }

      localDownloadBytes = computedDownloadBytes;
      localCacheBytes = computedCacheBytes;
      _cachedLocalDownloadBytes = computedDownloadBytes;
      _cachedLocalCacheBytes = computedCacheBytes;
      _dashboardSizesCachedAt = now;
    }

    final List<Map<String, dynamic>> connectedDevices =
        trust.trustedDevices
            .where(
              (TrustedLanDevice d) =>
                  trust.connectionFor(d.deviceId).state ==
                  LanPeerConnectionState.connected,
            )
            .map(
              (TrustedLanDevice d) => <String, dynamic>{
                'deviceId': d.deviceId,
                'name': d.displayName,
                'sendBytesPerSecond': trust.sendRateFor(d.deviceId),
                'receiveBytesPerSecond': trust.receiveRateFor(d.deviceId),
                'sentBytes': trust.sentBytesFor(d.deviceId),
                'receivedBytes': trust.receivedBytesFor(d.deviceId),
                'transferredBytes': trust.transferredBytesFor(d.deviceId),
                'isLiteEdition': d.isLiteEdition,
              },
            )
            .toList();

    final List<Map<String, dynamic>> tasks = <Map<String, dynamic>>[];

    for (final LanComputeHostTaskSnapshot task in _runtime.activeComputeTasks) {
      final String? peerName =
          trust.deviceById(task.remoteDeviceId)?.displayName;
      final String capLabel =
          task.capability == LanComputeCapability.ocr ? 'OCR' : 'Translation';
      tasks.add(<String, dynamic>{
        'id': 'compute:${task.taskId}',
        'kind': 'compute',
        'title':
            peerName != null && peerName.isNotEmpty
                ? '$capLabel · $peerName'
                : capLabel,
        'subtitle': task.capability.wireName,
        'status': task.status,
        'progress': task.progress,
        'deviceName': peerName,
      });
    }

    for (final GalleryDownloadInfo gallery
        in galleryDownloadService.galleryDownloadInfos.values) {
      final GalleryDownloadProgress progress = gallery.downloadProgress;
      if (progress.downloadStatus != DownloadStatus.downloading) {
        continue;
      }
      final double fraction =
          progress.totalCount > 0
              ? (progress.curCount / progress.totalCount).clamp(0.0, 1.0)
              : 0.0;
      tasks.add(<String, dynamic>{
        'id': 'download:${gallery.gid}',
        'kind': 'download',
        'title': gallery.title,
        'subtitle': '${progress.curCount} / ${progress.totalCount}',
        'status': 'running',
        'progress': fraction,
        'deviceName': null,
      });
    }

    for (final MapEntry<String, double> entry
        in _activeModelDownloads.entries) {
      String modelName = entry.key;
      for (final OnnxModelManifest m in OnnxModelStore.manifests) {
        if (m.id == entry.key) {
          modelName = m.displayName;
          break;
        }
      }
      if (modelName == entry.key) {
        for (final ModelDescriptor m
            in GgufModelStore.instance.catalog.models) {
          if (m.id == entry.key) {
            modelName = m.displayName;
            break;
          }
        }
      }
      if (modelName == entry.key) {
        for (final FishAudioModelDescriptor m in FishAudioModelCatalog.models) {
          if (m.id == entry.key) {
            modelName = m.displayName;
            break;
          }
        }
      }
      final Map<String, dynamic>? stats = _activeModelDownloadStats[entry.key];
      final double speedBps =
          (stats?['speedBytesPerSecond'] as num?)?.toDouble() ?? 0.0;
      final int recBytes = (stats?['receivedBytes'] as num?)?.toInt() ?? 0;
      final int totBytes = (stats?['totalBytes'] as num?)?.toInt() ?? 0;
      final String speedLabel = _formatSpeedCompact(speedBps);
      final String subtitle =
          speedLabel.isNotEmpty && totBytes > 0
              ? '$speedLabel · ${_formatBytesCompact(recBytes)} / ${_formatBytesCompact(totBytes)}'
              : speedLabel.isNotEmpty
              ? '$speedLabel · ${entry.key}'
              : entry.key;
      tasks.add(<String, dynamic>{
        'id': 'model:${entry.key}',
        'kind': 'modelDownload',
        'title': modelName,
        'subtitle': subtitle,
        'status': 'running',
        'progress': entry.value.clamp(0.0, 1.0),
        'deviceName': null,
      });
    }

    for (final Map<String, dynamic> task in _activeInferenceTasks.values) {
      tasks.add(Map<String, dynamic>.from(task));
    }

    final int activeTaskCount =
        tasks.where((t) => t['status'] == 'running').length;
    final int queuedTaskCount =
        tasks.where((t) => t['status'] == 'queued').length;

    return <String, dynamic>{
      'downloadedGalleryCount': downloadedGalleryCount,
      'localGalleryCount': localGalleryCount,
      'totalGalleryCount': totalGalleryCount,
      'localDownloadBytes': localDownloadBytes,
      'localCacheBytes': localCacheBytes,
      'sentBytes': trust.sentBytes,
      'receivedBytes': trust.receivedBytes,
      'totalTransferredBytes': trust.totalTransferredBytes,
      'connectedDevices': connectedDevices,
      'activeTaskCount': activeTaskCount,
      'queuedTaskCount': queuedTaskCount,
      'tasks': tasks,
    };
  }

  Future<Map<String, dynamic>> handleLanSetSilentMode(
    Map<String, dynamic> args,
  ) async {
    final bool enabled = args['enabled'] == true;
    try {
      await windowService.setSilentModeActive(enabled);
    } catch (_) {
      // Safe no-op in headless unit tests without an active desktop window.
    }
    return <String, dynamic>{'ok': true, 'enabled': enabled};
  }

  Future<Map<String, dynamic>> handleLanSetEnabled(
    Map<String, dynamic> args,
  ) async {
    final bool enabled = args['enabled'] == true;
    await advancedSetting.saveEnableLanSharing(enabled);
    if (enabled) {
      await lanSharingRuntime.start();
    } else {
      await lanSharingRuntime.stop();
    }
    return <String, dynamic>{
      'ok': true,
      'enabled': advancedSetting.enableLanSharing.value,
    };
  }

  Future<Map<String, dynamic>> handleLanUpdateConfig(
    Map<String, dynamic> args,
  ) async {
    await _ensureLanPrefsLoaded();
    bool lanPrefsChanged = false;
    if (args['hostRoleEnabled'] is bool) {
      await advancedSetting.saveLanServerMode(args['hostRoleEnabled'] as bool);
    }
    if (args['zeroStorage'] is bool) {
      await advancedSetting.saveLanZeroStorage(args['zeroStorage'] as bool);
    }
    if (args['computeWorkerEnabled'] is bool) {
      final bool enabled = args['computeWorkerEnabled'] as bool;
      _shareTranslationCompute = enabled;
      _shareOcrCompute = enabled;
      lanPrefsChanged = true;
    }
    if (args['shareDownloads'] is bool) {
      _shareDownloads = args['shareDownloads'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareImageCache'] is bool) {
      _shareImageCache = args['shareImageCache'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareTranslationResults'] is bool) {
      _shareTranslationResults = args['shareTranslationResults'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareTranslationCompute'] is bool) {
      _shareTranslationCompute = args['shareTranslationCompute'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareOcrCompute'] is bool) {
      _shareOcrCompute = args['shareOcrCompute'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareSuperResolutionCompute'] is bool) {
      _shareSuperResolutionCompute =
          args['shareSuperResolutionCompute'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareModelManagement'] is bool) {
      _shareModelManagement = args['shareModelManagement'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareLoginState'] is bool) {
      _shareLoginState = args['shareLoginState'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareAccountPool'] is bool) {
      _shareAccountPool = args['shareAccountPool'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareApplicationHistory'] is bool) {
      _shareApplicationHistory = args['shareApplicationHistory'] as bool;
      lanPrefsChanged = true;
    } else if (args['shareReadProgress'] is bool) {
      _shareApplicationHistory = args['shareReadProgress'] as bool;
      lanPrefsChanged = true;
    }
    if (args['shareApplicationSettings'] is bool) {
      _shareApplicationSettings = args['shareApplicationSettings'] as bool;
      lanPrefsChanged = true;
    }
    if (lanPrefsChanged) {
      await _persistLanPrefs();
    }
    if (args['deviceName'] is String) {
      final String name = (args['deviceName'] as String).trim();
      if (name.isNotEmpty) {
        await lanDeviceTrustService.setLocalDisplayName(name);
      }
    }
    return <String, dynamic>{'ok': true, 'status': await handleLanGetStatus()};
  }

  /// No schema migration: active page bookmarks are grouped and enriched from
  /// existing download, archive, local gallery, and history stores.
  Future<Map<String, dynamic>> handleBookmarksListGalleries() async {
    final rows =
        await (bookmarkRowsLoader?.call() ??
            readerBookmarkService.listAllActive());
    final grouped = <String, List<ReaderBookmark>>{};
    for (final row in ReaderBookmarkService.mergeAliases(rows)) {
      if (!row.isDeleted && row.pageIndex >= 0) {
        grouped
            .putIfAbsent(
              ReaderBookmarkService.canonicalKey(row.galleryKey),
              () => [],
            )
            .add(row);
      }
    }
    final galleries = <Map<String, dynamic>>[];
    for (final entry in grouped.entries) {
      final pages =
          entry.value..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      final metadata =
          await (bookmarkMetadataLoader != null
              ? bookmarkMetadataLoader!(entry.key)
              : _bookmarkGalleryMetadata(entry.key));
      galleries.add(<String, dynamic>{
        'galleryKey': entry.key,
        'title': entry.key,
        'source': 'online',
        'pageCount': 0,
        ...?metadata,
        'pageIndices': (pages.map((b) => b.pageIndex).toSet().toList()..sort()),
        'latestPageIndex': pages.first.pageIndex,
        'updatedAt': pages.first.updatedAt.toUtc().toIso8601String(),
      });
    }
    galleries.sort(
      (a, b) => DateTime.parse(
        b['updatedAt'] as String,
      ).compareTo(DateTime.parse(a['updatedAt'] as String)),
    );
    return <String, dynamic>{'galleries': galleries};
  }

  Future<Map<String, dynamic>?> _bookmarkGalleryMetadata(String key) async {
    final remembered = await readerBookmarkService.galleryMetadata(key);
    if (key.startsWith('local:')) {
      final path = key.substring(6);
      for (final gallery in localGalleryService.allGalleries) {
        if (p.normalize(gallery.path) == path) {
          return <String, dynamic>{
            ...?remembered,
            ...localGalleryToBridgeMap(gallery),
            'source': 'local',
            'localPath': path,
          };
        }
      }
      return <String, dynamic>{
        ...?remembered,
        'title': remembered?['title'] ?? p.basename(path),
        'source': 'local',
        'localPath': path,
      };
    }
    final gid = key.startsWith('gid:') ? int.tryParse(key.substring(4)) : null;
    if (gid != null) {
      final downloaded = galleryDownloadService.galleryDownloadInfos[gid];
      if (downloaded != null) {
        return <String, dynamic>{
          ...?remembered,
          ...downloadedGalleryToBridgeMap(downloaded),
          'source': 'downloaded',
        };
      }
      for (final archive in archiveDownloadService.archives) {
        if (archive.gid == gid) {
          return <String, dynamic>{
            ...?remembered,
            ...downloadedArchiveToBridgeMap(
              archive,
              archiveDownloadService.archiveDownloadInfos[gid],
            ),
            'source': 'archive',
          };
        }
      }
      if (remembered?['source'] == 'lan') {
        return remembered;
      }
      final row =
          await (appDb.select(appDb.galleryHistoryV2)
            ..where((t) => t.gid.equals(gid))).getSingleOrNull();
      if (row != null) {
        final history = GalleryHistoryModel.fromJson(
          jsonDecode(row.jsonBody) as Map<String, dynamic>,
        );
        return <String, dynamic>{
          ...?remembered,
          ...history.toJson(),
          'gid': gid,
          'token': history.galleryUrl.token,
          'source': 'online',
        };
      }
      return <String, dynamic>{
        ...?remembered,
        'gid': gid,
        'galleryUrl':
            remembered?['galleryUrl'] ??
            await readerBookmarkService.legacyGalleryUrl(key),
        'source': remembered?['source'] ?? 'online',
      };
    }
    if (key.startsWith('url:')) {
      final url = key.substring(4);
      return <String, dynamic>{
        ...?remembered,
        'galleryUrl': url,
        'source': 'online',
      };
    }
    return remembered;
  }

  Future<Map<String, dynamic>> handleLanFetchPeerGalleries(
    Map<String, dynamic> args,
  ) async {
    final String peerId = args['peerId']?.toString() ?? '';
    if (peerId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'lan.fetchPeerGalleries requires peerId',
      );
    }

    final List<LanSharedGallerySummary> shared = await lanDeviceTrustService
        .listDownloadedGalleries(sourceDeviceId: peerId);

    final List<Map<String, dynamic>> galleries =
        shared
            .map(
              (LanSharedGallerySummary g) => <String, dynamic>{
                'gid': g.gid,
                'sourceDeviceId': g.deviceId,
                'token': g.token,
                'galleryUrl': g.galleryUrl,
                'title': g.title,
                'category': g.category,
                'coverUrl': g.coverUrl ?? '',
                'coverWidth': null,
                'coverHeight': null,
                'coverPath': g.coverCachePath,
                'pageCount': g.pageCount,
                'rating': 0.0,
                'hasRated': false,
                'isFavorite': false,
                'favoriteTagIndex': null,
                'favoriteTagName': null,
                'language': null,
                'uploader': g.deviceName,
                'publishTime': g.publishTime,
                'isExpunged': false,
                'tags': const <Map<String, dynamic>>[],
              },
            )
            .toList();

    return <String, dynamic>{'peerId': peerId, 'galleries': galleries};
  }

  Future<Map<String, dynamic>> handleLanTrustPeer(
    Map<String, dynamic> args,
  ) async {
    final String peerId = args['peerId']?.toString() ?? '';
    if (peerId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'lan.trustPeer requires peerId',
      );
    }
    final bool reviewSyncOptions = args['reviewSyncOptions'] == true;
    if (reviewSyncOptions &&
        (args['permissions'] is! List ||
            (args['permissions'] as List).isEmpty)) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'Select at least one sync capability',
      );
    }
    final Set<LanSharePermission> permissions = _bridgeKeysToPermissions(
      args['permissions'],
    );
    if (reviewSyncOptions && permissions.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'No valid sync capabilities selected',
      );
    }
    if (reviewSyncOptions && lanDeviceTrustService.deviceById(peerId) != null) {
      final LanDiscoveredPeer? peer = lanDeviceTrustService.discoveredPeers
          .cast<LanDiscoveredPeer?>()
          .firstWhere((peer) => peer?.deviceId == peerId, orElse: () => null);
      if (peer == null) {
        throw PlatformException(
          code: 'NOT_FOUND',
          message: 'LAN device is no longer available',
        );
      }
      // A paired device needs new grants and a fresh authenticated session,
      // rather than another pairing exchange. Keep its auto-connect preference.
      await lanDeviceTrustService.setPermissions(
        peerId,
        permissions,
        syncSelectionReviewed: true,
      );
      await lanDeviceTrustService.handlePeerDiscovered(peer, connectNow: true);
      unawaited(lanDeviceTrustService.pushSyncPermissions(peerId, permissions));
      return <String, dynamic>{'ok': true};
    }
    await lanDeviceTrustService.trustDiscoveredDevice(
      deviceId: peerId,
      permissions: permissions,
      syncSelectionReviewed: reviewSyncOptions,
    );
    if (reviewSyncOptions) {
      unawaited(lanDeviceTrustService.pushSyncPermissions(peerId, permissions));
    }
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleLanReconnectPeer(
    Map<String, dynamic> args,
  ) async {
    final String deviceId = args['deviceId']?.toString() ?? '';
    if (deviceId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'lan.reconnectPeer requires deviceId',
      );
    }
    final bool connected = await _runtime.reconnect(deviceId);
    return <String, dynamic>{
      'connected': connected,
      'issue': _runtime.trustService.connectionFor(deviceId).issue?.name,
    };
  }

  Future<Map<String, dynamic>> handleLanRevokePeer(
    Map<String, dynamic> args,
  ) async {
    final String deviceId = args['deviceId']?.toString() ?? '';
    if (deviceId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'lan.revokePeer requires deviceId',
      );
    }
    await lanDeviceTrustService.revokeTrust(deviceId);
    return <String, dynamic>{'ok': true};
  }

  Future<Map<String, dynamic>> handleLanRespondPairingRequest(
    Map<String, dynamic> args,
  ) async {
    final String requestId = args['requestId']?.toString() ?? '';
    if (requestId.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'lan.respondPairingRequest requires requestId',
      );
    }
    final bool approve = args['approve'] == true;
    // This device's own pairing, waiting for its user to compare the code.
    if (lanDeviceTrustService.respondOutgoingPairing(requestId, approve)) {
      return <String, dynamic>{'ok': true, 'approved': approve};
    }
    final LanIncomingPairingRequest? matching = lanDeviceTrustService
        .incomingPairingRequests
        .cast<LanIncomingPairingRequest?>()
        .firstWhere(
          (LanIncomingPairingRequest? r) =>
              r != null &&
              (r.requestId == requestId || r.peer.deviceId == requestId),
          orElse: () => null,
        );
    if (matching == null) {
      throw PlatformException(
        code: 'NOT_FOUND',
        message: 'Pending pairing request not found: $requestId',
      );
    }

    if (approve) {
      if (args['reviewSyncOptions'] == true &&
          (args['permissions'] is! List ||
              (args['permissions'] as List).isEmpty)) {
        throw PlatformException(
          code: 'INVALID_ARGS',
          message: 'Select at least one sync capability',
        );
      }
      final Set<LanSharePermission> permissions = _bridgeKeysToPermissions(
        args['permissions'],
      );
      await lanDeviceTrustService.acceptIncomingPairing(
        deviceId: matching.peer.deviceId,
        permissions: permissions,
        syncSelectionReviewed: args['reviewSyncOptions'] == true,
        requestId: matching.requestId,
        acceptInsecureLegacy: args['acceptInsecureLegacy'] == true,
      );
      if (args['reviewSyncOptions'] == true && permissions.isNotEmpty) {
        unawaited(
          lanDeviceTrustService.pushSyncPermissions(
            matching.peer.deviceId,
            permissions,
          ),
        );
      }
    } else {
      lanDeviceTrustService.declineIncomingPairing(
        matching.peer.deviceId,
        requestId: matching.requestId,
      );
    }

    return <String, dynamic>{'ok': true, 'approved': approve};
  }

  Future<Map<String, dynamic>> handleLanTriggerHandoffSync() async {
    if (lanDeviceTrustService.localDeviceId.isEmpty) {
      return <String, dynamic>{'ok': true, 'syncedCount': 0};
    }
    int syncedCount = 0;
    try {
      for (final TrustedLanDevice device
          in lanDeviceTrustService.trustedDevices.toList()) {
        if (lanDeviceTrustService.connectionFor(device.deviceId).state !=
            LanPeerConnectionState.connected) {
          continue;
        }
        final LanUnifiedStatePayload? pulled = await lanDeviceTrustService
            .requestApplicationHistory(sourceDeviceId: device.deviceId);
        if (pulled != null) {
          syncedCount += await lanUnifiedStateService.importHistory(pulled);
          final LanUnifiedStatePayload merged = await lanUnifiedStateService
              .exportHistory(
                sourceDeviceId: lanDeviceTrustService.localDeviceId,
              );
          await lanDeviceTrustService.pushHistoryToPeer(
            device.deviceId,
            merged,
          );
        }
      }
    } catch (_) {
      // Safe fallback when DB/runtime is not initialized in unit tests.
    }
    return <String, dynamic>{'ok': true, 'syncedCount': syncedCount};
  }

  // ---------------------------------------------------------------------------
  // Download Subpages & Archive Bot
  // ---------------------------------------------------------------------------

  Map<String, dynamic> handleDownloadGetExtraScanPaths() {
    List<String> paths = <String>[];
    try {
      paths = List<String>.from(downloadSetting.extraGalleryScanPath);
    } catch (_) {}
    return <String, dynamic>{'paths': paths};
  }

  Future<Map<String, dynamic>> handleDownloadAddExtraScanPath(
    Map<String, dynamic> args,
  ) async {
    final String newPath = args['path']?.toString().trim() ?? '';
    if (newPath.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'download.addExtraScanPath requires non-empty path',
      );
    }
    await downloadSetting.addExtraGalleryScanPath(newPath);
    return <String, dynamic>{
      'ok': true,
      'paths': List<String>.from(downloadSetting.extraGalleryScanPath),
    };
  }

  Future<Map<String, dynamic>> handleDownloadRemoveExtraScanPath(
    Map<String, dynamic> args,
  ) async {
    final String targetPath = args['path']?.toString().trim() ?? '';
    if (targetPath.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'download.removeExtraScanPath requires non-empty path',
      );
    }
    await downloadSetting.removeExtraGalleryScanPath(targetPath);
    return <String, dynamic>{
      'ok': true,
      'paths': List<String>.from(downloadSetting.extraGalleryScanPath),
    };
  }

  Map<String, dynamic> handleArchiveBotGetStatus() {
    return <String, dynamic>{
      'botType': archiveBotSetting.botType.value.name,
      'apiAddress': archiveBotSetting.apiAddress.value,
      'hasApiKey': archiveBotSetting.apiKey.value?.isNotEmpty == true,
      'isReady': archiveBotSetting.isReady,
      'useProxyServer': archiveBotSetting.preferBotSource.value,
      'supportsCheckIn': archiveBotSetting.botType.value.supportsCheckIn,
    };
  }

  Future<Map<String, dynamic>> handleArchiveBotSaveConfig(
    Map<String, dynamic> args,
  ) async {
    final ArchiveBotType type = _parseEnumByName(
      ArchiveBotType.values,
      args['botType']?.toString(),
      archiveBotSetting.botType.value,
    );
    final String? address = resolveBridgeCredential(
      args: args,
      valueKey: 'apiAddress',
      clearKey: 'clearApiAddress',
      current: archiveBotSetting.apiAddress.value,
    );
    final String? apiKey = resolveBridgeCredential(
      args: args,
      valueKey: 'apiKey',
      clearKey: 'clearApiKey',
      current: archiveBotSetting.apiKey.value,
    );

    await archiveBotSetting.saveConfig(
      type: type,
      address: address,
      key: apiKey,
    );
    if (args['useProxyServer'] is bool) {
      await archiveBotSetting.savePreferBotSource(
        args['useProxyServer'] as bool,
      );
    }
    return <String, dynamic>{'ok': true, 'isReady': archiveBotSetting.isReady};
  }

  Future<Map<String, dynamic>> handleArchiveBotCheckIn() async {
    if (!archiveBotSetting.isReady) {
      throw PlatformException(
        code: 'NOT_CONFIGURED',
        message: 'Archive bot is not configured',
      );
    }
    final ArchiveBotResponse response = await archiveBotRequest.requestCheckIn(
      botType: archiveBotSetting.botType.value,
      apiAddress: archiveBotSetting.apiAddress.value!,
      apiKey: archiveBotSetting.apiKey.value!,
    );
    if (!response.isSuccess) {
      return <String, dynamic>{
        'ok': false,
        'message': response.errorMessage,
        'getGP': null,
        'currentGP': null,
      };
    }
    final checkIn = archiveBotSetting.botType.value.parseCheckIn(response.data);
    return <String, dynamic>{
      'ok': true,
      'message': null,
      'getGP': checkIn.getGP,
      'currentGP': checkIn.currentGP,
    };
  }

  // ---------------------------------------------------------------------------
  // AI / Inference / Translation / Super-Res
  // ---------------------------------------------------------------------------

  bool _lanModelHandlersRegistered = false;

  void ensureLanModelHandlersRegistered() {
    if (_lanModelHandlersRegistered) {
      return;
    }
    _lanModelHandlersRegistered = true;
    _runtime.trustService.onPeerConnected = (String deviceId) {
      _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
        'section': 'lan',
        'key': 'peerConnected',
        'value': deviceId,
      });
    };
    _runtime.remoteModelListHandler = () async {
      final Map<String, dynamic> res = await handleAIListModels();
      return (res['models'] as List? ?? const [])
          .whereType<Map>()
          .map((m) => Map<String, dynamic>.from(m))
          .toList(growable: false);
    };
    _runtime.remoteModelDownloadHandler = (String id, String area) async {
      final Map<String, dynamic> res = await handleAIDownloadModel(
        <String, dynamic>{'id': id, 'area': area},
      );
      return res['ok'] == true;
    };
    _runtime.remoteModelDeleteHandler = (String id, String? area) async {
      final Map<String, dynamic> res = await handleAIDeleteModel(
        <String, dynamic>{'id': id, 'area': area ?? ''},
      );
      return res['ok'] == true;
    };
    _runtime.remoteModelSelectHandler = (String id, String area) async {
      final Map<String, dynamic> res = await handleAISelectModel(
        <String, dynamic>{'id': id, 'area': area},
      );
      return res['ok'] == true;
    };
    _runtime.remoteTtsSynthesizeHandler = (Map<String, dynamic> params) async {
      final String text = params['text']?.toString().trim() ?? '';
      if (text.isEmpty) {
        return null;
      }
      final String sessionKey = params['_sessionKey']?.toString() ?? '';
      final String taskId = 'lan-tts:${DateTime.now().microsecondsSinceEpoch}';
      final String? modelId = params['modelId']?.toString();
      final FishAudioCancelToken cancelToken = FishAudioCancelToken();
      _registerActiveTaskCanceller(
        taskId,
        cancelToken.cancel,
        sessionKey: sessionKey,
      );
      _activeInferenceTasks[taskId] = <String, dynamic>{
        'id': taskId,
        'kind': 'inference',
        'title': 'LAN Fish Audio TTS',
        'subtitle':
            modelId?.isNotEmpty == true
                ? modelId!
                : (fishAudioSetting.selectedModelId.value ?? 'Fish Audio'),
        'status': 'running',
        'progress': null,
        'deviceName': null,
      };
      final Stopwatch sw = Stopwatch()..start();
      final List<Map<String, dynamic>>? refs =
          params['references'] is List
              ? (params['references'] as List)
                  .whereType<Map>()
                  .map((m) => Map<String, dynamic>.from(m))
                  .toList(growable: false)
              : null;
      final String? refTextParam = params['referenceText']?.toString();
      log.info(
        'LAN remote TTS start: task=$taskId model=${modelId ?? fishAudioSetting.selectedModelId.value ?? 'default'} '
        'textChars=${text.length} refs=${refs?.length ?? 0} '
        'refTextChars=${refTextParam?.length ?? 0}',
      );
      try {
        final List<int> audio = await fishAudioSpeechService
            .synthesizeAudioBytesCached(
              text: text,
              modelIdOverride: modelId,
              referencesOverride: refs,
              referenceAudioTextOverride: refTextParam,
              temperatureOverride: (params['temperature'] as num?)?.toDouble(),
              topPOverride: (params['topP'] as num?)?.toDouble(),
              repetitionPenaltyOverride:
                  (params['repetitionPenalty'] as num?)?.toDouble(),
              seedOverride: (params['seed'] as num?)?.toInt(),
              emotionStyleOverride: params['emotionStyle']?.toString(),
              toneModeOverride: params['toneMode']?.toString(),
              customToneInstructOverride:
                  params['customToneInstruct']?.toString(),
              forceRegenerate: params['forceRegenerate'] == true,
              cancelToken: cancelToken,
            );
        log.info(
          'LAN remote TTS done: task=$taskId bytes=${audio.length} '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );
        return audio;
      } catch (error, stackTrace) {
        log.error(
          'LAN remote TTS synthesis failed: task=$taskId '
          'elapsed=${sw.elapsedMilliseconds}ms',
          error,
          stackTrace,
        );
        return null;
      } finally {
        _unregisterActiveTaskCanceller(taskId, sessionKey: sessionKey);
        _activeInferenceTasks.remove(taskId);
      }
    };
    _runtime.remoteSuperResolveCancelHandler = _remoteSrTasks.cancel;
    _runtime.onPeerSessionClosed = (String sessionKey) {
      _remoteSrTasks.cancelAllForSession(sessionKey);
      final Set<String>? peerTasks = _peerActiveTaskIds.remove(sessionKey);
      if (peerTasks != null) {
        for (final String tid in peerTasks) {
          _activeTaskCancellers.remove(tid)?.call();
          _activeInferenceTasks.remove(tid);
        }
      }
    };
    _runtime.remoteSuperResolveHandler = (Map<String, dynamic> params) async {
      final String peerDeviceId = params['_deviceId']?.toString() ?? '';
      final String sessionKey = params['_sessionKey']?.toString() ?? '';
      final String peerRequestId = params['_requestId']?.toString() ?? '';
      final String requestedModelId = params['modelId']?.toString().trim() ?? '';
      String activeModelId = superResolutionSetting.onnxModelId.value;
      if (requestedModelId.isNotEmpty &&
          OnnxModelStore.instance.manifestOf(requestedModelId)?.kind ==
              'superResolution' &&
          OnnxModelStore.instance.isManifestDownloaded(requestedModelId)) {
        activeModelId = requestedModelId;
      } else if (!OnnxModelStore.instance.isManifestDownloaded(activeModelId)) {
        for (final OnnxModelManifest m in OnnxModelStore.manifests) {
          if (m.kind == 'superResolution' &&
              OnnxModelStore.instance.isManifestDownloaded(m.id)) {
            activeModelId = m.id;
            break;
          }
        }
      }
      final String taskId = 'lan-sr:${DateTime.now().microsecondsSinceEpoch}';
      _activeInferenceTasks[taskId] = <String, dynamic>{
        'id': taskId,
        'kind': 'inference',
        'title': 'LAN Super-Resolution',
        'subtitle': activeModelId,
        'status': 'running',
        'progress': null,
        'deviceName': null,
      };
      _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
        'section': 'lan',
        'key': 'tasks',
        'value': 'started',
      });
      File? tempIn;
      File? tempOut;
      try {
        final int? rawMaxEdge = (params['maxOutputLongEdge'] as num?)?.toInt();
        final int? maxOutputLongEdge =
            rawMaxEdge != null && rawMaxEdge >= 512 && rawMaxEdge <= 12000
                ? rawMaxEdge
                : null;
        List<int>? inputBytes;
        String? inputPathOverride;
        final Object? rawBytes = params['imageBytes'];
        if (rawBytes is List<int> && rawBytes.isNotEmpty) {
          inputBytes = rawBytes;
        } else {
          final String encoded = params['imageData']?.toString() ?? '';
          if (encoded.isNotEmpty) {
            try {
              inputBytes = base64Url.decode(base64Url.normalize(encoded));
            } catch (_) {
              try {
                inputBytes = base64Decode(encoded);
              } catch (_) {
                return null;
              }
            }
          }
        }
        final Directory srCacheDir = Directory(
          path.join(pathService.tempDir.path, 'reader-super-resolution'),
        );
        File? fastLocalCacheFile;
        if ((inputBytes == null || inputBytes.isEmpty) &&
            peerDeviceId.isNotEmpty) {
          final File? localFile = await _runtime
              .resolveLocalImageFileForRemoteSr(
                deviceId: peerDeviceId,
                galleryUrl: params['galleryUrl']?.toString(),
                pageIndex: (params['pageIndex'] as num?)?.toInt(),
                imagePageHref: params['imagePageHref']?.toString(),
              );
          if (localFile != null) {
            inputPathOverride = localFile.path;
            final FileStat st = await localFile.stat();
            final String fastHash =
                sha256
                    .convert(
                      utf8.encode(
                        '${localFile.path}|${st.size}|'
                        '${st.modified.millisecondsSinceEpoch}|'
                        '$activeModelId|webp80|edge:${maxOutputLongEdge ?? 0}',
                      ),
                    )
                    .toString();
            final File fastCandidate = File(
              path.join(srCacheDir.path, 'lan-sr-fast-$fastHash.webp'),
            );
            if (await fastCandidate.exists() &&
                await fastCandidate.length() > 0) {
              return await fastCandidate.readAsBytes();
            }
            fastLocalCacheFile = fastCandidate;
          }
        }
        if (inputPathOverride == null &&
            (inputBytes == null || inputBytes.isEmpty)) {
          return null;
        }
        final engine_contract.SuperResolutionEngine? engine = engineRegistry
            .findSuperResolution('onnx-super-resolution');
        if (engine == null ||
            !OnnxModelStore.instance.isManifestDownloaded(activeModelId)) {
          return null;
        }
        final int scale = OnnxModelStore.instance.superResolutionScaleFor(
          activeModelId,
        );
        final File cachedSrWebpFile;
        final File cachedSrPngFile;
        if (fastLocalCacheFile != null) {
          cachedSrWebpFile = fastLocalCacheFile;
          cachedSrPngFile = File(
            fastLocalCacheFile.path.replaceFirst(RegExp(r'\.webp$'), '.png'),
          );
          if (await cachedSrPngFile.exists() &&
              await cachedSrPngFile.length() > 0) {
            return await cachedSrPngFile.readAsBytes();
          }
        } else {
          final String srHash =
              sha256
                  .convert(<int>[
                    ...inputBytes!,
                    ...utf8.encode(
                      '|$activeModelId|webp80|edge:${maxOutputLongEdge ?? 0}',
                    ),
                  ])
                  .toString();
          cachedSrWebpFile = File(
            path.join(srCacheDir.path, 'lan-sr-$srHash.webp'),
          );
          cachedSrPngFile = File(
            path.join(srCacheDir.path, 'lan-sr-$srHash.png'),
          );
          if (await cachedSrWebpFile.exists() &&
              await cachedSrWebpFile.length() > 0) {
            return await cachedSrWebpFile.readAsBytes();
          }
          if (await cachedSrPngFile.exists() &&
              await cachedSrPngFile.length() > 0) {
            return await cachedSrPngFile.readAsBytes();
          }
        }
        final Directory tempDir = pathService.tempDir;
        await tempDir.create(recursive: true);
        await srCacheDir.create(recursive: true);
        final String stamp =
            '${DateTime.now().microsecondsSinceEpoch}_${++_srTempSeq}';
        final String effectiveInputPath;
        int inputByteCount = inputBytes?.length ?? 0;
        if (inputPathOverride != null) {
          effectiveInputPath = inputPathOverride;
          if (inputByteCount == 0) {
            try {
              inputByteCount = (await File(inputPathOverride).stat()).size;
            } on Object {
              // Best-effort size for diagnostics log.
            }
          }
        } else {
          tempIn = File(path.join(tempDir.path, 'lan_sr_in_$stamp.img'));
          await tempIn.writeAsBytes(inputBytes!, flush: true);
          effectiveInputPath = tempIn.path;
        }
        tempOut = File(path.join(tempDir.path, 'lan_sr_out_$stamp.webp'));
        final Stopwatch sw = Stopwatch()..start();
        log.info(
          'LAN remote super-resolution start: task=$taskId model=$activeModelId '
          'requestedModel=$requestedModelId scale=${scale}x '
          'maxEdge=${maxOutputLongEdge ?? 'none'} '
          'src=${inputPathOverride != null ? 'local' : 'upload'} '
          'inBytes=$inputByteCount',
        );
        final engine_contract.EngineTask<String> task = engine.upscale(
          engine_contract.ImageProcessingRequest(
            imagePath: effectiveInputPath,
            outputPath: tempOut.path,
            configuration: <String, dynamic>{
              'modelId': activeModelId,
              if (maxOutputLongEdge != null)
                'maxOutputLongEdge': maxOutputLongEdge,
            },
          ),
          scale: scale,
        );
        _remoteSrTasks.register(sessionKey, peerRequestId, task.cancel);
        _registerActiveTaskCanceller(
          taskId,
          task.cancel,
          sessionKey: sessionKey,
        );
        final String outputPath = await task.future;
        final File outFile = File(outputPath);
        if (!await outFile.exists() || await outFile.length() == 0) {
          log.warning(
            'LAN remote super-resolution produced empty output: task=$taskId '
            'elapsed=${sw.elapsedMilliseconds}ms',
          );
          return null;
        }
        final Uint8List outBytes = await outFile.readAsBytes();
        final bool isWebp =
            outBytes.length >= 12 &&
            outBytes[0] == 0x52 &&
            outBytes[1] == 0x49 &&
            outBytes[2] == 0x46 &&
            outBytes[3] == 0x46 &&
            outBytes[8] == 0x57 &&
            outBytes[9] == 0x45 &&
            outBytes[10] == 0x42 &&
            outBytes[11] == 0x50;
        log.info(
          'LAN remote super-resolution done (${isWebp ? 'webp q80' : 'png fallback'}): '
          'task=$taskId model=$activeModelId outBytes=${outBytes.length} '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );
        final File cacheTarget = isWebp ? cachedSrWebpFile : cachedSrPngFile;
        try {
          final File tmpCache = File(
            '${cacheTarget.path}.tmp-${DateTime.now().microsecondsSinceEpoch}_${++_srTempSeq}',
          );
          await tmpCache.writeAsBytes(outBytes, flush: true);
          await tmpCache.rename(cacheTarget.path);
          unawaited(_pruneSrCacheDir(srCacheDir));
        } on Object {
          // Best-effort host SR caching.
        }
        return outBytes;
      } catch (error, stackTrace) {
        log.error('LAN remote super-resolution failed: task=$taskId', error, stackTrace);
        return null;
      } finally {
        _unregisterActiveTaskCanceller(taskId, sessionKey: sessionKey);
        _remoteSrTasks.remove(sessionKey, peerRequestId);
        _activeInferenceTasks.remove(taskId);
        _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'lan',
          'key': 'tasks',
          'value': 'finished',
        });
        if (tempIn != null && await tempIn.exists()) {
          await tempIn.delete();
        }
        if (tempOut != null && await tempOut.exists()) {
          await tempOut.delete();
        }
      }
    };
    _runtime.remoteInpaintEmbedHandler = (Map<String, dynamic> params) async {
      final Object? rawTranslation = params['translation'];
      if (rawTranslation is! Map) {
        return null;
      }
      List<int> inputBytes;
      final Object? rawBytes = params['imageBytes'];
      if (rawBytes is List<int> && rawBytes.isNotEmpty) {
        inputBytes = rawBytes;
      } else {
        final String encoded = params['imageData']?.toString() ?? '';
        if (encoded.isEmpty) {
          return null;
        }
        try {
          inputBytes = base64Url.decode(base64Url.normalize(encoded));
        } catch (_) {
          try {
            inputBytes = base64Decode(encoded);
          } catch (_) {
            return null;
          }
        }
      }
      if (inputBytes.isEmpty) {
        return null;
      }
      final String rawHash = params['sourceHash']?.toString() ?? '';
      final String shortHash =
          rawHash.length >= 8 ? rawHash.substring(0, 8) : rawHash;
      final String taskId =
          'lan-inpaint:${DateTime.now().microsecondsSinceEpoch}';
      _activeInferenceTasks[taskId] = <String, dynamic>{
        'id': taskId,
        'kind': 'inference',
        'title': 'LAN Inpainting & Embed',
        'subtitle': shortHash,
        'status': 'running',
        'progress': null,
        'deviceName': null,
      };
      final Directory tempDir = pathService.tempDir;
      await tempDir.create(recursive: true);
      final String stamp = '${DateTime.now().microsecondsSinceEpoch}';
      final File tempIn = File(
        path.join(tempDir.path, 'lan_inpaint_in_$stamp.img'),
      );
      try {
        await tempIn.writeAsBytes(inputBytes, flush: true);
        final ImageTranslationResult tr =
            ImageTranslationResult.successFromJson(
              Map<String, dynamic>.from(rawTranslation),
            );
        final InpaintingResult repair = await imageInpaintingService
            .detectAndRepair(
              requestKey: taskId,
              sourcePath: tempIn.path,
              translation: tr,
              force: params['force'] == true,
            )
            .whenComplete(() => imageInpaintingService.forgetResult(taskId));
        final String? outPath = repair.translatedImagePath ?? repair.outputPath;
        if (repair.status != InpaintingStatus.success || outPath == null) {
          return null;
        }
        final File outFile = File(outPath);
        if (!await outFile.exists() || await outFile.length() == 0) {
          return null;
        }
        return (
          bytes: await outFile.readAsBytes(),
          embedded: repair.translatedImagePath != null,
        );
      } catch (error) {
        log.warning('LAN remote inpaint/embed failed: $error');
        return null;
      } finally {
        _activeInferenceTasks.remove(taskId);
        if (await tempIn.exists()) {
          await tempIn.delete();
        }
      }
    };
  }

  Map<String, dynamic> handleAIGetStatus() {
    ensureLanModelHandlersRegistered();
    final Map<String, dynamic> translationMap =
        _safeDecodeConfig(imageTranslationSetting.toConfigString)
          ..remove('translatorApiKey')
          ..['translatorApiKeyConfigured'] =
              imageTranslationSetting.translatorApiKey.value
                  ?.trim()
                  .isNotEmpty ==
              true;
    final Map<String, dynamic> inferenceMap = _safeDecodeConfig(
      inferenceSetting.toConfigString,
    )..['inferenceDeviceId'] = advancedSetting.lanPreferredServerDeviceId.value;
    return <String, dynamic>{
      'inference': inferenceMap,
      'imageTranslation': translationMap,
      'superResolution': _safeDecodeConfig(
        superResolutionSetting.toConfigString,
      ),
      'fishAudio': _safeDecodeConfig(fishAudioSetting.toConfigString),
    };
  }

  Future<void> _imageTranslationConfigTail = Future<void>.value();

  String _aiDeviceProfileKey(String deviceId) {
    final String trimmed = deviceId.trim();
    return trimmed.isEmpty ? 'local' : trimmed;
  }

  Future<Map<String, dynamic>> _loadAiDeviceProfiles() async {
    try {
      final String? raw = await localConfigService.read(
        configKey: ConfigEnum.inferenceSetting,
        subConfigKey: _aiDeviceProfilesSubKey,
      );
      if (raw != null && raw.isNotEmpty) {
        return coerceBridgeMap(jsonDecode(raw));
      }
    } catch (_) {
      // Safe fallback when DB is unavailable in isolated tests.
    }
    return <String, dynamic>{};
  }

  Future<void> _saveAiDeviceProfiles(Map<String, dynamic> profiles) async {
    try {
      await localConfigService.write(
        configKey: ConfigEnum.inferenceSetting,
        subConfigKey: _aiDeviceProfilesSubKey,
        value: jsonEncode(profiles),
      );
    } catch (_) {
      // Safe fallback when DB is unavailable in isolated tests.
    }
  }

  Map<String, dynamic> _snapshotCurrentAiProfile() {
    final Map<String, dynamic> translation = _safeDecodeConfig(
      imageTranslationSetting.toConfigString,
    )..remove('translatorApiKey');
    return <String, dynamic>{
      'imageTranslation': translation,
      'superResolution': _safeDecodeConfig(
        superResolutionSetting.toConfigString,
      ),
      'fishAudio': _safeDecodeConfig(fishAudioSetting.toConfigString),
    };
  }

  Future<void> _saveActiveDeviceAiProfile() async {
    final String key = _aiDeviceProfileKey(
      advancedSetting.lanPreferredServerDeviceId.value,
    );
    final Map<String, dynamic> profiles = await _loadAiDeviceProfiles();
    profiles[key] = _snapshotCurrentAiProfile();
    await _saveAiDeviceProfiles(profiles);
  }

  Future<void> _applyAiProfile(Map<String, dynamic> profile) async {
    final Object? rawTranslation = profile['imageTranslation'];
    if (rawTranslation is Map) {
      final Map<String, dynamic> incoming = coerceBridgeMap(rawTranslation)
        ..remove('translatorApiKey');
      final Map<String, dynamic> current = _safeDecodeConfig(
        imageTranslationSetting.toConfigString,
      );
      current.addAll(incoming);
      imageTranslationSetting.applyBeanConfig(jsonEncode(current));
      await imageTranslationSetting.saveBeanConfig();
    }
    final Object? rawSr = profile['superResolution'];
    if (rawSr is Map) {
      final Map<String, dynamic> current = _safeDecodeConfig(
        superResolutionSetting.toConfigString,
      )..addAll(coerceBridgeMap(rawSr));
      superResolutionSetting.applyBeanConfig(jsonEncode(current));
      await superResolutionSetting.saveBeanConfig();
    }
    final Object? rawFish = profile['fishAudio'];
    if (rawFish is Map) {
      final Map<String, dynamic> current = _safeDecodeConfig(
        fishAudioSetting.toConfigString,
      )..addAll(coerceBridgeMap(rawFish));
      fishAudioSetting.applyBeanConfig(jsonEncode(current));
      await fishAudioSetting.saveBeanConfig();
    }
  }

  Future<Map<String, dynamic>> handleAIUpdateConfig(
    Map<String, dynamic> args,
  ) async {
    final String area = args['area']?.toString() ?? '';
    final Map<String, dynamic> values = coerceBridgeMap(args['values']);
    if (values.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'ai.updateConfig requires non-empty values',
      );
    }

    switch (area) {
      case 'inference':
        if (values.containsKey('inferenceDeviceId')) {
          final String oldDeviceId =
              advancedSetting.lanPreferredServerDeviceId.value;
          final String newDeviceId =
              values['inferenceDeviceId']?.toString() ?? '';
          final String oldKey = _aiDeviceProfileKey(oldDeviceId);
          final String newKey = _aiDeviceProfileKey(newDeviceId);
          if (newKey != oldKey) {
            final Map<String, dynamic> profiles = await _loadAiDeviceProfiles();
            profiles[oldKey] = _snapshotCurrentAiProfile();
            await _saveAiDeviceProfiles(profiles);
            await advancedSetting.saveLanPreferredServerDeviceId(newDeviceId);
            final Object? savedTarget = profiles[newKey];
            if (savedTarget is Map) {
              await _applyAiProfile(coerceBridgeMap(savedTarget));
            }
            _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
              'section': 'ai',
              'key': 'inferenceDeviceSwitched',
              'value': newDeviceId,
            });
          } else {
            await advancedSetting.saveLanPreferredServerDeviceId(newDeviceId);
          }
        }
        final Map<String, dynamic> rest = Map<String, dynamic>.from(values)
          ..remove('inferenceDeviceId');
        if (rest.isNotEmpty) {
          final Map<String, dynamic> merged = _safeDecodeConfig(
            inferenceSetting.toConfigString,
          )..addAll(rest);
          inferenceSetting.applyBeanConfig(jsonEncode(merged));
          await inferenceSetting.saveBeanConfig();
        }
        return <String, dynamic>{'ok': true, 'area': area};
      case 'imageTranslation':
        final next = _imageTranslationConfigTail.then((_) async {
          final prior = imageTranslationSetting.toConfigString();
          final merged = coerceBridgeMap(jsonDecode(prior))..addAll(values);
          if (values.containsKey('translatorApiKey')) {
            final key = (values['translatorApiKey'] as String?)?.trim();
            merged['translatorApiKey'] =
                key == null || key.isEmpty ? null : key;
          }
          try {
            imageTranslationSetting.applyBeanConfig(jsonEncode(merged));
            await imageTranslationSetting.saveBeanConfig();
          } catch (_) {
            imageTranslationSetting.applyBeanConfig(prior);
            rethrow;
          }
        });
        _imageTranslationConfigTail = next.then<void>(
          (_) {},
          onError: (Object _, StackTrace __) {},
        );
        await next;
        await _saveActiveDeviceAiProfile();
        final bool autoTranslate =
            (Platform.isIOS || Platform.isMacOS) &&
            imageTranslationSetting.autoTranslateGalleryText.value &&
            imageTranslationSetting.usesAppleOnDeviceTranslation;
        return <String, dynamic>{
          'ok': true,
          'area': area,
          'autoTranslateGalleryText': autoTranslate,
        };
      case 'superResolution':
        final Map<String, dynamic> merged = _safeDecodeConfig(
          superResolutionSetting.toConfigString,
        )..addAll(values);
        superResolutionSetting.applyBeanConfig(jsonEncode(merged));
        await superResolutionSetting.saveBeanConfig();
        await _saveActiveDeviceAiProfile();
        return <String, dynamic>{'ok': true, 'area': area};
      case 'fishAudio':
        final Map<String, dynamic> merged = _safeDecodeConfig(
          fishAudioSetting.toConfigString,
        )..addAll(values);
        fishAudioSetting.applyBeanConfig(jsonEncode(merged));
        await fishAudioSetting.saveBeanConfig();
        await _saveActiveDeviceAiProfile();
        return <String, dynamic>{'ok': true, 'area': area};
      default:
        throw PlatformException(
          code: 'INVALID_AREA',
          message: 'Unsupported AI config area: $area',
        );
    }
  }

  Future<Map<String, dynamic>> handleAITranslateGalleryText(
    Map<String, dynamic> args,
  ) async {
    final String text = args['text']?.toString() ?? '';
    final bool enabled =
        (Platform.isIOS || Platform.isMacOS) &&
        imageTranslationSetting.autoTranslateGalleryText.value &&
        imageTranslationSetting.usesAppleOnDeviceTranslation;
    if (!enabled || text.trim().isEmpty) {
      return <String, dynamic>{
        'text': text,
        'translated': text,
        'enabled': enabled,
      };
    }
    final String taskId = 'translate:${DateTime.now().microsecondsSinceEpoch}';
    _activeInferenceTasks[taskId] = <String, dynamic>{
      'id': taskId,
      'kind': 'inference',
      'title': 'Gallery Text Translation',
      'subtitle': text.length > 36 ? '${text.substring(0, 36)}…' : text,
      'status': 'running',
      'progress': null,
      'deviceName': null,
    };
    try {
      final String translated =
          await imageTranslationService.translateGalleryText(text);
      return <String, dynamic>{
        'text': text,
        'translated': translated,
        'enabled': true,
      };
    } finally {
      _activeInferenceTasks.remove(taskId);
    }
  }

  Future<Map<String, dynamic>> handleAITranscribeReferenceAudio(
    Map<String, dynamic> args,
  ) async {
    final String requestedPath = args['path']?.toString().trim() ?? '';
    // The setting stores a path relative to the data directory.
    final String audioPath =
        fishAudioSetting.resolveReferenceAudioPath(
          requestedPath.isEmpty ? null : requestedPath,
        ) ??
        '';
    if (audioPath.isEmpty) {
      return <String, dynamic>{
        'ok': false,
        'error': '未选择参考音频文件',
      };
    }
    try {
      final ({String text, String language, int elapsedMs}) res =
          await onnxWhisperAsrService.transcribeFile(
            audioPath,
            autoDownload: args['autoDownload'] != false,
          );
      if (args['save'] != false && res.text.isNotEmpty) {
        await fishAudioSetting.saveReferenceAudioText(res.text);
        _emit(NativeBridgeEvent.settingsChanged, <String, dynamic>{
          'section': 'ai',
          'key': 'fishAudio',
          'value': 'referenceAudioText',
        });
      }
      return <String, dynamic>{
        'ok': true,
        'text': res.text,
        'language': res.language,
        'elapsedMs': res.elapsedMs,
      };
    } on Object catch (error) {
      log.warning('Whisper-Tiny ASR failed for $audioPath: $error');
      return <String, dynamic>{
        'ok': false,
        'error': error.toString(),
      };
    }
  }

  String _formatSizeLabel(int bytes) {
    if (bytes <= 0) {
      return '';
    }
    final double mb = bytes / (1024 * 1024);
    if (mb >= 1024) {
      return '${(mb / 1024).toStringAsFixed(2)} GB';
    }
    return '${mb.toStringAsFixed(1)} MB';
  }

  String _mapOnnxKindToArea(String kind) {
    switch (kind) {
      case 'ocr':
        return 'ocr';
      case 'superResolution':
        return 'superResolution';
      case 'detection':
      case 'segmentation':
        return 'detection';
      case 'asr':
        return 'asr';
      case 'colorEnhancement':
        return 'colorEnhancement';
      case 'inpaint':
      default:
        return 'inpaint';
    }
  }

  FishAudioEvaluationResult? _cachedFishAudioEval;

  Future<FishAudioEvaluationResult> _resolveFishAudioEvaluation() async {
    if (_cachedFishAudioEval != null) {
      return _cachedFishAudioEval!;
    }
    String storagePath = '';
    try {
      storagePath = pathService.jhFishAudioModelDir.path;
    } catch (_) {
      storagePath = '';
    }
    final FishAudioHostEnvironment env = await FishAudioHostProbe().probe(
      storagePath: storagePath,
    );
    _cachedFishAudioEval = FishAudioModelCatalog.evaluateForHost(env);
    return _cachedFishAudioEval!;
  }

  Future<Map<String, dynamic>> handleAIListModels([
    Map<String, dynamic>? args,
  ]) async {
    ensureLanModelHandlersRegistered();
    final String remoteDeviceId = args?['deviceId']?.toString().trim() ?? '';
    if (remoteDeviceId.isNotEmpty) {
      final List<Map<String, dynamic>>? remote =
          await _runtime.trustService.listRemoteModels(remoteDeviceId);
      return <String, dynamic>{
        'models': remote ?? const <Map<String, dynamic>>[],
      };
    }
    if (!kEnableBundledAi) {
      return <String, dynamic>{
        'models': const <Map<String, dynamic>>[],
        'edition': kAppEdition,
        'enableBundledAi': false,
      };
    }
    final List<Map<String, dynamic>> models = <Map<String, dynamic>>[];

    for (final OnnxModelManifest manifest in OnnxModelStore.manifests) {
      final String area = _mapOnnxKindToArea(manifest.kind);
      final int totalBytes = manifest.files.fold<int>(
        0,
        (int sum, OnnxModelFile f) => sum + f.sizeBytes,
      );
      OnnxModelInstallState state =
          OnnxModelStore.instance.installStates[manifest.id] ??
          OnnxModelInstallState.notInstalled;
      if (state != OnnxModelInstallState.ready) {
        try {
          if (OnnxModelStore.instance.isManifestDownloaded(manifest.id)) {
            state = OnnxModelInstallState.ready;
            OnnxModelStore.instance.installStates[manifest.id] = state;
          }
        } catch (_) {
          // PathService may not be initialized in isolated unit tests.
        }
      }
      final bool isDownloading = _activeModelDownloads.containsKey(manifest.id);
      final bool isVerifying =
          _activeModelDownloadStats[manifest.id]?['verifying'] == true;
      final bool isSelected = switch (area) {
        'ocr' => imageTranslationSetting.onnxModelId.value == manifest.id,
        'superResolution' =>
          superResolutionSetting.onnxModelId.value == manifest.id,
        'detection' => imageTranslationSetting.enableBubbleDetection.value,
        'inpaint' =>
          imageTranslationSetting.imageProcessingDisplayMode.value ==
              ImageProcessingDisplayMode.repairedBackgroundEmbeddedText,
        _ => false,
      };
      models.add(<String, dynamic>{
        'id': manifest.id,
        'area': area,
        'architecture': manifest.architecture,
        'name': manifest.displayName,
        'description': manifest.description,
        'sizeLabel': _formatSizeLabel(totalBytes),
        'isInstalled': state == OnnxModelInstallState.ready,
        'isDownloading': isDownloading,
        'isVerifying': isVerifying,
        'isSelected': isSelected,
        'recommended': false,
        'recommendationReason': null,
        'progress':
            _activeModelDownloads[manifest.id] ??
            (state == OnnxModelInstallState.ready ? 1.0 : 0.0),
      });
    }

    for (final ModelDescriptor model
        in GgufModelStore.instance.catalog.models) {
      bool installed = false;
      try {
        installed =
            await GgufModelStore.instance.installState(model.id) ==
            ModelInstallState.ready;
      } catch (_) {
        // PathService may not be initialized in unit tests.
      }
      final String sizeLabel =
          model.totalBytes > 0
              ? _formatSizeLabel(model.totalBytes)
              : (model.artifacts.firstOrNull?.sizeLabel ?? '');
      final bool isDownloading = _activeModelDownloads.containsKey(model.id);
      final bool isVerifying =
          _activeModelDownloadStats[model.id]?['verifying'] == true;
      models.add(<String, dynamic>{
        'id': model.id,
        'area': 'translation',
        'name': model.displayName,
        'description': model.description,
        'sizeLabel': sizeLabel.isEmpty ? null : sizeLabel,
        'isInstalled': installed,
        'isDownloading': isDownloading,
        'isVerifying': isVerifying,
        'isSelected': imageTranslationSetting.localModelId.value == model.id,
        'recommended': false,
        'recommendationReason': null,
        'progress': _activeModelDownloads[model.id] ?? (installed ? 1.0 : 0.0),
      });
    }

    final FishAudioEvaluationResult eval = await _resolveFishAudioEvaluation();
    for (final FishAudioModelRecommendation rec in eval.all) {
      final FishAudioModelDescriptor model = rec.model;
      bool installed = false;
      try {
        installed =
            await FishAudioModelStore.instance.installState(model.id) ==
            ModelInstallState.ready;
      } catch (_) {
        // PathService may not be initialized in unit tests.
      }
      final bool isDownloading = _activeModelDownloads.containsKey(model.id);
      final bool isVerifying =
          _activeModelDownloadStats[model.id]?['verifying'] == true;
      final bool runtimeReady =
          installed &&
          await FishAudioModelStore.instance.runtimeReady(
            model,
            endpointUrl: fishAudioSetting.endpointUrl.value,
          );
      models.add(<String, dynamic>{
        'id': model.id,
        'area': 'voice',
        'name': model.displayName,
        'description': model.description,
        'sizeLabel': model.sizeLabel,
        'isInstalled': installed,
        'isDownloading': isDownloading,
        'isVerifying': isVerifying,
        'isSelected': fishAudioSetting.selectedModelId.value == model.id,
        'recommended': rec.isRecommended,
        'recommendationReason': rec.reasonText,
        // Unlike the other models, voice needs a runtime installed separately.
        if (installed) 'runtimeReady': runtimeReady,
        if (installed && !runtimeReady)
          if (FishAudioModelStore.instance.runtime.canInstall(
            model.runtimeKind,
          ))
            'runtimeInstallable': true
          else
            'runtimeCommand': model.buildLaunchCommand(
              modelDir:
                  FishAudioModelStore.instance.modelDirectory(model.id).path,
              port:
                  Uri.tryParse(fishAudioSetting.endpointUrl.value)?.port ??
                  8080,
            ),
        'isInstallingRuntime':
            _activeModelDownloadStats[model.id]?['installingRuntime'] == true,
        if (_voiceRuntimeErrors[model.id] != null)
          'runtimeError': _voiceRuntimeErrors[model.id],
        'progress': _activeModelDownloads[model.id] ?? (installed ? 1.0 : 0.0),
      });
    }

    return <String, dynamic>{'models': models};
  }

  Future<Map<String, dynamic>> handleAIDownloadModel(
    Map<String, dynamic> args,
  ) async {
    final String id = args['id']?.toString().trim() ?? '';
    final String area = args['area']?.toString().trim() ?? '';
    if (id.isEmpty || area.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'ai.downloadModel requires id and area',
      );
    }
    String remoteDeviceId = args['deviceId']?.toString().trim() ?? '';
    if (remoteDeviceId.isEmpty && !kEnableBundledAi) {
      throw PlatformException(
        code: 'LITE_EDITION',
        message: 'Lite edition does not bundle local AI models',
      );
    }
    final bool isVoiceModel =
        area == 'voice' || FishAudioModelCatalog.find(id) != null;
    if (remoteDeviceId.isEmpty &&
        isVoiceModel &&
        (Platform.isIOS || Platform.isAndroid)) {
      final TrustedLanDevice? host =
          _runtime.trustService.connectedOffloadPeer(
            permissions: const {
              LanSharePermission.imageCache,
              LanSharePermission.downloads,
              LanSharePermission.ocrCompute,
              LanSharePermission.translationCompute,
            },
          ) ??
          _runtime.trustService.trustedDevices.cast<TrustedLanDevice?>().firstWhere(
            (TrustedLanDevice? d) =>
                d != null &&
                _runtime.trustService.connectionFor(d.deviceId).state ==
                    LanPeerConnectionState.connected,
            orElse: () => null,
          );
      if (host == null) {
        throw PlatformException(
          code: 'LAN_HOST_REQUIRED',
          message: '移动端不本地运行语音模型，请先连接局域网主机',
        );
      }
      remoteDeviceId = host.deviceId;
    }
    if (remoteDeviceId.isNotEmpty) {
      final bool ok = await _runtime.trustService.requestRemoteModelDownload(
        remoteDeviceId,
        id: id,
        area: area,
      );
      if (!ok) {
        throw _remoteModelRejected();
      }
      return <String, dynamic>{
        'ok': ok,
        'started': ok,
        'remote': true,
        'deviceId': remoteDeviceId,
        'id': id,
        'area': area,
      };
    }

    if (_activeModelDownloads.containsKey(id)) {
      return <String, dynamic>{
        'ok': true,
        'started': false,
        'id': id,
        'area': area,
      };
    }

    final OnnxModelManifest? onnx = OnnxModelStore.instance.manifestOf(id);
    if (onnx != null) {
      _activeModelDownloads[id] = 0.0;
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': area,
        'progress': 0.0,
        'status': 'downloading',
        'error': null,
      });

      unawaited(
        OnnxModelStore.instance
            .downloadManifest(
              id,
              onVerifying: () => _emitModelVerifying(id, area),
              // Already counts every file of the manifest.
              onProgress: (String fileId, int received, int total) {
                _emitThrottledModelProgress(
                  id: id,
                  area: area,
                  progress:
                      total > 0 ? (received / total).clamp(0.0, 0.99) : 0.0,
                  receivedBytes: received,
                  totalBytes: total,
                );
              },
            )
            .then((_) {
              OnnxModelStore.instance.installStates[id] =
                  OnnxModelInstallState.ready;
              _cancelledModelDownloads.remove(id);
              _activeModelDownloads.remove(id);
              _activeModelDownloadStats.remove(id);
              _invalidateDashboardSizesCache();
              _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
                'id': id,
                'area': area,
                'progress': 1.0,
                'status': 'installed',
                'error': null,
              });
            })
            .catchError((Object error) {
              _emitModelDownloadEnded(id, area, error);
            }),
      );

      return <String, dynamic>{
        'ok': true,
        'started': true,
        'id': id,
        'area': area,
      };
    }

    final bool isGguf = GgufModelStore.instance.catalog.models.any(
      (ModelDescriptor m) => m.id == id,
    );
    if (isGguf) {
      _activeModelDownloads[id] = 0.0;
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': area,
        'progress': 0.0,
        'status': 'downloading',
        'error': null,
      });

      unawaited(
        GgufModelStore.instance
            .download(
              id,
              onVerifying: () => _emitModelVerifying(id, area),
              onProgress: (GgufDownloadProgress p) {
                final double progress =
                    p.totalBytes > 0
                        ? (p.totalReceivedBytes / p.totalBytes).clamp(0.0, 0.99)
                        : 0.0;
                _emitThrottledModelProgress(
                  id: id,
                  area: area,
                  progress: progress,
                  receivedBytes: p.totalReceivedBytes,
                  totalBytes: p.totalBytes,
                  speedOverride:
                      p.speedBytesPerSecond > 0 ? p.speedBytesPerSecond : null,
                );
              },
            )
            .then((_) {
              OnnxModelStore.instance.installStates[id] =
                  OnnxModelInstallState.ready;
              _cancelledModelDownloads.remove(id);
              _activeModelDownloads.remove(id);
              _activeModelDownloadStats.remove(id);
              _invalidateDashboardSizesCache();
              _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
                'id': id,
                'area': area,
                'progress': 1.0,
                'status': 'installed',
                'error': null,
              });
            })
            .catchError((Object error) {
              _emitModelDownloadEnded(id, area, error);
            }),
      );

      return <String, dynamic>{
        'ok': true,
        'started': true,
        'id': id,
        'area': area,
      };
    }

    final FishAudioModelDescriptor? fishModel = FishAudioModelCatalog.find(id);
    if (fishModel != null) {
      _activeModelDownloads[id] = 0.0;
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': 'voice',
        'progress': 0.0,
        'status': 'downloading',
        'error': null,
      });

      unawaited(_downloadVoiceModel(fishModel));

      return <String, dynamic>{
        'ok': true,
        'started': true,
        'id': id,
        'area': 'voice',
      };
    }

    throw PlatformException(
      code: 'NOT_FOUND',
      message: 'Unknown AI model id: $id',
    );
  }

  /// Most often the host has not granted this device model management.
  PlatformException _remoteModelRejected() {
    final String translated = 'lanModelRequestRejected'.tr;
    return PlatformException(
      code: 'LAN_MODEL_REJECTED',
      message:
          translated == 'lanModelRequestRejected'
              ? 'The host declined. Allow "Model management" for this device on the host.'
              : translated,
    );
  }

  Future<Map<String, dynamic>> handleAIDeleteModel(
    Map<String, dynamic> args,
  ) async {
    final String id = args['id']?.toString().trim() ?? '';
    final String area = args['area']?.toString().trim() ?? '';
    if (id.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'ai.deleteModel requires id',
      );
    }
    final String remoteDeviceId = args['deviceId']?.toString().trim() ?? '';
    if (remoteDeviceId.isNotEmpty) {
      final bool ok = await _runtime.trustService.requestRemoteModelDelete(
        remoteDeviceId,
        id: id,
        area: area.isEmpty ? null : area,
      );
      if (!ok) {
        throw _remoteModelRejected();
      }
      return <String, dynamic>{
        'ok': ok,
        'remote': true,
        'deviceId': remoteDeviceId,
        'id': id,
        'area': area,
      };
    }

    if (_activeModelDownloads.containsKey(id)) {
      _cancelledModelDownloads.add(id);
    }
    final OnnxModelManifest? onnx = OnnxModelStore.instance.manifestOf(id);
    if (onnx != null) {
      await OnnxModelStore.instance.deleteManifest(id);
      final String resolvedArea =
          area.isNotEmpty ? area : _mapOnnxKindToArea(onnx.kind);
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': resolvedArea,
        'progress': 0.0,
        'status': 'not_installed',
        'error': null,
      });
      return <String, dynamic>{'ok': true, 'id': id, 'area': resolvedArea};
    }

    final bool isGguf = GgufModelStore.instance.catalog.models.any(
      (ModelDescriptor m) => m.id == id,
    );
    if (isGguf) {
      await GgufModelStore.instance.delete(id);
      unawaited(_runtime.refreshComputeCapabilities());
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': 'translation',
        'progress': 0.0,
        'status': 'not_installed',
        'error': null,
      });
      return <String, dynamic>{'ok': true, 'id': id, 'area': area};
    }

    if (FishAudioModelCatalog.find(id) != null) {
      await FishAudioModelStore.instance.delete(id);
      if (fishAudioSetting.selectedModelId.value == id) {
        await fishAudioSetting.saveSelectedModelId(null);
      }
      _emit(NativeBridgeEvent.aiModelProgress, <String, dynamic>{
        'id': id,
        'area': 'voice',
        'progress': 0.0,
        'status': 'not_installed',
        'error': null,
      });
      return <String, dynamic>{'ok': true, 'id': id, 'area': 'voice'};
    }

    throw PlatformException(
      code: 'NOT_FOUND',
      message: 'Unknown AI model id: $id',
    );
  }

  Future<Map<String, dynamic>> handleAISelectModel(
    Map<String, dynamic> args,
  ) async {
    final String id = args['id']?.toString().trim() ?? '';
    final String area = args['area']?.toString().trim() ?? '';
    if (id.isEmpty || area.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'ai.selectModel requires id and area',
      );
    }
    final String remoteDeviceId = args['deviceId']?.toString().trim() ?? '';
    bool remoteOk = true;
    if (remoteDeviceId.isNotEmpty) {
      remoteOk = await _runtime.trustService.requestRemoteModelSelect(
        remoteDeviceId,
        id: id,
        area: area,
      );
    }

    switch (area) {
      case 'ocr':
        await imageTranslationSetting.saveOnnxModelId(id);
        break;
      case 'superResolution':
        await superResolutionSetting.saveOnnxModelId(id);
        break;
      case 'translation':
        await imageTranslationSetting.saveLocalModelId(id);
        break;
      case 'detection':
        await imageTranslationSetting.saveEnableBubbleDetection(true);
        break;
      case 'inpaint':
        await imageTranslationSetting.saveImageProcessingDisplayMode(
          ImageProcessingDisplayMode.repairedBackgroundEmbeddedText,
        );
        break;
      case 'voice':
        final FishAudioModelDescriptor? model = FishAudioModelCatalog.find(id);
        if (model == null) {
          throw PlatformException(
            code: 'NOT_FOUND',
            message: 'Unknown Fish Audio model id: $id',
          );
        }
        try {
          if (remoteDeviceId.isEmpty) {
            await FishAudioModelStore.instance.writeRuntimeConfig(
              model,
              endpointUrl: fishAudioSetting.endpointUrl.value,
            );
          }
        } catch (_) {
          // Allow config selection even if storage directory is unavailable in tests.
        }
        await fishAudioSetting.saveSelectedModelId(id);
        await fishAudioSetting.saveEnabled(true);
        break;
      default:
        throw PlatformException(
          code: 'INVALID_AREA',
          message: 'Unsupported AI model area: $area',
        );
    }

    return <String, dynamic>{
      'ok': remoteOk,
      'id': id,
      'area': area,
      if (remoteDeviceId.isNotEmpty) 'remote': true,
    };
  }

  Future<Map<String, dynamic>> handleAISpeakText(
    Map<String, dynamic> args,
  ) async {
    final int pageIndex = (args['pageIndex'] as num?)?.toInt() ?? 0;
    final String text = args['text']?.toString() ?? '';
    final bool forceRegenerate = args['forceRegenerate'] == true;
    final bool returnAudioPath = args['returnAudioPath'] == true;
    if (args['interrupt'] == true) {
      // Page turn: stop this page but keep the next page's prefetch running.
      await fishAudioSpeechService.stop(keepPrefetch: true);
      return <String, dynamic>{'ok': true};
    }
    if (args['prefetch'] == true) {
      // Background cache fill: no task entry and no visible state.
      unawaited(fishAudioSpeechService.prefetch(text: text));
      return <String, dynamic>{'ok': true};
    }
    final String taskId = 'tts:${DateTime.now().microsecondsSinceEpoch}';
    _activeInferenceTasks[taskId] = <String, dynamic>{
      'id': taskId,
      'kind': 'inference',
      'title': 'Fish Audio TTS · P${pageIndex + 1}',
      'subtitle': fishAudioSetting.selectedModelId.value ?? 'Fish Audio',
      'status': 'running',
      'progress': null,
      'deviceName': null,
    };
    try {
      if (returnAudioPath) {
        if (_runtime.isMobileZeroStorageActive) {
          final List<int> bytes = await fishAudioSpeechService
              .synthesizeToBytes(
                pageIndex: pageIndex,
                text: text,
                forceRegenerate: forceRegenerate,
              );
          return <String, dynamic>{
            'ok': true,
            'audioBase64': base64Encode(bytes),
            'speed': fishAudioSetting.speechSpeed.value,
            'volume': fishAudioSetting.speechVolume.value,
          };
        }
        final File file = await fishAudioSpeechService.synthesizeToFile(
          pageIndex: pageIndex,
          text: text,
          forceRegenerate: forceRegenerate,
        );
        return <String, dynamic>{
          'ok': true,
          'audioPath': file.path,
          'speed': fishAudioSetting.speechSpeed.value,
          'volume': fishAudioSetting.speechVolume.value,
        };
      }
      await fishAudioSpeechService.speakText(
        pageIndex: pageIndex,
        text: text,
        forceRegenerate: forceRegenerate,
      );
      return <String, dynamic>{'ok': true};
    } on FishAudioCancelledException {
      return <String, dynamic>{'ok': false, 'cancelled': true};
    } finally {
      _activeInferenceTasks.remove(taskId);
    }
  }

  Future<Map<String, dynamic>> handleAIStopSpeech() async {
    await fishAudioSpeechService.stop();
    return <String, dynamic>{'ok': true};
  }

  // ---------------------------------------------------------------------------
  // Cloud Sync
  // ---------------------------------------------------------------------------

  Map<String, dynamic> handleCloudGetStatus() {
    return <String, dynamic>{
      'hasLoggedIn': userSetting.hasLoggedIn(),
      'configCount': CloudConfigService.configTypeVersionMap.length,
    };
  }

  Future<Map<String, dynamic>> handleCloudListConfigs() async {
    final JHResponse response = await jhRequest.requestListConfig(
      parser: JHResponseParser.commonParse,
    );
    final List<dynamic> rows =
        response.data is List ? response.data as List : [];
    final List<Map<String, dynamic>> configs =
        rows.whereType<Map>().map((Map raw) {
          final Map<String, dynamic> m = coerceBridgeMap(raw);
          return <String, dynamic>{
            'id': (m['id'] as num?)?.toInt() ?? 0,
            'shareCode': m['shareCode']?.toString() ?? '',
            'type': m['type']?.toString() ?? '',
            'version': m['version']?.toString() ?? '',
            'ctime': m['ctime']?.toString() ?? '',
          };
        }).toList();
    return <String, dynamic>{'configs': configs};
  }

  Future<Map<String, dynamic>> handleCloudUploadConfig(
    Map<String, dynamic> args,
  ) async {
    final String rawType = args['type']?.toString() ?? '';
    final CloudConfigTypeEnum type = _parseEnumByName(
      CloudConfigTypeEnum.values,
      rawType,
      CloudConfigTypeEnum.quickSearch,
    );
    final CloudConfig? local = await cloudConfigService.getLocalConfig(type);
    if (local == null) {
      return <String, dynamic>{'ok': false, 'shareCode': null};
    }
    final JHResponse response = await jhRequest.requestBatchUploadConfig(
      configs: <({int type, String version, String config})>[
        (type: local.type.code, version: local.version, config: local.config),
      ],
      parser: JHResponseParser.commonParse,
    );
    return <String, dynamic>{
      'ok': response.isSuccess,
      'shareCode': response.data?.toString(),
    };
  }

  Future<Map<String, dynamic>> handleCloudDownloadConfig(
    Map<String, dynamic> args,
  ) async {
    final String shareCode = args['shareCode']?.toString().trim() ?? '';
    if (shareCode.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'cloud.downloadConfig requires shareCode',
      );
    }
    final JHResponse response = await jhRequest.requestConfigByShareCode(
      shareCode: shareCode,
      parser: JHResponseParser.commonParse,
    );
    if (!response.isSuccess || response.data is! Map) {
      return <String, dynamic>{'ok': false};
    }
    final CloudConfig config = CloudConfig.fromJson(
      coerceBridgeMap(response.data),
    );
    await cloudConfigService.importConfig(config);
    return <String, dynamic>{'ok': true};
  }

  // ---------------------------------------------------------------------------
  // Logs
  // ---------------------------------------------------------------------------

  Future<Directory?> _resolveLogsDir() async {
    final Future<Directory?> Function()? custom = _logsDirectoryProvider;
    if (custom != null) {
      return custom();
    }
    final String? dirPath = log.logDirPath;
    if (dirPath == null || dirPath.isEmpty) {
      return null;
    }
    return Directory(dirPath);
  }

  Future<Map<String, dynamic>> handleLogsListFiles() async {
    final Directory? dir = await _resolveLogsDir();
    if (dir == null || !await dir.exists()) {
      return <String, dynamic>{'files': const <Map<String, dynamic>>[]};
    }

    final List<File> logFiles =
        dir.listSync().whereType<File>().toList()..sort(
          (File a, File b) =>
              b.statSync().modified.compareTo(a.statSync().modified),
        );

    return <String, dynamic>{
      'files':
          logFiles.map((File f) {
            final FileStat st = f.statSync();
            return <String, dynamic>{
              'name': p.basename(f.path),
              'path': f.path,
              'sizeBytes': st.size,
              'modifiedAt': st.modified.toUtc().toIso8601String(),
            };
          }).toList(),
    };
  }

  Future<Map<String, dynamic>> handleLogsReadFile(
    Map<String, dynamic> args,
  ) async {
    final String filePath = args['path']?.toString() ?? '';
    final int maxBytes = (args['maxBytes'] as num?)?.toInt() ?? 262144;
    if (filePath.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'logs.readFile requires path',
      );
    }

    final Directory? logsDir = await _resolveLogsDir();
    if (logsDir != null) {
      final String canonicalDir = p.canonicalize(logsDir.path);
      final String canonicalTarget = p.canonicalize(filePath);
      if (!p.isWithin(canonicalDir, canonicalTarget)) {
        throw PlatformException(
          code: 'FORBIDDEN',
          message: 'Log path outside log directory',
        );
      }
    }

    final File file = File(filePath);
    if (!await file.exists()) {
      throw PlatformException(
        code: 'NOT_FOUND',
        message: 'Log file not found: $filePath',
      );
    }

    final List<int> bytes = await file.readAsBytes();
    final bool truncated = bytes.length > maxBytes;
    final List<int> slice =
        truncated ? bytes.sublist(bytes.length - maxBytes) : bytes;

    return <String, dynamic>{
      'path': filePath,
      'content': utf8.decode(slice, allowMalformed: true),
      'truncated': truncated,
    };
  }

  Future<Map<String, dynamic>> handleLogsUploadToLan(
    Map<String, dynamic> args,
  ) async {
    final String? deviceId = (args['deviceId'] as String?)?.trim();
    final int uploaded = await _runtime.uploadRecentLogsToHost(
      deviceId: deviceId?.isNotEmpty == true ? deviceId : null,
    );
    return <String, dynamic>{'ok': uploaded > 0, 'uploadedCount': uploaded};
  }

  Future<Map<String, dynamic>> handleLogsClearAll() async {
    final Directory? dir = await _resolveLogsDir();
    if (dir == null || !await dir.exists()) {
      return <String, dynamic>{'ok': true, 'deletedCount': 0};
    }

    int deleted = 0;
    for (final FileSystemEntity entity in dir.listSync()) {
      if (entity is File) {
        await entity.delete();
        deleted++;
      } else if (entity is Directory && p.basename(entity.path) == 'remote') {
        // Logs other devices uploaded over the LAN.
        deleted += entity.listSync(recursive: true).whereType<File>().length;
        await entity.delete(recursive: true);
      }
    }
    return <String, dynamic>{'ok': true, 'deletedCount': deleted};
  }

  // ---------------------------------------------------------------------------
  // Detailed Settings Sections
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> handleSettingsGetDetailedSection(
    Map<String, dynamic> args,
  ) async {
    final String section = (args['section']?.toString() ?? '').toLowerCase();
    Map<String, dynamic> values;

    switch (section) {
      case 'style':
        values = _safeDecodeConfig(styleSetting.toConfigString);
        values['themeMode'] = themeModeToBridgeString(
          styleSetting.themeMode.value,
        );
        values['listMode'] = styleSetting.listMode.value.name;
        values['lightThemeColor'] =
            styleSetting.lightThemeColor.value.toARGB32();
        values['darkThemeColor'] = styleSetting.darkThemeColor.value.toARGB32();
        values['pageListMode'] = styleSetting.nativePageListMode.map(
          (String route, ListMode mode) => MapEntry(route, mode.name),
        );
        break;
      case 'read':
        await _ensureReadPrefsLoaded();
        values = _safeDecodeConfig(readSetting.toConfigString);
        values['readDirection'] = readSetting.readDirection.value.name;
        values['preloadPageCount'] = readSetting.preloadPageCount.value;
        values['displayFirstPageAlone'] =
            readSetting.displayFirstPageAlone.value;
        values['enablePageTurnByVolumeKeys'] =
            readSetting.enablePageTurnByVolumeKeys.value;
        values['enableDoubleTapToScaleUp'] =
            readSetting.enableDoubleTapToScaleUp.value;
        values['showThumbnails'] = readSetting.showThumbnails.value;
        values['showStatusInfo'] = readSetting.showStatusInfo.value;
        values['autoModeInterval'] = readSetting.autoModeInterval.value;
        values['enableImmersiveMode'] = readSetting.enableImmersiveMode.value;
        values['keepScreenAwakeWhenReading'] =
            readSetting.keepScreenAwakeWhenReading.value;
        values['enableTappingToTurnPage'] = _enableTappingToTurnPage;
        values['reverseTurnPageDirection'] = _reverseTurnPageDirection;
        values['enableKeyboardNavigation'] = _enableKeyboardNavigation;
        values['wheelScrollSpeed'] = mouseSetting.wheelScrollSpeed.value;
        final reloadBinding =
            keyboardShortcutSetting
                .bindingsFor(ReadAction.reloadCurrentImage)
                .whereType<ReadActionBinding>()
                .firstOrNull;
        values['reloadImageBinding'] =
            reloadBinding?.isKeyboard == true
                ? reloadBinding?.logicalKey?.keyLabel.toLowerCase() ?? 'none'
                : reloadBinding?.type.name ?? 'none';
        values['keyboardShortcuts'] = _safeDecodeConfig(
          keyboardShortcutSetting.toConfigString,
        );
        break;
      case 'preference':
        values = _safeDecodeConfig(preferenceSetting.toConfigString)
          ..['enableTagZHSearchOrderOptimization'] =
              preferenceSetting.enableTagZHSearchOrderOptimization.value
          ..['tagOrderOptimizationState'] =
              tagSearchOrderOptimizationService.loadingState.value.name
          ..['tagOrderOptimizationVersion'] =
              tagSearchOrderOptimizationService.version.value
          ..['tagOrderOptimizationProgress'] =
              tagSearchOrderOptimizationService.downloadProgress.value;
        break;
      case 'performance':
        values = _safeDecodeConfig(performanceSetting.toConfigString);
        break;
      case 'security':
        values = <String, dynamic>{
          'enableBlur': securitySetting.enableBlur.value,
          'enablePasswordAuth': securitySetting.enablePasswordAuth.value,
          'enableBiometricAuth': securitySetting.enableBiometricAuth.value,
          'enableAuthOnResume': securitySetting.enableAuthOnResume.value,
          'hideImagesInAlbum': securitySetting.hideImagesInAlbum.value,
          'supportBiometricAuth': securitySetting.supportBiometricAuth,
          'encryptedPassword': securitySetting.encryptedPassword.value,
        };
        break;
      case 'advanced':
        values = _safeDecodeConfig(advancedSetting.toConfigString);
        break;
      case 'network':
        values = handleNetworkGetProxyConfig();
        break;
      case 'download':
        values = _safeDecodeConfig(downloadSetting.toConfigString);
        values['downloadOriginalImageByDefault'] =
            downloadSetting.downloadOriginalImageByDefault.value;
        values['downloadTaskConcurrency'] =
            downloadSetting.downloadTaskConcurrency.value;
        values['maximum'] = downloadSetting.maximum.value;
        values['periodMs'] = downloadSetting.period.value.inMilliseconds;
        values['downloadAllGalleriesOfSamePriority'] =
            downloadSetting.downloadAllGalleriesOfSamePriority.value;
        values['restoreTasksAutomatically'] =
            downloadSetting.restoreTasksAutomatically.value;
        values['deleteArchiveFileAfterDownload'] =
            downloadSetting.deleteArchiveFileAfterDownload.value;
        values['archiveDownloadIsolateCount'] =
            downloadSetting.archiveDownloadIsolateCount.value;
        break;
      case 'eh':
        values =
            _safeDecodeConfig(ehSetting.toConfigString)
              ..addAll(_safeDecodeConfig(siteSetting.toConfigString))
              ..['enableTagTranslation'] =
                  preferenceSetting.enableTagZHTranslation.value;
        break;
      case 'about':
        String version = 'unknown';
        String buildNumber = '0';
        try {
          final PackageInfo info = await PackageInfo.fromPlatform();
          version = info.version;
          buildNumber = info.buildNumber;
        } catch (_) {}
        values = <String, dynamic>{
          'appName': 'JHenTai-Next',
          'version': version,
          'buildNumber': buildNumber,
          'protocolVersion': kNativeBridgeProtocolVersion,
          'repositoryUrl': 'https://github.com/NeuronCState/JHenTai-Next',
        };
        break;
      default:
        throw PlatformException(
          code: 'INVALID_SECTION',
          message: 'Unsupported detailed settings section: $section',
        );
    }

    return <String, dynamic>{'section': section, 'values': values};
  }

  Future<Map<String, dynamic>> handleSettingsUpdateDetailedSection(
    Map<String, dynamic> args,
  ) async {
    final String section = (args['section']?.toString() ?? '').toLowerCase();
    final Map<String, dynamic> values = coerceBridgeMap(args['values']);
    final List<String> updatedKeys = <String>[];

    switch (section) {
      case 'style':
        if (values['lightThemeColor'] is num) {
          await styleSetting.saveLightThemeColor(
            Color((values['lightThemeColor'] as num).toInt()),
          );
          updatedKeys.add('lightThemeColor');
        }
        if (values['darkThemeColor'] is num) {
          await styleSetting.saveDarkThemeColor(
            Color((values['darkThemeColor'] as num).toInt()),
          );
          updatedKeys.add('darkThemeColor');
        }
        if (values['themeMode'] != null) {
          await styleSetting.saveThemeMode(
            parseBridgeThemeMode(values['themeMode']),
          );
          updatedKeys.add('themeMode');
        }
        if (values['appleVisualStyle'] is bool) {
          await styleSetting.saveAppleVisualStyle(
            values['appleVisualStyle'] as bool,
          );
          updatedKeys.add('appleVisualStyle');
        }
        if (values['preferNativeAppleUI'] is bool) {
          await styleSetting.savePreferNativeAppleUI(
            values['preferNativeAppleUI'] as bool,
          );
          updatedKeys.add('preferNativeAppleUI');
        }
        if (values['listMode'] != null) {
          final ListMode mode =
              values['listMode'] is int &&
                      (values['listMode'] as int) >= 0 &&
                      (values['listMode'] as int) < ListMode.values.length
                  ? ListMode.values[values['listMode'] as int]
                  : _parseEnumByName(
                    ListMode.values,
                    values['listMode'].toString(),
                    styleSetting.listMode.value,
                  );
          await styleSetting.saveListMode(mode);
          updatedKeys.add('listMode');
        }
        if (values['pageListMode'] is Map) {
          final Map<String, dynamic> rawModes = coerceBridgeMap(
            values['pageListMode'],
          );
          for (final MapEntry<String, dynamic> entry in rawModes.entries) {
            // Native JSON transport strips nulls; 'global' explicitly clears
            // an override while retaining compatibility with null callers.
            if (entry.value == null || entry.value == 'global') {
              await styleSetting.saveNativePageListMode(entry.key, null);
            } else {
              final ListMode mode = _parseEnumByName(
                ListMode.values,
                entry.value.toString(),
                styleSetting.listMode.value,
              );
              await styleSetting.saveNativePageListMode(entry.key, mode);
            }
          }
          updatedKeys.add('pageListMode');
        }
        break;

      case 'read':
        if (values['readDirection'] is String) {
          final ReadDirection dir = _parseEnumByName(
            ReadDirection.values,
            values['readDirection'] as String,
            readSetting.readDirection.value,
          );
          await readSetting.saveReadDirection(dir);
          updatedKeys.add('readDirection');
        }
        if (values['preloadPageCount'] is num) {
          await readSetting.savePreloadPageCount(
            (values['preloadPageCount'] as num).toInt(),
          );
          updatedKeys.add('preloadPageCount');
        }
        if (values['displayFirstPageAlone'] is bool) {
          await readSetting.saveDisplayFirstPageAlone(
            values['displayFirstPageAlone'] as bool,
          );
          updatedKeys.add('displayFirstPageAlone');
        }
        if (values['enablePageTurnByVolumeKeys'] is bool) {
          await readSetting.saveEnablePageTurnByVolumeKeys(
            values['enablePageTurnByVolumeKeys'] as bool,
          );
          updatedKeys.add('enablePageTurnByVolumeKeys');
        }
        final reloadBinding = values['reloadImageBinding'];
        if (reloadBinding is String || (reloadBinding == null && values.containsKey('reloadImageBinding'))) {
          final name = reloadBinding as String?;
          final binding = switch (name) {
            'r' => ReadActionBinding.keyboard(LogicalKeyboardKey.keyR.keyId),
            'f5' => ReadActionBinding.keyboard(LogicalKeyboardKey.f5.keyId),
            'mouseButton4' => const ReadActionBinding.mouseButton4(),
            'mouseButton5' => const ReadActionBinding.mouseButton5(),
            _ => null,
          };
          if (binding != null &&
              keyboardShortcutSetting.bindings.entries.any(
                (entry) =>
                    entry.key != ReadAction.reloadCurrentImage &&
                    entry.value.contains(binding),
              )) {
            throw PlatformException(
              code: 'KEY_BINDING_CONFLICT',
              message: 'keyConflict'.tr,
            );
          }
          if (name == null || name.isEmpty || name == 'none') {
            await keyboardShortcutSetting.clearBindings(ReadAction.reloadCurrentImage);
            updatedKeys.add('reloadImageBinding');
          } else if (binding != null) {
            await keyboardShortcutSetting.bind(
              ReadAction.reloadCurrentImage,
              0,
              binding,
            );
            updatedKeys.add('reloadImageBinding');
          }
        }
        if (values['readerBackground'] is String) {
          final background =
              ReaderBackground.values
                  .where((item) => item.name == values['readerBackground'])
                  .firstOrNull;
          if (background != null) {
            await readSetting.saveReaderBackground(background);
            updatedKeys.add('readerBackground');
          }
        }
        if (values['doubleTapZoomScale'] is num) {
          await readSetting.saveDoubleTapZoomScale(
            (values['doubleTapZoomScale'] as num).toDouble(),
          );
          updatedKeys.add('doubleTapZoomScale');
        }
        if (values['enablePageTurnAnime'] is bool) {
          await readSetting.saveEnablePageTurnAnime(
            values['enablePageTurnAnime'] as bool,
          );
          updatedKeys.add('enablePageTurnAnime');
        }
        if (values['enableSwipePageTurnAnimation'] is bool) {
          await readSetting.saveSwipePageTurnAnimation(
            values['enableSwipePageTurnAnimation'] as bool,
          );
          updatedKeys.add('enableSwipePageTurnAnimation');
        }
        if (values['enableDoubleTapToScaleUp'] is bool) {
          await readSetting.saveEnableDoubleTapToScaleUp(
            values['enableDoubleTapToScaleUp'] as bool,
          );
          updatedKeys.add('enableDoubleTapToScaleUp');
        }
        if (values['showThumbnails'] is bool) {
          await readSetting.saveShowThumbnails(
            values['showThumbnails'] as bool,
          );
          updatedKeys.add('showThumbnails');
        }
        if (values['showStatusInfo'] is bool) {
          await readSetting.saveShowStatusInfo(
            values['showStatusInfo'] as bool,
          );
          updatedKeys.add('showStatusInfo');
        }
        if (values['wheelScrollSpeed'] is num) {
          await mouseSetting.saveWheelScrollSpeed(
            (values['wheelScrollSpeed'] as num).toDouble(),
          );
          updatedKeys.add('wheelScrollSpeed');
        }
        if (values['enableImmersiveMode'] is bool) {
          await readSetting.saveEnableImmersiveMode(
            values['enableImmersiveMode'] as bool,
          );
          updatedKeys.add('enableImmersiveMode');
        }
        if (values['keepScreenAwakeWhenReading'] is bool) {
          await readSetting.saveKeepScreenAwakeWhenReading(
            values['keepScreenAwakeWhenReading'] as bool,
          );
          updatedKeys.add('keepScreenAwakeWhenReading');
        }
        if (values['tapZoneConfigJson'] is String) {
          final TapZoneConfig parsed = TapZoneConfig.fromJsonString(
            values['tapZoneConfigJson'] as String,
          );
          await readSetting.saveTapZoneConfig(parsed);
          updatedKeys.add('tapZoneConfigJson');
        }
        if (values['autoModeInterval'] is num) {
          await readSetting.saveAutoModeInterval(
            (values['autoModeInterval'] as num).toDouble(),
          );
          updatedKeys.add('autoModeInterval');
        }
        {
          await _ensureReadPrefsLoaded();
          bool readPrefsChanged = false;
          if (values['enableTappingToTurnPage'] is bool) {
            _enableTappingToTurnPage =
                values['enableTappingToTurnPage'] as bool;
            readPrefsChanged = true;
            updatedKeys.add('enableTappingToTurnPage');
          }
          if (values['reverseTurnPageDirection'] is bool) {
            _reverseTurnPageDirection =
                values['reverseTurnPageDirection'] as bool;
            readPrefsChanged = true;
            updatedKeys.add('reverseTurnPageDirection');
          }
          if (values['enableKeyboardNavigation'] is bool) {
            _enableKeyboardNavigation =
                values['enableKeyboardNavigation'] as bool;
            readPrefsChanged = true;
            updatedKeys.add('enableKeyboardNavigation');
          }
          if (readPrefsChanged) {
            await _persistReadPrefs();
          }
        }
        break;

      case 'eh':
        if (values['site'] is String) {
          final String site = (values['site'] as String).toUpperCase();
          if (site == 'EH' || site == 'EX') {
            await ehSetting.saveSite(site);
            updatedKeys.add('site');
          }
        }
        if (values['redirect2Eh'] is bool) {
          await ehSetting.saveRedirect2Eh(values['redirect2Eh'] as bool);
          updatedKeys.add('redirect2Eh');
        }
        if (values['enableTagTranslation'] is bool) {
          final bool enableTags = values['enableTagTranslation'] as bool;
          await preferenceSetting.saveEnableTagZHTranslation(enableTags);
          if (enableTags &&
              !tagTranslationService.isReady &&
              tagTranslationService.loadingState.value != LoadingState.loading) {
            unawaited(tagTranslationService.fetchDataFromGithub());
          }
          updatedKeys.add('enableTagTranslation');
        }
        break;

      case 'download':
        if (Platform.isMacOS &&
            values['pickSingleImageSavePath'] == true &&
            await downloadSetting.pickMacSingleImageSavePath()) {
          updatedKeys.add('singleImageSavePath');
        }
        if (values['downloadOriginalImageByDefault'] is bool) {
          await downloadSetting.saveDownloadOriginalImageByDefault(
            values['downloadOriginalImageByDefault'] as bool,
          );
          updatedKeys.add('downloadOriginalImageByDefault');
        }
        if (values['downloadTaskConcurrency'] is num) {
          await downloadSetting.saveDownloadTaskConcurrency(
            (values['downloadTaskConcurrency'] as num).toInt().clamp(1, 20),
          );
          updatedKeys.add('downloadTaskConcurrency');
        }
        if (values['maximum'] is num) {
          await downloadSetting.saveMaximum(
            (values['maximum'] as num).toInt().clamp(1, 20),
          );
          updatedKeys.add('maximum');
        }
        if (values['periodMs'] is num) {
          await downloadSetting.savePeriod(
            Duration(
              milliseconds: (values['periodMs'] as num).toInt().clamp(
                100,
                60000,
              ),
            ),
          );
          updatedKeys.add('periodMs');
        }
        if (values['downloadAllGalleriesOfSamePriority'] is bool) {
          await downloadSetting.saveDownloadAllGalleriesOfSamePriority(
            values['downloadAllGalleriesOfSamePriority'] as bool,
          );
          updatedKeys.add('downloadAllGalleriesOfSamePriority');
        }
        if (values['restoreTasksAutomatically'] is bool) {
          await downloadSetting.saveRestoreTasksAutomatically(
            values['restoreTasksAutomatically'] as bool,
          );
          updatedKeys.add('restoreTasksAutomatically');
        }
        if (values['deleteArchiveFileAfterDownload'] is bool) {
          await downloadSetting.saveDeleteArchiveFileAfterDownload(
            values['deleteArchiveFileAfterDownload'] as bool,
          );
          updatedKeys.add('deleteArchiveFileAfterDownload');
        }
        if (values['archiveDownloadIsolateCount'] is num) {
          await downloadSetting.saveArchiveDownloadIsolateCount(
            (values['archiveDownloadIsolateCount'] as num).toInt().clamp(1, 10),
          );
          updatedKeys.add('archiveDownloadIsolateCount');
        }
        break;

      case 'preference':
        if (values['locale'] is String) {
          await preferenceSetting.saveLanguage(
            localeCode2Locale(values['locale'] as String),
          );
          updatedKeys.add('locale');
        }
        if (values['enableTagZHTranslation'] is bool) {
          await preferenceSetting.saveEnableTagZHTranslation(
            values['enableTagZHTranslation'] as bool,
          );
          updatedKeys.add('enableTagZHTranslation');
        }
        if (values['enableTagZHSearchOrderOptimization'] is bool) {
          final bool enable =
              values['enableTagZHSearchOrderOptimization'] as bool;
          await preferenceSetting.saveEnableTagZHSearchOrderOptimization(enable);
          if (enable &&
              tagSearchOrderOptimizationService.loadingState.value !=
                  LoadingState.success &&
              tagSearchOrderOptimizationService.loadingState.value !=
                  LoadingState.loading) {
            unawaited(tagSearchOrderOptimizationService.fetchDataFromGithub());
          }
          updatedKeys.add('enableTagZHSearchOrderOptimization');
        }
        if (values['refreshTagZHSearchOrderOptimization'] == true) {
          if (tagSearchOrderOptimizationService.loadingState.value !=
              LoadingState.loading) {
            unawaited(tagSearchOrderOptimizationService.fetchDataFromGithub());
          }
          updatedKeys.add('tagOrderOptimizationState');
        }
        if (values['showAllGalleryTitles'] is bool) {
          await preferenceSetting.saveShowAllGalleryTitles(
            values['showAllGalleryTitles'] as bool,
          );
          updatedKeys.add('showAllGalleryTitles');
        }
        if (values['showComments'] is bool) {
          await preferenceSetting.saveShowComments(
            values['showComments'] as bool,
          );
          updatedKeys.add('showComments');
        }
        if (values['showDawnInfo'] is bool) {
          await preferenceSetting.saveShowDawnInfo(
            values['showDawnInfo'] as bool,
          );
          if (values['showDawnInfo'] == true) {
            await scheduleService.checkEHEvent();
          }
          updatedKeys.add('showDawnInfo');
        }
        break;

      case 'performance':
        if (values['maxGalleryNum4Animation'] is num) {
          await performanceSetting.setMaxGalleryNum4Animation(
            (values['maxGalleryNum4Animation'] as num).toInt(),
          );
          updatedKeys.add('maxGalleryNum4Animation');
        }
        if (values['enableCoverDecodeOptimization'] is bool) {
          await performanceSetting.setEnableCoverDecodeOptimization(
            values['enableCoverDecodeOptimization'] as bool,
          );
          updatedKeys.add('enableCoverDecodeOptimization');
        }
        if (values['enableReaderEngine2'] is bool) {
          await performanceSetting.setEnableReaderEngine2(
            values['enableReaderEngine2'] as bool,
          );
          updatedKeys.add('enableReaderEngine2');
        }
        if (values['enablePerformanceGovernor'] is bool) {
          await performanceSetting.setEnablePerformanceGovernor(
            values['enablePerformanceGovernor'] as bool,
          );
          updatedKeys.add('enablePerformanceGovernor');
        }
        if (values['enableProgressiveImagePipeline'] is bool) {
          await performanceSetting.setEnableProgressiveImagePipeline(
            values['enableProgressiveImagePipeline'] as bool,
          );
          updatedKeys.add('enableProgressiveImagePipeline');
        }
        break;

      case 'security':
        if (values['password'] is String &&
            (values['password'] as String).isNotEmpty &&
            (values['password'] as String).length != 4) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'App PIN must be 4 characters',
          );
        }
        if (values['enablePasswordAuth'] == true &&
            (securitySetting.encryptedPassword.value?.isEmpty ?? true) &&
            !(values['password'] is String &&
                (values['password'] as String).length == 4)) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'Cannot enable password auth without setting a password',
          );
        }
        if (values['enableBlur'] is bool) {
          await securitySetting.saveEnableBlur(values['enableBlur'] as bool);
          updatedKeys.add('enableBlur');
        }
        if (values['enableBiometricAuth'] is bool) {
          await securitySetting.saveEnableBiometricAuth(
            values['enableBiometricAuth'] as bool,
          );
          updatedKeys.add('enableBiometricAuth');
        }
        if (values['enablePasswordAuth'] is bool) {
          await securitySetting.saveEnablePasswordAuth(
            values['enablePasswordAuth'] as bool,
          );
          updatedKeys.add('enablePasswordAuth');
        }
        if (values['enableAuthOnResume'] is bool) {
          await securitySetting.saveEnableAuthOnResume(
            values['enableAuthOnResume'] as bool,
          );
          updatedKeys.add('enableAuthOnResume');
        }
        if (values['password'] is String &&
            (values['password'] as String).length == 4) {
          await securitySetting.savePassword(values['password'] as String);
          updatedKeys.add('password');
        }
        break;

      case 'network':
        await handleNetworkSaveProxyConfig(values);
        updatedKeys.addAll(values.keys);
        break;

      case 'advanced':
        if (values['enableLogging'] is bool) {
          await advancedSetting.saveEnableLogging(
            values['enableLogging'] as bool,
          );
          updatedKeys.add('enableLogging');
        }
        if (values['enableVerboseLogging'] is bool) {
          await advancedSetting.saveEnableVerboseLogging(
            values['enableVerboseLogging'] as bool,
          );
          updatedKeys.add('enableVerboseLogging');
        }
        if (values['enableCheckUpdate'] is bool) {
          await advancedSetting.saveEnableCheckUpdate(
            values['enableCheckUpdate'] as bool,
          );
          updatedKeys.add('enableCheckUpdate');
        }
        if (values['enableCheckClipboard'] is bool) {
          await advancedSetting.saveEnableCheckClipboard(
            values['enableCheckClipboard'] as bool,
          );
          updatedKeys.add('enableCheckClipboard');
        }
        if (values['inNoImageMode'] is bool) {
          await advancedSetting.saveInNoImageMode(
            values['inNoImageMode'] as bool,
          );
          updatedKeys.add('inNoImageMode');
        }
        break;

      default:
        throw PlatformException(
          code: 'INVALID_SECTION',
          message: 'Unsupported detailed settings section: $section',
        );
    }

    return <String, dynamic>{
      'ok': true,
      'section': section,
      'updatedKeys': updatedKeys,
    };
  }

  // ---------------------------------------------------------------------------
  // Gallery Image Page Deep Link Resolution
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> handleGalleryResolveImagePageUrl(
    Map<String, dynamic> args,
  ) async {
    final String url = args['url']?.toString().trim() ?? '';
    if (url.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'gallery.resolveImagePageUrl requires non-empty url',
      );
    }

    // Direct gallery URL: https://e-hentai.org/g/<gid>/<token>/
    final GalleryUrl? direct = GalleryUrl.tryParse(url);
    if (direct != null) {
      return <String, dynamic>{
        'gid': direct.gid,
        'token': direct.token,
        'galleryUrl': direct.url,
        'pageIndex': null,
      };
    }

    // Image page URL: https://e-hentai.org/s/<hash>/<gid>-<pageNo>
    final RegExpMatch? pageMatch = RegExp(
      r'https://e[-x]hentai\.org/s/[a-z0-9]+/(\d+)-(\d+)',
    ).firstMatch(url);
    final int? pageIndex =
        pageMatch != null ? (int.tryParse(pageMatch.group(2)!) ?? 1) - 1 : null;

    final GalleryUrl resolved = await ehRequest.requestImagePage<GalleryUrl>(
      url,
      parser: EHSpiderParser.imagePage2GalleryUrl,
    );

    return <String, dynamic>{
      'gid': resolved.gid,
      'token': resolved.token,
      'galleryUrl': resolved.url,
      'pageIndex': pageIndex != null && pageIndex >= 0 ? pageIndex : null,
    };
  }

  // ---------------------------------------------------------------------------
  // Helpers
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

  T _parseBlockRuleEnum<T extends Enum>(
    List<T> values,
    Object? raw,
    T fallback,
    String field,
  ) {
    if (raw == null) {
      return fallback;
    }
    final String text = raw.toString();
    if (text.isEmpty) {
      return fallback;
    }
    final String lower = text.toLowerCase();
    for (final T value in values) {
      if (value.name.toLowerCase() == lower) {
        return value;
      }
    }
    throw PlatformException(
      code: 'INVALID_ARGS',
      message: 'Unknown blocking rule $field "$text"',
    );
  }

  T _parseEnumByName<T extends Enum>(List<T> values, String? raw, T fallback) {
    if (raw == null || raw.isEmpty) {
      return fallback;
    }
    final String lower = raw.toLowerCase();
    for (final T v in values) {
      if (v.name.toLowerCase() == lower) {
        return v;
      }
    }
    return fallback;
  }
}

/// A true [clearKey] writes an empty credential. A present empty string also
/// clears. A missing value key with no clear marker leaves [current] unchanged.
String? resolveBridgeCredential({
  required Map<String, dynamic> args,
  required String valueKey,
  required String clearKey,
  required String? current,
}) {
  if (args[clearKey] == true) {
    return '';
  }
  if (!args.containsKey(valueKey)) {
    return current;
  }
  final Object? raw = args[valueKey];
  if (raw == null) {
    return '';
  }
  return raw.toString();
}

({int weight, bool watched, bool hidden, String? tagColor}) resolveWatchedTagUpdate(
  Map<String, dynamic> args,
  WatchedTag? existing,
) {
  final bool hasColor =
      args.containsKey('tagColor') || args.containsKey('color');
  return (
    weight: args.containsKey('weight')
        ? (args['weight'] as num?)?.toInt() ?? existing?.weight ?? 10
        : existing?.weight ?? 10,
    watched: args.containsKey('watched')
        ? args['watched'] == true
        : existing?.watched ?? false,
    hidden: args.containsKey('hidden')
        ? args['hidden'] == true
        : existing?.hidden ?? false,
    tagColor: hasColor
        ? (args['tagColor'] ?? args['color'])?.toString()
        : color2aRGBString(existing?.backgroundColor),
  );
}

({bool enable, String? color}) resolveTagSetUpdate({
  required Map<String, dynamic> args,
  required bool existingEnable,
  required Color? existingColor,
}) {
  return (
    enable: args.containsKey('enable') ? args['enable'] != false : existingEnable,
    color: args.containsKey('color')
        ? args['color']?.toString()
        : color2aRGBString(existingColor),
  );
}

int _computeDirectorySizeBytes(String dirPath) {
  final Directory dir = Directory(dirPath);
  if (!dir.existsSync()) {
    return 0;
  }
  int total = 0;
  try {
    for (final FileSystemEntity entity in dir.listSync(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is File) {
        try {
          total += entity.lengthSync();
        } catch (_) {
          // Ignore transient/unreadable files.
        }
      }
    }
  } catch (_) {
    // Ignore unreadable directories.
  }
  return total;
}

int _srTempSeq = 0;

Future<void> _pruneSrCacheDir(
  Directory dir, {
  int maxBytes = 256 * 1024 * 1024,
}) async {
  try {
    if (!await dir.exists()) {
      return;
    }
    final List<({File file, DateTime modified, int size})> entries =
        <({File file, DateTime modified, int size})>[];
    int total = 0;
    await for (final FileSystemEntity entity in dir.list()) {
      if (entity is File && !entity.path.contains('.tmp-')) {
        try {
          final FileStat st = await entity.stat();
          entries.add((file: entity, modified: st.modified, size: st.size));
          total += st.size;
        } on Object {
          // Skip transient files.
        }
      }
    }
    if (total <= maxBytes) {
      return;
    }
    entries.sort((a, b) => a.modified.compareTo(b.modified));
    for (final entry in entries) {
      if (total <= maxBytes) {
        break;
      }
      try {
        await entry.file.delete();
        total -= entry.size;
      } on Object {
        // Ignore deletion errors.
      }
    }
  } on Object {
    // Best-effort cache pruning.
  }
}
