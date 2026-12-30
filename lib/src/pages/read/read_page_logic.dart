import 'dart:async';
import 'dart:io' as io;
import 'dart:math';


import 'package:collection/collection.dart';
import 'package:dio/dio.dart';
import 'package:executor/executor.dart';
import 'package:extended_image/extended_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/exception/eh_site_exception.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/pages/read/layout/base/base_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_double_column/horizontal_double_column_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_list/horizontal_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/horizontal_page/horizontal_page_layout_logic.dart';
import 'package:jhentai/src/pages/read/layout/vertical_list/vertical_list_layout_logic.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/context_translation_service.dart';
import 'package:jhentai/src/service/engine/context_translation_contract.dart';
import 'package:jhentai/src/service/reader_image_prefetch_queue.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/reader_continuous_translation.dart';
import 'package:jhentai/src/service/reader_pipeline_scheduler.dart';
import 'package:jhentai/src/service/reader_translation_setup_service.dart';
import 'package:jhentai/src/service/reader_image_retry_controller.dart';
import 'package:jhentai/src/service/reader_performance_governor.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/service/reader_action_persistence.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/reader_page_super_resolution_service.dart';
import 'package:jhentai/src/service/volume_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/eh_executor.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:retry/retry.dart';
import 'package:screen_brightness/screen_brightness.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';
import 'package:throttling/throttling.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../model/detail_page_info.dart';
import '../../model/gallery_image.dart';
import '../../model/gallery_thumbnail.dart';
import '../../model/lan_device_trust.dart';
import '../../model/read_page_info.dart';
import '../../network/eh_request.dart';
import '../../routes/routes.dart';
import '../../service/local_config_service.dart';
import '../../service/log.dart';
import '../../service/lan_page_thumbnail.dart';
import '../../service/lan_sharing_runtime.dart';
import '../../service/lan_device_trust_service.dart';
import '../../service/fish_audio_page_turn.dart';
import '../../service/fish_audio_speech_service.dart';
import '../../service/gallery_download/gallery_download_service.dart'
    show DownloadStatus;
import '../../service/gallery_download/gallery_images_retainer.dart';
import '../../service/read_progress_service.dart';
import '../../setting/fish_audio_setting.dart';
import '../../setting/image_translation_setting.dart';
import '../../setting/preference_setting.dart';
import '../../setting/performance_setting.dart';
import '../../setting/read_setting.dart';
import '../../utils/eh_spider_parser.dart';
import '../../utils/route_util.dart';
import '../../utils/toast_util.dart';
import '../../widget/auto_mode_interval_dialog.dart';
import '../../widget/eh_alert_dialog.dart';
import '../../widget/eh_image.dart';
import '../../widget/gguf_model_manager.dart';
import '../../widget/image_translation_config_sheet.dart';
import '../../widget/reader_quick_settings_sheet.dart';
import '../../widget/reader_voice_config_sheet.dart';
import '../../widget/loading_state_indicator.dart';
import '../home_page.dart';
import '../setting/advanced/fish_audio/setting_fish_audio_page.dart';
import '../setting/advanced/image_translation/setting_image_translation_page.dart';
import '../setting/read/setting_read_page.dart';
import '../setting/read/tap_zone/setting_tap_zone_page.dart';
import '../setting/keyboard_shortcuts/setting_keyboard_shortcuts_page.dart';

class ReadPageLogic extends GetxController
    with WidgetsBindingObserver, GalleryImagesRetainer {
  final String pageId = 'pageId';
  final String layoutId = 'layoutId';
  final String onlineImageId = 'onlineImageId';
  final String parseImageHrefsStateId = 'parseImageHrefsStateId';
  final String parseImageUrlStateId = 'parseImageUrlStateId';
  final String autoModeId = 'autoModeId';
  final String translationMenuId = 'translationMenuId';
  final String batteryId = 'batteryId';
  final String currentTimeId = 'currentTimeId';
  final String topMenuId = 'topMenuId';
  final String bottomMenuId = 'bottomMenuId';
  late final ContextTranslationService _contextTranslationService =
      ContextTranslationService(
    imageTranslationService: imageTranslationService,
  );
  final String rightBottomInfoId = 'rightBottomInfoId';
  final String pageNoId = 'pageNoId';
  final String thumbnailNoId = 'thumbnailsId';
  final String sliderId = 'sliderId';
  final String readerFloatingBallId = 'readerFloatingBallId';
  final String readerBookmarkFloatingBallId = 'readerBookmarkFloatingBallId';
  final String superResFloatingBallId = 'superResFloatingBallId';
  final String relatedSidebarId = 'relatedSidebarId';
  final String readerBookmarkId = 'readerBookmarkId';
  final String tapZoneId = 'tapZoneId';
  final String guideOverlayId = 'guideOverlayId';
  final String switchGalleryHintId = 'switchGalleryHintId';

  ReadPageState state;

  /// [readPageInfo] is null if read page is opened by route, see [ReadPage]
  ReadPageLogic({ReadPageInfo? readPageInfo})
      : state = ReadPageState(readPageInfo ?? Get.arguments);

  /// Replace the gallery in read page, set by [ReadPage]
  void Function(ReadPageInfo readPageInfo)? switchGalleryHandler;

  /// This read page is being replaced by the one of another gallery, see [switchGalleryHandler]
  bool isSwitchingGallery = false;

  bool _isLoadingAdjacentGallery = false;

  Timer? _switchGalleryHintTimer;
  DateTime? _lastTurnPageBeyondBoundaryTime;

  /// Drag distance beyond the first or last page in the gesture going on
  double _dragOverscroll = 0;

  String thumbnailItemId(int index) => '$thumbnailNoId::$index';

  BaseLayoutLogic get layoutLogic =>
      effectiveReadDirection == ReadDirection.top2bottomList
          ? Get.find<VerticalListLayoutLogic>()
          : isInListReadDirection
              ? Get.find<HorizontalListLayoutLogic>()
              : isInDoubleColumnReadDirection
                  ? Get.find<HorizontalDoubleColumnLayoutLogic>()
                  : Get.find<HorizontalPageLayoutLogic>();

  late Timer refreshCurrentTimeAndBatteryLevelTimer;
  late Timer flushReadProgressTimer;

  late Worker toggleTurnPageByVolumeKeyLister;
  late Worker toggleCurrentImmersiveModeLister;
  late Worker showStatusInfoLister;
  late Worker toggleDeviceOrientationLister;
  late Worker readDirectionLister;
  late Worker imageSpaceLister;
  late Worker displayFirstPageAloneListener;
  late Worker smartAutoSpreadListener;
  late Worker enableCustomBrightnessListener;
  late Worker customBrightnessListener;
  late Worker preloadListener;
  late Worker readerEngine2Listener;
  late Worker performanceGovernorListener;
  late Worker progressiveImagePipelineListener;
  late Worker enableBottomMenuListener;
  late Worker orientationSpecificReadDirectionLister;
  late Worker portraitReadDirectionLister;
  late Worker landscapeReadDirectionLister;
  late Worker portraitImageRegionWidthRatioLister;
  late Worker landscapeImageRegionWidthRatioLister;
  late Worker portraitDisplayFirstPageAloneListener;
  late Worker landscapeDisplayFirstPageAloneListener;
  late Worker autoDetectWebtoonListener;
  late Worker tapZoneConfigListener;

  /// Tracks the last known portrait state for orientation-specific read direction
  bool? _lastIsPortrait;

  /// limit the rate of parsing to decrease the lagging of build
  final EHExecutor executor = EHExecutor(
    concurrency: 100,
    rate: const Rate(10, Duration(milliseconds: 1000)),
  );

  /// Parses requests that are already cached without the network rate limit.
  final EHExecutor cacheExecutor = EHExecutor(concurrency: 20);

  /// Thumbnail pages that already have a parse task scheduled/running.
  final Set<int> _parsingHrefPages = <int>{};
  Future<void>? _lanManifestHydrationFuture;
  bool _lanManifestAttempted = false;

  /// Detail pages with an in-flight prefetch triggered by an explicit jump.
  final Set<int> _prefetchingPages = <int>{};

  /// Number of automatic retries performed for each online image load.
  final ReaderImageRetryController _imageRetries = ReaderImageRetryController();
  final Set<int> _automaticallyRefreshedImagePages = <int>{};

  /// Translation overlays are hydrated only for pages in this set. Leaving a
  /// viewport releases terminal in-memory results while the persistent cache
  /// remains available for a later visit or app restart.
  final ReaderViewportTracker _translationViewport = ReaderViewportTracker();
  final ReaderPageHydrationScheduler _translationHydrationScheduler =
      ReaderPageHydrationScheduler();

  /// Session-level parsed results for online galleries, so re-entering the
  /// same gallery reuses already parsed links instead of re-parsing from DB.
  static const int maxSessionCachedGalleries = 20;
  static final Map<String, _SessionParseCache> _sessionParseCache = {};

  final Throttling _thr = Throttling(
    duration: const Duration(milliseconds: 200),
  );

  final int normalPriority = 10000;

  late final ReaderPipelineScheduler readerPipelineScheduler;
  late final ReaderPerformanceGovernor readerPerformanceGovernor;
  late final ReaderImagePrefetchQueue readerImagePrefetchQueue;
  late final ReaderFloatingBallPositionStore readerFloatingBallPositionStore;
  late final ReaderFloatingBallPositionStore
      readerBookmarkFloatingBallPositionStore;
  late final ReaderFloatingBallPositionStore
      readerSuperResFloatingBallPositionStore;
  late final ReaderFloatingBallPositionStore
      readerVoiceFloatingBallPositionStore;

  /// Pages kept translated from the reading position on, unless the user
  /// chose to translate the whole rest of the gallery.
  static const int _translationWindowSize = 3;

  late final ReaderContinuousTranslation continuousTranslation =
      ReaderContinuousTranslation(
    window: () => continuousTranslationWindow(
      current: state.readPageInfo.currentImageIndex,
      visible: _translationViewport.visible,
      pageCount: state.readPageInfo.pageCount,
      count: imageTranslationSetting.translateSubsequentPages.value
          ? null
          : _translationWindowSize,
    ),
    visiblePages: () => <int>{
      state.readPageInfo.currentImageIndex,
      if (_translationViewport.visible
          .contains(state.readPageInfo.currentImageIndex))
        ..._translationViewport.visible,
    },
    stateOf: _continuousPageState,
    translate: _translateContinuousPages,
    cancelActive: () {
      imageTranslationService.cancelBatch();
      _cancelInpaintingTasks();
    },
    onSetupRequired: () => unawaited(_recoverTranslationSetup()),
    onRepeatedFailure: () {
      _translationOn = false;
      toast('readerTranslationPaused'.tr);
      _updateTranslationControls();
    },
    batchSize: () => _useContextTranslation
        ? imageTranslationSetting.contextBatchSize.value.pageCount
        : 1,
  );

  /// The switch as shown to the user; already on while models download.
  bool _translationOn = false;
  bool _translationSetupRecovered = false;

  bool get isTranslationOn => _translationOn;

  late final FishAudioPageTurnController _voicePageTurn =
      FishAudioPageTurnController(
    currentPage: () => state.readPageInfo.currentImageIndex,
    speak: (int pageIndex) {
      final BuildContext? context = Get.context;
      if (context != null && !isClosed) {
        unawaited(_speakPage(pageIndex, context));
      }
    },
    interrupt: () => unawaited(
      fishAudioSpeechService.stop(keepPrefetch: true),
    ),
  );

  /// Loads page previews from the LAN device, outward from the current page.
  LanThumbnailFiller? _lanThumbnailFiller;

  /// Cancelled when the reader closes, so the LAN host stops serving it.
  final LanRequestCancellation _lanCancellation = LanRequestCancellation();

  /// The page host may take this long before the page is loaded directly; it
  /// is then skipped for [_lanSlowBackoff].
  static const Duration _lanImageTimeout = Duration(seconds: 5);
  static const Duration _lanSlowBackoff = Duration(seconds: 30);
  static DateTime? _lanSlowUntil;

  bool inited = false;
  Completer<void> delayInitCompleter = Completer<void>();

  @override
  void onInit() {
    super.onInit();
    readerPipelineScheduler = ReaderPipelineScheduler(
      pageCount: state.readPageInfo.pageCount,
      onPageRequested: _advanceReaderPipeline,
    );
    readerImagePrefetchQueue = ReaderImagePrefetchQueue();
    readerFloatingBallPositionStore = ReaderFloatingBallPositionStore();
    readerBookmarkFloatingBallPositionStore = ReaderFloatingBallPositionStore(
      storagePrefix: 'bookmark',
    );
    readerSuperResFloatingBallPositionStore = ReaderFloatingBallPositionStore(
      storagePrefix: 'superRes',
    );
    readerVoiceFloatingBallPositionStore = ReaderFloatingBallPositionStore(
      storagePrefix: 'voice',
    );
    readerPerformanceGovernor = ReaderPerformanceGovernor(
      onPolicyChanged: _applyReaderPerformancePolicy,
    );
    _restoreSessionCache();
    unawaited(_loadReaderBookmarks());
  }

  void _advanceReaderPipeline(int index, ReaderPagePriority priority) {
    if (state.readPageInfo.mode != ReadMode.online) {
      return;
    }
    if (state.thumbnails[index] == null) {
      if (state.parseImageHrefsStates[index] == LoadingState.idle) {
        beginToParseImageHref(index, priority: priority.executorPriority);
      }
      return;
    }
    if (state.images[index] == null &&
        state.parseImageUrlStates[index] == LoadingState.idle) {
      beginToParseImageUrl(index, false, priority: priority.executorPriority);
    }
  }

  void updateReaderViewport(
    Iterable<int> visibleIndices, {
    required ReaderPageHydrator hydrateTranslation,
  }) {
    final Set<int> nextVisible = visibleIndices
        .where(
          (index) => index >= 0 && index < state.readPageInfo.pageCount,
        )
        .toSet();
    final ReaderViewportDelta viewportDelta = _translationViewport.update(
      nextVisible,
    );
    final Set<int> leaving = viewportDelta.leaving;
    for (final int index in leaving) {
      final ImageTranslationRequest? request =
          state.imageTranslationRequests[index];
      if (request != null) {
        imageTranslationService.releaseInMemoryResult(request.cacheKey);
      }
    }
    // PageController and scroll-position listeners fire on every animation
    // frame. Hydrating every still-visible page here repeatedly hits disk and
    // rebuilds the image layer, which is especially costly on iPhone. Only a
    // page that actually entered the viewport needs hydration.
    for (final int index in viewportDelta.entering) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!isClosed && _translationViewport.visible.contains(index)) {
          _scheduleTranslationHydration(index, hydrateTranslation);
        }
      });
    }

    if (performanceSetting.enableReaderEngine2.isFalse) {
      return;
    }
    readerPipelineScheduler.updateViewport(nextVisible);
    _syncImagePrefetchPlan();
  }

  void _scheduleTranslationHydration(
    int index,
    ReaderPageHydrator hydrateTranslation, {
    bool retryIfActive = false,
  }) {
    if (!_translationViewport.visible.contains(index)) {
      return;
    }
    _translationHydrationScheduler.schedule(
      index: index,
      hydrate: hydrateTranslation,
      retryIfActive: retryIfActive,
      onError: (int page, Object error, StackTrace stackTrace) {
        // Hydration is opportunistic. A missing image file must not interrupt
        // the reader or make an OCR/translation task appear completed.
        log.warning('Failed to hydrate translation for page $page: $error');
        log.trace(stackTrace);
      },
    );
  }

  void _applyReaderPerformancePolicy(ReaderPerformancePolicy policy) {
    executor.concurrency = policy.parseConcurrency;
    cacheExecutor.concurrency = policy.cacheConcurrency;
    readerImagePrefetchQueue.configure(
      concurrency: policy.imagePrefetchConcurrency,
    );
    readerPipelineScheduler.configure(
      lookAhead: policy.lookAhead,
      lookBehind: policy.lookBehind,
    );
    _syncImagePrefetchPlan();
  }

  void _syncImagePrefetchPlan() {
    if (performanceSetting.enableReaderEngine2.isFalse ||
        state.readPageInfo.mode != ReadMode.online) {
      readerImagePrefetchQueue.clear();
      return;
    }
    readerImagePrefetchQueue.updatePlan(
      readerPipelineScheduler.plan,
      (int index) => state.images[index]?.url,
    );
  }

  void _syncPerformanceGovernor() {
    if (performanceSetting.enablePerformanceGovernor.isTrue) {
      readerPerformanceGovernor.start();
    } else {
      readerPerformanceGovernor.stop();
    }
  }

  void _restoreSessionCache() {
    final String? galleryUrl = state.readPageInfo.galleryUrl;
    if (state.readPageInfo.mode != ReadMode.online || galleryUrl == null) {
      return;
    }

    final _SessionParseCache? cached = _sessionParseCache[galleryUrl];
    if (cached == null ||
        cached.thumbnails.length != state.thumbnails.length ||
        cached.images.length != state.images.length) {
      return;
    }

    state.images = List.of(cached.images);
    for (var index = 0; index < state.thumbnails.length; index++) {
      final seed = state.thumbnails[index];
      final old = cached.thumbnails[index];
      state.thumbnails[index] = seed ?? old;
      if (seed != null && seed.href != old?.href) {
        state.images[index] = null;
      }
    }
    if ((state.readPageInfo.thumbnailsPerPage ?? 0) <= 0) {
      state.thumbnailsCountPerPage = cached.thumbnailsCountPerPage;
    }
    log.debug('Restore read page session cache for $galleryUrl');
  }

  void _saveSessionCache() {
    final String? galleryUrl = state.readPageInfo.galleryUrl;
    if (state.readPageInfo.mode != ReadMode.online || galleryUrl == null) {
      return;
    }

    _sessionParseCache[galleryUrl] = _SessionParseCache(
      thumbnails: List.of(state.thumbnails),
      images: List.of(state.images),
      thumbnailsCountPerPage: state.thumbnailsCountPerPage,
    );
    if (_sessionParseCache.length > maxSessionCachedGalleries) {
      _sessionParseCache.remove(_sessionParseCache.keys.first);
    }
  }

  @override
  void onReady() {
    super.onReady();

    /// Retain the gallery's image list for the lifetime of the read page.
    /// The caller (goToReadPage) already ensured [ensureImagesLoaded] so the
    /// list is resident when [ReadPageState] was constructed; this retain
    /// keeps it resident even if the download completes mid-read (eviction
    /// is deferred to our onClose). Online / archive / local modes have no
    /// service-side list to retain — skip.
    if (state.readPageInfo.mode == ReadMode.downloaded &&
        state.readPageInfo.gid != null) {
      retainGalleryImages(state.readPageInfo.gid!);
    }

    WidgetsBinding.instance.addObserver(this);

    Timer(const Duration(milliseconds: 120), () {
      if (inited && !delayInitCompleter.isCompleted) {
        delayInitCompleter.complete();
      }
    });

    /// Turn page by volume keys. The reason for not use [KeyboardListener]: https://github.com/flutter/flutter/issues/71144
    listen2VolumeKeys();

    applyCurrentImmersiveMode();

    updateDeviceOrientation();

    /// Listen to turn page by volume key change
    toggleTurnPageByVolumeKeyLister = ever(
      readSetting.enablePageTurnByVolumeKeys,
      (_) => listen2VolumeKeys(),
    );

    /// Listen to immersive mode change
    toggleCurrentImmersiveModeLister = ever(
      readSetting.enableImmersiveMode,
      (_) => applyCurrentImmersiveMode(),
    );

    /// Listen to device orientation change
    toggleDeviceOrientationLister = ever(
      readSetting.deviceDirection,
      (_) => updateDeviceOrientation(),
    );

    /// Listen to read direction change
    readDirectionLister = ever(
      readSetting.readDirection,
      (_) => onEffectiveSettingChanged(),
    );

    imageSpaceLister = ever(readSetting.imageSpace, (_) {
      updateSafely([layoutId]);
    });

    displayFirstPageAloneListener = ever(
      readSetting.displayFirstPageAlone,
      (_) => _syncDisplayFirstPageAloneToState(),
    );
    smartAutoSpreadListener = ever(readSetting.enableSmartAutoSpread, (_) {
      updateSafely([layoutId, topMenuId]);
    });
    portraitDisplayFirstPageAloneListener = ever(
      readSetting.portraitDisplayFirstPageAlone,
      (_) {
        if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
            isPortrait) {
          _syncDisplayFirstPageAloneToState();
        }
      },
    );
    landscapeDisplayFirstPageAloneListener = ever(
      readSetting.landscapeDisplayFirstPageAlone,
      (_) {
        if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
            !isPortrait) {
          _syncDisplayFirstPageAloneToState();
        }
      },
    );

    /// Listen to orientation-specific settings changes for rebuild
    orientationSpecificReadDirectionLister = ever(
      readSetting.enableOrientationSpecificReadDirection,
      (_) => onEffectiveSettingChanged(),
    );
    portraitReadDirectionLister = ever(readSetting.portraitReadDirection, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
          isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    landscapeReadDirectionLister = ever(readSetting.landscapeReadDirection, (
      _,
    ) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
          !isPortrait) {
        onEffectiveSettingChanged();
      }
    });
    autoDetectWebtoonListener =
        ever(readSetting.autoDetectWebtoon, (_) => onEffectiveSettingChanged());
    portraitImageRegionWidthRatioLister =
        ever(readSetting.portraitImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
          isPortrait) {
        updateSafely([layoutId]);
      }
    });
    landscapeImageRegionWidthRatioLister =
        ever(readSetting.landscapeImageRegionWidthRatio, (_) {
      if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
          !isPortrait) {
        updateSafely([layoutId]);
      }
    });

    if (!GetPlatform.isDesktop) {
      state.battery.batteryLevel.then((value) => state.batteryLevel = value);
    }

    /// refresh current time and battery level info; the per-second timer is
    /// only useful while the status info is shown in the read menu
    refreshCurrentTimeAndBatteryLevelTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshCurrentTimeAndBatteryLevel(),
    );
    showStatusInfoLister = ever(
      readSetting.showStatusInfo,
      (_) => _syncStatusInfoTimer(),
    );
    if (readSetting.showStatusInfo.isFalse) {
      refreshCurrentTimeAndBatteryLevelTimer.cancel();
    }

    flushReadProgressTimer = Timer.periodic(
      const Duration(seconds: 5),
      (_) => _flushReadProgress(),
    );

    if (readSetting.keepScreenAwakeWhenReading.isTrue) {
      WakelockPlus.enable();
    }

    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      applyCurrentBrightness();
    }
    enableCustomBrightnessListener = ever(
      readSetting.enableCustomReadBrightness,
      (_) {
        if (GetPlatform.isMobile &&
            readSetting.enableCustomReadBrightness.isTrue) {
          applyCurrentBrightness();
        } else {
          resetBrightness();
        }
      },
    );
    customBrightnessListener = ever(readSetting.customBrightness, (_) {
      applyCurrentBrightness();
    });

    enableBottomMenuListener = ever(readSetting.enableBottomMenu, (_) {
      updateSafely([topMenuId]);
    });

    preloadListener = everAll([
      readSetting.preloadPageCountLocal,
      readSetting.preloadPageCount,
      readSetting.preloadDistanceLocal,
      readSetting.preloadDistance,
    ], (_) => updateSafely([layoutId]));
    readerEngine2Listener = ever(performanceSetting.enableReaderEngine2, (_) {
      if (performanceSetting.enableReaderEngine2.isFalse) {
        readerPipelineScheduler.clear();
        readerImagePrefetchQueue.clear();
      } else {
        readerPipelineScheduler.updateViewport([
          state.readPageInfo.currentImageIndex,
        ]);
        _syncImagePrefetchPlan();
      }
      updateSafely([layoutId]);
    });
    performanceGovernorListener = ever(
      performanceSetting.enablePerformanceGovernor,
      (_) => _syncPerformanceGovernor(),
    );
    progressiveImagePipelineListener = ever(
      performanceSetting.enableProgressiveImagePipeline,
      (_) => updateSafely([layoutId]),
    );
    _syncPerformanceGovernor();

    _syncDisplayFirstPageAloneToState();

    tapZoneConfigListener =
        ever(readSetting.tapZoneConfigJson, (_) => updateSafely([tapZoneId]));

    _maybeShowTapZoneGuide();

    inited = true;
    if (!delayInitCompleter.isCompleted) {
      delayInitCompleter.complete();
    }

    unawaited(_restoreContinuousTranslation());
    _startLanThumbnails();
  }

  void _startLanThumbnails() {
    final String? deviceId = state.readPageInfo.sourceDeviceId;
    final String? galleryUrl = state.readPageInfo.galleryUrl;
    if (isClosed ||
        deviceId == null ||
        galleryUrl == null ||
        galleryUrl.isEmpty) {
      return;
    }
    _lanThumbnailFiller = LanThumbnailFiller(
      pageCount: state.readPageInfo.pageCount,
      fetch:
          (int index) => lanSharingRuntime.fetchPageThumbnail(
            galleryUrl: galleryUrl,
            pageIndex: index,
            sourceDeviceId: deviceId,
          ),
      onLoaded: (int index, Uint8List bytes) {
        state.lanThumbnails[index] = bytes;
        updateSafely([
          thumbnailItemId(index),
          '$onlineImageId::$index',
          '$parseImageUrlStateId::$index',
        ]);
      },
    )..focus(state.readPageInfo.currentImageIndex);
  }

  Future<void> _maybeShowTapZoneGuide() async {
    String? shown =
        await localConfigService.read(configKey: ConfigEnum.tapZoneGuideShown);
    if (isClosed || shown != null) {
      return;
    }
    state.showTapZoneGuide = true;
    updateSafely([guideOverlayId]);
  }

  void dismissTapZoneGuide() {
    state.showTapZoneGuide = false;
    update([guideOverlayId]);
    localConfigService.write(
        configKey: ConfigEnum.tapZoneGuideShown, value: 'true');
  }

  @override
  void onClose() {
    _lanCancellation.cancel();
    _lanThumbnailFiller?.dispose();
    _imageRetries.dispose();

    readerPipelineScheduler.dispose();
    readerImagePrefetchQueue.dispose();
    readerPerformanceGovernor.stop();

    // Leaving the gallery must stop any in-flight translation batch so the
    // OCR/API work is not carried on in the background.
    _translationOn = false;
    continuousTranslation.stop();
    imageTranslationService.cancelBatch();
    _voicePageTurn.dispose();
    unawaited(fishAudioSpeechService.stop());
    _cancelInpaintingTasks();
    for (final ImageTranslationRequest request
        in state.imageTranslationRequests.values) {
      imageTranslationService.releaseInMemoryResult(request.cacheKey);
    }
    _translationHydrationScheduler.dispose();
    _translationViewport.clear();

    _saveSessionCache();

    WidgetsBinding.instance.removeObserver(this);

    state.focusNode.dispose();
    refreshCurrentTimeAndBatteryLevelTimer.cancel();
    toggleTurnPageByVolumeKeyLister.dispose();
    toggleCurrentImmersiveModeLister.dispose();
    toggleDeviceOrientationLister.dispose();
    showStatusInfoLister.dispose();
    readDirectionLister.dispose();
    imageSpaceLister.dispose();
    flushReadProgressTimer.cancel();
    displayFirstPageAloneListener.dispose();
    smartAutoSpreadListener.dispose();
    enableCustomBrightnessListener.dispose();
    customBrightnessListener.dispose();
    preloadListener.dispose();
    readerEngine2Listener.dispose();
    performanceGovernorListener.dispose();
    progressiveImagePipelineListener.dispose();
    enableBottomMenuListener.dispose();
    orientationSpecificReadDirectionLister.dispose();
    portraitReadDirectionLister.dispose();
    landscapeReadDirectionLister.dispose();
    portraitImageRegionWidthRatioLister.dispose();
    landscapeImageRegionWidthRatioLister.dispose();
    portraitDisplayFirstPageAloneListener.dispose();
    landscapeDisplayFirstPageAloneListener.dispose();
    autoDetectWebtoonListener.dispose();
    tapZoneConfigListener.dispose();
    _switchGalleryHintTimer?.cancel();

    restoreVolumeListener();

    _flushReadProgress();

    /// keep them when switching to another gallery, otherwise system bars, screen orientation and brightness would flicker
    if (!isSwitchingGallery) {
      restoreImmersiveMode();

      restoreDeviceOrientation();

      if (readSetting.enableCustomReadBrightness.isTrue) {
        resetBrightness();
      }

      WakelockPlus.disable();
    }

    /// Gallery image retain released by [GalleryImagesRetainer.onClose]
    /// (super.onClose below). If the gallery is fully downloaded and no
    /// other consumer holds a retain, the list is evicted there.

    Get.delete<VerticalListLayoutLogic>(force: true);
    Get.delete<HorizontalListLayoutLogic>(force: true);
    Get.delete<HorizontalPageLayoutLogic>(force: true);
    Get.delete<HorizontalDoubleColumnLayoutLogic>(force: true);

    executor.close();
    cacheExecutor.close();

    /// Unpause + forget every animation gate this page created so a codec
    /// parked on a gate is not frozen forever after the page is torn down.
    EHImageAnimationGateRegistry.clear();
    super.onClose();
  }

  void beginToParseImageHref(int index, {int? priority}) {
    if (state.thumbnails[index] != null) {
      return;
    }
    if (state.parseImageHrefsStates[index] == LoadingState.loading) {
      return;
    }

    final int imagesPerDetailPage = state.thumbnailsCountPerPage;
    final int requestPageIndex = index ~/ imagesPerDetailPage;
    if (_parsingHrefPages.contains(requestPageIndex)) {
      return;
    }

    state.parseImageHrefsStates[index] = LoadingState.loading;
    updateSafely(['$parseImageHrefsStateId::$index']);
    _parsingHrefPages.add(requestPageIndex);

    _scheduleHrefParse(
      index,
      requestPageIndex,
      imagesPerDetailPage,
      priority ?? normalPriority,
    );
  }

  Future<void> _tryHydrateManifestFromLan() {
    final String? galleryUrl = state.readPageInfo.galleryUrl;
    if (_lanManifestAttempted || galleryUrl == null || galleryUrl.isEmpty) {
      return Future<void>.value();
    }
    return _lanManifestHydrationFuture ??= () async {
      try {
        final LanGalleryManifest? manifest = await lanSharingRuntime
            .fetchGalleryManifest(
              galleryUrl: galleryUrl,
              sourceDeviceId: state.readPageInfo.sourceDeviceId,
            );
        _lanManifestAttempted = true;
        if (isClosed || manifest == null || manifest.pages.isEmpty) {
          return;
        }
        if (manifest.thumbnailsCountPerPage > 0) {
          state.thumbnailsCountPerPage = manifest.thumbnailsCountPerPage;
        }
        final List<String> updatedIds = <String>[];
        for (final LanGalleryManifestPage page in manifest.pages) {
          if (page.pageIndex < 0 ||
              page.pageIndex >= state.thumbnails.length) {
            continue;
          }
          if (state.thumbnails[page.pageIndex] == null) {
            state.thumbnails[page.pageIndex] = page.thumbnail;
            if (state.parseImageHrefsStates[page.pageIndex] !=
                LoadingState.loading) {
              state.parseImageHrefsStates[page.pageIndex] = LoadingState.idle;
            }
            updatedIds.add('$onlineImageId::${page.pageIndex}');
            updatedIds.add(thumbnailItemId(page.pageIndex));
          }
        }
        if (updatedIds.isNotEmpty) {
          updateSafely(updatedIds);
          _saveSessionCache();
          if (performanceSetting.enableReaderEngine2.isTrue) {
            readerPipelineScheduler.refresh();
          }
        }
      } catch (e) {
        log.warning('Hydrate gallery manifest from LAN failed', e);
      } finally {
        _lanManifestHydrationFuture = null;
      }
    }();
  }

  Future<void> _scheduleHrefParse(
    int index,
    int requestPageIndex,
    int imagesPerDetailPage,
    int priority,
  ) async {
    await _tryHydrateManifestFromLan();
    if (isClosed) {
      _parsingHrefPages.remove(requestPageIndex);
      return;
    }
    final int currentImagesPerDetailPage = state.thumbnailsCountPerPage;
    final int currentRequestPageIndex = index ~/ currentImagesPerDetailPage;
    if (currentRequestPageIndex != requestPageIndex) {
      _parsingHrefPages.remove(requestPageIndex);
      _parsingHrefPages.add(currentRequestPageIndex);
    }
    final int pageStart =
        currentRequestPageIndex * currentImagesPerDetailPage;
    final int pageEnd = min(
      pageStart + currentImagesPerDetailPage - 1,
      state.readPageInfo.pageCount - 1,
    );
    bool sliceComplete = true;
    for (int i = pageStart; i <= pageEnd; i++) {
      if (state.thumbnails[i] == null) {
        sliceComplete = false;
        break;
      }
    }
    if (sliceComplete) {
      _parsingHrefPages.remove(currentRequestPageIndex);
      state.parseImageHrefsStates[index] = LoadingState.idle;
      updateSafely([
        '$parseImageHrefsStateId::$index',
        '$onlineImageId::$index',
        thumbnailItemId(index),
      ]);
      return;
    }

    imagesPerDetailPage = currentImagesPerDetailPage;
    requestPageIndex = currentRequestPageIndex;

    bool cached = false;
    bool probed = false;
    try {
      cached = await ehRequest.hasCachedDetailPage(
        state.readPageInfo.galleryUrl!,
        requestPageIndex,
      );
      probed = true;
    } catch (e) {
      log.warning('Check detail page cache failed, use rate limited parse', e);
      cached = false;
    }

    Future<void> task() async {
      try {
        if (priority < normalPriority &&
            !readerPipelineScheduler.isDetailPagePlanned(
              requestPageIndex,
              imagesPerDetailPage,
            )) {
          state.parseImageHrefsStates[index] = LoadingState.idle;
          updateSafely(['$parseImageHrefsStateId::$index']);
          return;
        }
        await parseImageHref(index, alreadyProbed: probed && !cached);
      } finally {
        _parsingHrefPages.remove(requestPageIndex);
      }
    }

    try {
      if (cached) {
        await cacheExecutor.scheduleTask(priority, task);
      } else {
        /// limit the rate of parsing to decrease the lagging of build
        await executor.scheduleTask(priority, task);
      }
    } catch (e, stackTrace) {
      _parsingHrefPages.remove(requestPageIndex);
      log.error(
        'Unexpected thumbnail href parse failure, detail page: $requestPageIndex',
        e,
        stackTrace,
      );
      if (!isClosed) {
        _markHrefPageError(requestPageIndex, 'parsePageFailed'.tr);
      }
    }
  }

  /// User explicitly jumped to [imageIndex]: warm the page cache for the
  /// target detail page and the two pages on each side. Prefetches bypass the
  /// rate-limited [executor] so the burst is not delayed by other parsing, and
  /// simply fill the cache; the normal lazy parse still fills thumbnails when
  /// the user reaches those pages (then served from cache).
  void prefetchDetailPagesAround(int imageIndex) {
    if (state.readPageInfo.mode != ReadMode.online ||
        state.readPageInfo.galleryUrl == null) {
      return;
    }
    final int pageCount = state.readPageInfo.pageCount;
    final int thumbnailsCountPerPage = state.thumbnailsCountPerPage;
    if (pageCount <= 0 || thumbnailsCountPerPage <= 0) {
      return;
    }
    final int maxPageIndex = (pageCount - 1) ~/ thumbnailsCountPerPage;
    final int targetPageIndex = imageIndex ~/ thumbnailsCountPerPage;
    final int from = max(0, targetPageIndex - 2);
    final int to = min(maxPageIndex, targetPageIndex + 2);
    for (int pageIndex = from; pageIndex <= to; pageIndex++) {
      _prefetchDetailPage(pageIndex);
    }
  }

  void _prefetchDetailPage(int pageIndex) {
    if (_prefetchingPages.contains(pageIndex) ||
        _parsingHrefPages.contains(pageIndex) ||
        _isDetailPageParsed(pageIndex)) {
      return;
    }
    _prefetchingPages.add(pageIndex);
    unawaited(_doPrefetchDetailPage(pageIndex));
  }

  bool _isDetailPageParsed(int pageIndex) {
    final int start = pageIndex * state.thumbnailsCountPerPage;
    final int end = min(
      start + state.thumbnailsCountPerPage - 1,
      state.readPageInfo.pageCount - 1,
    );
    for (int i = start; i <= end; i++) {
      if (state.thumbnails[i] == null) {
        return false;
      }
    }
    return true;
  }

  Future<void> _doPrefetchDetailPage(int pageIndex) async {
    try {
      await ehRequest.requestDetailPage(
        galleryUrl: state.readPageInfo.galleryUrl!,
        thumbnailsPageIndex: pageIndex,
        parser: EHSpiderParser.detailPage2RangeAndThumbnails,
      );
    } catch (e) {
      log.warning('Prefetch detail page $pageIndex failed', e);
    } finally {
      _prefetchingPages.remove(pageIndex);
    }
  }

  Future<void> parseImageHref(int index, {bool alreadyProbed = false}) async {
    if (state.thumbnails[index] != null) {
      state.parseImageHrefsStates[index] = LoadingState.idle;
      updateSafely(['$onlineImageId::$index']);
      return;
    }

    log.trace(
      'Begin to load Thumbnail $index with page size: ${state.thumbnailsCountPerPage}',
    );

    int requestPageIndex = index ~/ state.thumbnailsCountPerPage;

    DetailPageInfo detailPageInfo;
    try {
      detailPageInfo = await retry(
        () => ehRequest.requestDetailPage(
          galleryUrl: state.readPageInfo.galleryUrl!,
          thumbnailsPageIndex: requestPageIndex,
          alreadyProbed: alreadyProbed,
          parser: EHSpiderParser.detailPage2RangeAndThumbnails,
        ),
        maxAttempts: 3,
        retryIf: (e) => e is DioException,
        onRetry: (e) => log.error(
          'Get thumbnails error!',
          (e as DioException).errorMsg,
        ),
      );
    } on DioException catch (_) {
      _markHrefPageError(requestPageIndex, 'parsePageFailed'.tr);
      return;
    } on EHSiteException catch (e) {
      _markHrefPageError(requestPageIndex, e.message);
      return;
    }

    state.parseImageHrefsStates[index] = LoadingState.idle;

    /// some gallery's [thumbnailsCountPerPage] is not equal to default setting, we need to compute and update it.
    /// For example, default setting is 40, but some galleries' thumbnails has only high quality thumbnails, which results in 20.
    bool thumbnailsCountPerPageChanged =
        state.thumbnailsCountPerPage != detailPageInfo.thumbnailsCountPerPage;
    state.thumbnailsCountPerPage = detailPageInfo.thumbnailsCountPerPage;

    for (int i = detailPageInfo.imageNoFrom;
        i <= detailPageInfo.imageNoTo;
        i++) {
      state.thumbnails[i] =
          detailPageInfo.thumbnails[i - detailPageInfo.imageNoFrom];
    }

    /// If we changed profile setting in EH site and have cached in JHenTai, we need to remove the cache to get the latest page info before re-parsing
    if (state.thumbnails[index] == null) {
      log.download(
        'Parse image hrefs error, thumbnails count per page is not equal to default setting, parse again. Thumbnails count per page: ${detailPageInfo.thumbnailsCountPerPage}, changed: $thumbnailsCountPerPageChanged',
      );
      await ehRequest.removeCacheByGalleryUrlAndPage(
        state.readPageInfo.galleryUrl!,
        requestPageIndex,
      );
      _parsingHrefPages.remove(requestPageIndex);
      return beginToParseImageHref(index);
    }

    updateSafely([
      for (int i = detailPageInfo.imageNoFrom;
          i <= detailPageInfo.imageNoTo;
          i++) ...['$onlineImageId::$i', thumbnailItemId(i)],
    ]);
    _saveSessionCache();
    if (performanceSetting.enableReaderEngine2.isTrue) {
      readerPipelineScheduler.refresh();
    }
  }

  void _markHrefPageError(int requestPageIndex, String message) {
    state.parseImageHrefErrorMsg = message;
    final int pageStart = requestPageIndex * state.thumbnailsCountPerPage;
    final int pageEnd = min(
      pageStart + state.thumbnailsCountPerPage - 1,
      state.readPageInfo.pageCount - 1,
    );

    final List<String> ids = [];
    for (int i = pageStart; i <= pageEnd; i++) {
      if (state.thumbnails[i] != null) {
        continue;
      }
      state.parseImageHrefsStates[i] = LoadingState.error;
      ids.add('$parseImageHrefsStateId::$i');
    }
    if (ids.isNotEmpty) {
      update(ids);
    }
  }

  void beginToParseImageUrl(
    int index,
    bool reParse, {
    String? reloadKey,
    int? priority,
  }) {
    if (state.parseImageUrlStates[index] == LoadingState.loading) {
      return;
    }

    state.parseImageUrlStates[index] = LoadingState.loading;
    updateSafely(['$parseImageUrlStateId::$index']);

    unawaited(
      _scheduleUrlParse(index, reParse, reloadKey, priority ?? normalPriority),
    );
  }

  Future<void> _scheduleUrlParse(
    int index,
    bool reParse,
    String? reloadKey,
    int priority,
  ) async {
    try {
      if (reParse) {
        await executor.scheduleTask(
          priority,
          () => parseImageUrl(index, reParse, reloadKey),
        );
        return;
      }

      bool cached = false;
      bool probed = false;
      Future<GalleryImage?> Function()? hostFallback;
      final String? href = state.thumbnails[index]?.replacedMPVHref(index + 1);
      if (href != null) {
        // A page already on this device needs neither the host nor the site.
        GalleryImage? lanImage = await lanSharingRuntime.lookupLocalCachedImage(
          href,
          includePath: false,
        );
        if (lanImage == null) {
          Future<GalleryImage?> askHost() => LanRequestOptions(
            priority:
                index == state.readPageInfo.currentImageIndex
                    ? LanImageRequestPriority.current
                    : LanImageRequestPriority.prefetch,
            cancellation: _lanCancellation,
          ).run(
            () => lanSharingRuntime.fetchCachedImage(
              href,
              // The gallery context lets a trusted host serve the page from its
              // DOWNLOADED copy, not just the online image cache.
              galleryUrl: state.readPageInfo.galleryUrl,
              pageIndex: index,
              sourceDeviceId: state.readPageInfo.sourceDeviceId,
            ),
          );
          if (state.readPageInfo.sourceDeviceId != null) {
            // A gallery opened from the host has no better source.
            lanImage = await askHost();
          } else if (_lanSlowUntil?.isAfter(DateTime.now()) ?? false) {
            hostFallback = askHost;
          } else {
            final Future<GalleryImage?> request = askHost();
            lanImage = await request.timeout(
              _lanImageTimeout,
              onTimeout: () {
                _lanSlowUntil = DateTime.now().add(_lanSlowBackoff);
                hostFallback = () => request;
                return null;
              },
            );
          }
        }
        if (_lanCancellation.isCancelled) {
          return;
        }
        if (lanImage != null) {
          state.images[index] = lanImage;
          state.parseImageUrlStates[index] = LoadingState.success;
          updateSafely(['$onlineImageId::$index']);
          _syncImagePrefetchPlan();
          return;
        }
        try {
          cached = await ehRequest.hasCachedImagePage(
            href,
            reloadKey: reloadKey,
          );
          probed = true;
        } catch (e) {
          log.warning(
            'Check image page cache failed, use rate limited parse',
            e,
          );
          cached = false;
        }
      }

      Future<void> task() {
        if (priority < normalPriority &&
            !readerPipelineScheduler.isPlanned(index)) {
          state.parseImageUrlStates[index] = LoadingState.idle;
          updateSafely(['$parseImageUrlStateId::$index']);
          return Future.value();
        }
        return parseImageUrl(
          index,
          reParse,
          reloadKey,
          alreadyProbed: probed && !cached,
        );
      }

      if (cached) {
        await cacheExecutor.scheduleTask(priority, task);
      } else {
        await executor.scheduleTask(priority, task);
      }
      if (hostFallback != null &&
          !isClosed &&
          state.parseImageUrlStates[index] == LoadingState.error) {
        // This device may only reach the site through the host.
        final GalleryImage? fromHost = await hostFallback!();
        if (fromHost != null &&
            !isClosed &&
            state.parseImageUrlStates[index] == LoadingState.error) {
          state.images[index] = fromHost;
          state.parseImageUrlStates[index] = LoadingState.success;
          updateSafely(['$onlineImageId::$index']);
          _syncImagePrefetchPlan();
        }
      }
    } catch (e, stackTrace) {
      log.error(
        'Unexpected image URL parse failure, index: $index',
        e,
        stackTrace,
      );
      if (!isClosed) {
        state.parseImageUrlStates[index] = LoadingState.error;
        state.parseImageUrlErrorMsg[index] = 'parseURLFailed'.tr;
        updateSafely(['$parseImageUrlStateId::$index']);
      }
    }
  }

  Future<void> parseImageUrl(
    int index,
    bool reParse,
    String? reloadKey, {
    bool alreadyProbed = false,
  }) async {
    GalleryImage image;
    try {
      image = await retry(
        () => requestImage(
          index,
          reParse,
          reloadKey,
          alreadyProbed: alreadyProbed,
        ),
        maxAttempts: 3,
        retryIf: (e) => e is DioException,
        onRetry: (e) => log.error(
          'Parse gallery image failed, index: ${index.toString()}',
          (e as DioException).errorMsg,
        ),
      );
    } on DioException catch (_) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = 'parseURLFailed'.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    } on EHParseException catch (e) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = e.message.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    } on EHSiteException catch (e) {
      state.parseImageUrlStates[index] = LoadingState.error;
      state.parseImageUrlErrorMsg[index] = e.message.tr;
      updateSafely(['$parseImageUrlStateId::$index']);
      return;
    }

    state.images[index] = image;
    final String? href = state.thumbnails[index]?.replacedMPVHref(index + 1);
    if (href != null) {
      unawaited(lanSharingRuntime.recordImagePage(href, image));
    }
    state.parseImageUrlStates[index] = LoadingState.success;
    updateSafely(['$onlineImageId::$index']);
    _syncImagePrefetchPlan();
  }

  Future<GalleryImage> requestImage(
    int index,
    bool reParse,
    String? reloadKey, {
    bool alreadyProbed = false,
  }) {
    return ehRequest.requestImagePage(
      state.thumbnails[index]!.replacedMPVHref(index + 1),
      reloadKey: reloadKey,
      alreadyProbed: alreadyProbed,
      parser: EHSpiderParser.imagePage2GalleryImage,
      useCacheIfAvailable: !reParse,
    );
  }

  final Map<int, int> localImageReloadRevisions = {};
  static const localImageReloadId = 'localImageReload';

  void reloadCurrentImage() {
    final info = state.readPageInfo;
    final page = info.currentImageIndex;
    if (page < 0 || page >= info.pageCount) return;
    if (info.mode == ReadMode.online) {
      unawaited(reloadImage(page));
      return;
    }
    localImageReloadRevisions.update(
      page,
      (revision) => revision + 1,
      ifAbsent: () => 1,
    );
    updateSafely(['$localImageReloadId::$page']);
  }

  Future<void> reloadImage(int index, {bool automatic = false}) async {
    if (isClosed) {
      return;
    }
    if (automatic) {
      _imageRetries.cancelPending(index);
    } else {
      _imageRetries.reset(index);
      _automaticallyRefreshedImagePages.remove(index);
    }
    String? reloadKey;
    if (state.images[index] != null) {
      reloadKey = state.images[index]!.reloadKey;
      final String url = effectiveEHImageUrl(state.images[index]!.url);
      await clearDiskCachedImage(url, cacheKey: normalizedImageCacheKey(url));
    }
    // The reloaded image is a different picture; drop any stale translation
    // overlay (and its result) so old blocks/text are not drawn over it.
    final oldRequest = state.imageTranslationRequests.remove(index);
    if (oldRequest != null) {
      imageTranslationService.removeResult(oldRequest.cacheKey);
    }
    state.images[index] = null;
    state.loadedOnlineImageIndices.remove(index);
    state.failedOnlineImageIndices.remove(index);
    beginToParseImageUrl(index, true, reloadKey: reloadKey);
    updateSafely(['$onlineImageId::$index']);
  }

  /// Retry transport failures on the current URL. Only an expired/missing
  /// direct URL can spend one automatic EH reload-key refresh per failure run.
  void autoRetryFailedImage(
    int index, {
    Object? error,
    VoidCallback? retryCurrentImage,
  }) {
    if (state.loadedOnlineImageIndices.contains(index)) {
      return;
    }
    final int retryCount = _imageRetries.attemptsFor(index);
    final ReaderImageRetryPlan? plan = ReaderImageRetryPlan.forFailure(
      error: error,
      attempts: retryCount,
      urlRefreshUsed: _automaticallyRefreshedImagePages.contains(index),
      retryInterval: Duration(
        milliseconds: readSetting.imageTimeoutRetryInterval.value,
      ),
    );
    if (plan == null || (!plan.refreshUrl && retryCurrentImage == null)) {
      return;
    }
    final int maxRetryCount = readSetting.imageTimeoutRetryCount.value;
    final String reason =
        plan.refreshUrl ? 'expired image URL' : 'transport failure';
    _imageRetries.schedule(
      index: index,
      maxAttempts: maxRetryCount,
      delay: plan.delay,
      enabled: () => !isClosed && readSetting.enableImageTimeoutRetry.isTrue,
      onRetry: () {
        log.info(
          'Auto retry online image, index: $index, reason: $reason, attempt: ${retryCount + 1}/$maxRetryCount',
        );
        if (plan.refreshUrl) {
          _automaticallyRefreshedImagePages.add(index);
          unawaited(reloadImage(index, automatic: true));
        } else {
          state.failedOnlineImageIndices.remove(index);
          retryCurrentImage?.call();
        }
      },
    );
  }

  /// Called when image bytes finish loading, so a later failure of the same
  /// image can trigger one automatic retry again.
  void markOnlineImageLoaded(
    int index, {
    required ReaderPageHydrator hydrateTranslation,
  }) {
    _imageRetries.reset(index);
    _automaticallyRefreshedImagePages.remove(index);
    if (!state.loadedOnlineImageIndices.add(index)) {
      return;
    }

    // completedWidgetBuilder runs while the image widget is building. Defer
    // the rebuild that removes the thumbnail layer until that frame finishes.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!isClosed) {
        updateSafely(['$onlineImageId::$index']);
        _scheduleTranslationHydration(
          index,
          hydrateTranslation,
          retryIfActive: true,
        );
      }
    });
  }

  /// Retry loading failed online images, covering a scope decided by
  /// [readSetting.failedImageRetryScope]. [fromIndex] is the image the user
  /// tapped; with the "current page and after" scope it also reloads every
  /// failed image at or after that index, and with "all" every failed image.
  void retryFailedImages({required int fromIndex}) {
    final FailedImageRetryScope scope = readSetting.failedImageRetryScope.value;

    if (scope == FailedImageRetryScope.retrySingleImage) {
      reloadImage(fromIndex);
      return;
    }

    final List<int> targets = [];
    for (int i = 0; i < state.readPageInfo.pageCount; i++) {
      if (scope == FailedImageRetryScope.retryCurrentPageAndAfter &&
          i < fromIndex) {
        continue;
      }
      final bool isFailed =
          state.parseImageUrlStates[i] == LoadingState.error ||
              state.failedOnlineImageIndices.contains(i);
      if (i == fromIndex || isFailed) {
        targets.add(i);
      }
    }

    log.info('Retry failed images, scope: $scope, targets: $targets');
    for (int index in targets) {
      reloadImage(index);
    }
  }

  void listen2VolumeKeys() {
    if (readSetting.enablePageTurnByVolumeKeys.isFalse) {
      volumeService.cancelListen();
      return;
    }

    volumeService.listen((VolumeEventType type) {
      if (type == VolumeEventType.volumeUp) {
        layoutLogic.toPrev();
      } else if (type == VolumeEventType.volumeDown) {
        layoutLogic.toNext();
      }
    });
  }

  void restoreVolumeListener() {
    volumeService.cancelListen();
  }

  /// If [immersiveMode], switch to [SystemUiMode.immersiveSticky], otherwise reset to [SystemUiMode.edgeToEdge]
  void applyCurrentImmersiveMode() {
    if (GetPlatform.isWindows) {
      clearImageContainerSized();
      updateSafely([pageId]);
    }

    if (readSetting.enableImmersiveMode.isTrue) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void restoreImmersiveMode() {
    if (GetPlatform.isMobile) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
  }

  void applyCurrentBrightness() {
    if (GetPlatform.isMobile && readSetting.enableCustomReadBrightness.isTrue) {
      ScreenBrightness().setScreenBrightness(
        readSetting.customBrightness.value.toDouble() / 100,
      );
    }
  }

  void resetBrightness() {
    if (GetPlatform.isMobile) {
      ScreenBrightness().resetScreenBrightness();
    }
  }

  void updateDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.deviceDirection.value == DeviceDirection.followSystem) {
      restoreDeviceOrientation();
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
    }
  }

  void restoreDeviceOrientation() {
    if (!GetPlatform.isMobile) {
      return;
    }

    SystemChrome.setPreferredOrientations([]);
  }

  @override
  void didChangeMetrics() {
    if (readSetting.enableSmartAutoSpread.isTrue) {
      updateSafely([layoutId, topMenuId]);
    }
    if (!GetPlatform.isMobile) {
      return;
    }

    if (readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return;
    }

    if (readSetting.deviceDirection.value != DeviceDirection.followSystem) {
      return;
    }

    final Size size =
        WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    final bool isPortrait = size.height >= size.width;

    if (_lastIsPortrait == null) {
      _lastIsPortrait = isPortrait;
      return;
    }

    if (_lastIsPortrait == isPortrait) {
      return;
    }

    _lastIsPortrait = isPortrait;

    final ReadDirection targetDirection = isPortrait
        ? readSetting.portraitReadDirection.value
        : readSetting.landscapeReadDirection.value;
    final String directionName = targetDirection.name.tr;
    final String orientationKey = isPortrait ? 'portrait' : 'landscape';
    toast(
      '${'autoSwitchedReadDirection'.tr}: $directionName (${orientationKey.tr})',
    );

    onEffectiveSettingChanged();
  }

  void onEffectiveSettingChanged() {
    clearImageContainerSized();
    state.readPageInfo.initialIndex = state.readPageInfo.currentImageIndex;
    _syncDisplayFirstPageAloneToState();
    updateSafely([layoutId]);
  }

  void _syncDisplayFirstPageAloneToState() {
    final bool effective = effectiveDisplayFirstPageAlone;
    if (state.displayFirstPageAlone != effective) {
      state.displayFirstPageAlone = effective;
      layoutLogic.toggleDisplayFirstPageAlone();
      updateSafely([topMenuId, bottomMenuId]);
    }
  }

  bool get isPortrait {
    if (readSetting.deviceDirection.value == DeviceDirection.portrait) {
      return true;
    }
    if (readSetting.deviceDirection.value == DeviceDirection.landscape) {
      return false;
    }
    final Size size =
        WidgetsBinding.instance.platformDispatcher.views.first.physicalSize;
    return size.height >= size.width;
  }

  ReadDirection get effectiveReadDirection {
    ReadDirection base;
    if (readSetting.autoDetectWebtoon.isTrue &&
        state.readPageInfo.readDirection != null) {
      base = state.readPageInfo.readDirection!;
    } else if (readSetting.enableOrientationSpecificReadDirection.isFalse ||
        !GetPlatform.isMobile) {
      base = readSetting.readDirection.value;
    } else if (isPortrait) {
      base = readSetting.portraitReadDirection.value;
    } else {
      base = readSetting.landscapeReadDirection.value;
    }

    return ReadSetting.normalizeReadDirection(base);
  }

  void saveReadDirection(ReadDirection value) {
    state.readPageInfo.readDirection = null;

    if (readSetting.enableOrientationSpecificReadDirection.isTrue &&
        GetPlatform.isMobile) {
      if (isPortrait) {
        readSetting.savePortraitReadDirection(value);
      } else {
        readSetting.saveLandscapeReadDirection(value);
      }
    } else {
      readSetting.saveReadDirection(value);
    }
  }

  int get effectiveImageRegionWidthRatio {
    if (!GetPlatform.isMobile ||
        readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.imageRegionWidthRatio.value;
    }
    return isPortrait
        ? readSetting.portraitImageRegionWidthRatio.value
        : readSetting.landscapeImageRegionWidthRatio.value;
  }

  bool get effectiveDisplayFirstPageAlone {
    if (!GetPlatform.isMobile ||
        readSetting.enableOrientationSpecificReadDirection.isFalse) {
      return readSetting.displayFirstPageAlone.value;
    }
    return isPortrait
        ? readSetting.portraitDisplayFirstPageAlone.value
        : readSetting.landscapeDisplayFirstPageAlone.value;
  }

  bool get isInListReadDirection =>
      ReadSetting.isListDirection(effectiveReadDirection);

  bool get isInDoubleColumnReadDirection =>
      ReadSetting.isDoubleColumnDirection(effectiveReadDirection);

  bool get isInSinglePageReadDirection =>
      ReadSetting.isSinglePageDirection(effectiveReadDirection);

  bool get isInFitWidthReadDirection =>
      ReadSetting.isFitWidthDirection(effectiveReadDirection);

  bool get isInRight2LeftDirection =>
      ReadSetting.isRight2LeftDirection(effectiveReadDirection);

  void toggleMenu() {
    state.isMenuOpen = !state.isMenuOpen;
    update([topMenuId, bottomMenuId, rightBottomInfoId]);
  }

  Future<void> toggleAutoMode() async {
    if (state.autoMode) {
      return closeAutoMode();
    }

    bool? begin = await Get.dialog(const AutoModeIntervalDialog());
    if (begin == null || !begin) {
      return;
    }

    enterAutoMode();
  }

  void enterAutoMode() {
    state.autoMode = true;
    update([autoModeId]);
    layoutLogic.enterAutoMode();
  }

  void closeAutoMode() {
    state.autoMode = false;
    update([autoModeId]);
    layoutLogic.closeAutoMode();
  }

  void handleTapZone(int index) {
    if (!inited) {
      return;
    }

    if (state.isScrolling) {
      return;
    }

    switch (readSetting.tapZoneConfig.actions[index]) {
      case TapZoneAction.none:
        break;
      case TapZoneAction.toggleMenu:
        toggleMenu();
      case TapZoneAction.prevPage:
        toPrev();
      case TapZoneAction.nextPage:
        toNext();
      case TapZoneAction.flipLeft:
        toLeft();
      case TapZoneAction.flipRight:
        toRight();
    }
  }

  /// click right arrow key
  void toLeft() {
    layoutLogic.toLeft();
  }

  /// click right arrow key
  void toRight() {
    layoutLogic.toRight();
  }

  /// to prev image or screen
  void toPrev() {
    layoutLogic.toPrev();
  }

  /// to next image or screen
  void toNext() {
    layoutLogic.toNext();
  }

  void handleM() {
    toggleDisplayFirstPageAlone();
  }

  void jump2ImageIndex(int pageIndex) {
    layoutLogic.jump2ImageIndex(pageIndex);
    prefetchDetailPagesAround(pageIndex);
  }

  void handleSlide(double pageNo) {
    state.readPageInfo.currentImageIndex = (pageNo - 1).toInt();
    update([sliderId, pageNoId]);
  }

  void handleSlideEnd(double pageNo) {
    jump2ImageIndex((pageNo - 1).toInt());
    // handleSlide already moved currentImageIndex, so recordReadProgress will
    // not see this as a page change.
    _voicePageTurn.onPageChanged((pageNo - 1).toInt());
    continuousTranslation.onPageChanged();
  }

  /// Sync thumbnails after user scrolling to image whose index is [targetImageIndex]
  void syncThumbnails(int targetImageIndex) {
    if (readSetting.showThumbnails.isFalse) {
      return;
    }

    int? firstThumbnailIndex = getCurrentVisibleThumbnails().firstOrNull?.index;
    int? lastThumbnailIndex = getCurrentVisibleThumbnails().lastOrNull?.index;
    if (firstThumbnailIndex == null) {
      return;
    }

    /// No more thumbnails, do not scroll more
    if (lastThumbnailIndex == state.readPageInfo.pageCount - 1 &&
        targetImageIndex > firstThumbnailIndex) {
      return;
    }

    /// If a new scroll starts before previous scroll end, the previous scroll will be cancelled. So if user keeps scrolling
    /// the list, the scroll of the thumbnail list will be delayed until the user stops scrolling. We use Throttling to avoid.
    _thr.throttle(() {
      scrollThumbnailsToIndex(targetImageIndex);
    });
  }

  void scrollThumbnailsToIndex(int index) {
    if (!isClosed) {
      state.thumbnailsScrollController.scrollTo(
        index: max(0, index - 2),
        duration: const Duration(milliseconds: 200),
      );
    }
  }

  void handleTapSuperResolutionButton() {
    state.useSuperResolution = !state.useSuperResolution;
    log.info('toggle super resolution mode: ${state.useSuperResolution}');
    updateSafely([topMenuId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  String get readerBookmarkGalleryKey =>
      state.readPageInfo.galleryUrl ??
      state.readPageInfo.readProgressRecordStorageKey;

  Future<void> _loadReaderBookmarks() async {
    state.readerBookmarks = await readerBookmarkService.load(
      readerBookmarkGalleryKey,
    );
    if (!isClosed) {
      updateSafely([readerBookmarkId, sliderId]);
    }
  }

  bool isPageBookmarked(int pageIndex) => state.readerBookmarks.any(
        (bookmark) => bookmark.pageIndex == pageIndex && !bookmark.isDeleted,
      );

  Future<void> toggleCurrentPageBookmark() async {
    await togglePageBookmark(state.readPageInfo.currentImageIndex);
  }

  Future<void> togglePageBookmark(int pageIndex) async {
    if (pageIndex < 0 || pageIndex >= state.readPageInfo.pageCount) {
      return;
    }
    await readerBookmarkService.toggle(
      galleryKey: readerBookmarkGalleryKey,
      pageIndex: pageIndex,
    );
    state.readerBookmarks = readerBookmarkService.cached(
      readerBookmarkGalleryKey,
    );
    updateSafely([readerBookmarkId, sliderId]);
  }

  void jumpToBookmark(int pageIndex) {
    if (pageIndex < 0 || pageIndex >= state.readPageInfo.pageCount) {
      return;
    }
    jump2ImageIndex(pageIndex);
  }

  void jumpToNextBookmark() {
    final List<int> pageIndexes = state.readerBookmarks
        .where(
          (bookmark) =>
              !bookmark.isDeleted &&
              bookmark.pageIndex > state.readPageInfo.currentImageIndex &&
              bookmark.pageIndex < state.readPageInfo.pageCount,
        )
        .map((bookmark) => bookmark.pageIndex)
        .toSet()
        .toList()
      ..sort();
    if (pageIndexes.isNotEmpty) {
      jumpToBookmark(pageIndexes.first);
    }
  }

  void toggleReaderSuperResolutionDisplay() {
    state.showReaderSuperResolution = !state.showReaderSuperResolution;
    updateSafely([readerBookmarkId, superResFloatingBallId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  Future<void> toggleOrRunCurrentPageSuperResolution() async {
    final int pageIndex = state.readPageInfo.currentImageIndex;
    if (state.readerSuperResolutionPaths.containsKey(pageIndex)) {
      toggleReaderSuperResolutionDisplay();
      return;
    }
    if (state.isSuperResolvingCurrentPage) {
      return;
    }
    state.isSuperResolvingCurrentPage = true;
    updateSafely([superResFloatingBallId]);
    try {
      await superResolveCurrentImage(pageIndex);
    } finally {
      state.isSuperResolvingCurrentPage = false;
      if (!isClosed) {
        updateSafely([superResFloatingBallId]);
      }
    }
  }

  void toggleRelatedSidebar() {
    state.isRelatedSidebarOpen = !state.isRelatedSidebarOpen;
    updateSafely([relatedSidebarId, topMenuId]);
  }

  Future<void> switchToAdjacentGallery(bool next) async {
    final AdjacentGallery? adjacent =
        state.readPageInfo.adjacentGalleryFinder?.call(next);
    if (adjacent == null || switchGalleryHandler == null) {
      return;
    }
    final ReadPageInfo? nextInfo = await adjacent.loadReadPageInfo();
    if (nextInfo != null && !isClosed) {
      state.isRelatedSidebarOpen = false;
      switchGalleryHandler!(nextInfo);
    }
  }

  Future<void> superResolveCurrentImage([int? requestedPageIndex]) async {
    final int pageIndex =
        requestedPageIndex ?? state.readPageInfo.currentImageIndex;
    final GalleryImage? image = state.images[pageIndex];
    if (image == null) {
      return;
    }
    final String? outputPath = await readerPageSuperResolutionService.upscale(
      galleryKey: readerBookmarkGalleryKey,
      pageIndex: pageIndex,
      mode: state.readPageInfo.mode,
      image: image,
    );
    if (outputPath == null || isClosed) {
      return;
    }
    state.readerSuperResolutionPaths[pageIndex] = outputPath;
    state.showReaderSuperResolution = true;
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
    updateSafely([readerBookmarkId, superResFloatingBallId]);
  }

  void _updateTranslationControls() {
    if (isClosed) {
      return;
    }
    updateSafely([translationMenuId, readerFloatingBallId]);
    // The floating ball and the progress banner listen here.
    imageTranslationService.update([ImageTranslationService.batchProgressId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  /// The one translation switch: the current page first, the next pages ahead
  /// of time, remembered for this gallery.
  Future<void> toggleContinuousTranslation() async {
    if (_translationOn) {
      _translationOn = false;
      continuousTranslation.stop();
      readerTranslationSetupService.cancelDownload();
      state.showImageTranslationOverlay = false;
      _updateTranslationControls();
      await _rememberTranslation(false);
      return;
    }
    if (state.readPageInfo.mode == ReadMode.local) {
      toast('imageTranslationSourceUnavailable'.tr);
      return;
    }
    _translationSetupRecovered = false;
    await _startContinuousTranslation(askToDownload: true);
  }

  Future<void> _restoreContinuousTranslation() async {
    if (state.readPageInfo.mode == ReadMode.local ||
        !await readerTranslationSetupService.isEnabledFor(
          state.readPageInfo.readProgressRecordStorageKey,
        ) ||
        isClosed ||
        _translationOn) {
      return;
    }
    await _startContinuousTranslation(askToDownload: false);
  }

  Future<void> _startContinuousTranslation({
    required bool askToDownload,
  }) async {
    TranslationSetupStatus status =
        await readerTranslationSetupService.prepare();
    if (isClosed) {
      return;
    }
    if (status == TranslationSetupStatus.unavailable) {
      if (askToDownload) {
        toast('liteEditionUnavailableTitle'.tr);
      }
      return;
    }
    if (status == TranslationSetupStatus.needsDownload) {
      if (!askToDownload || !await _confirmModelDownload() || isClosed) {
        return;
      }
      status = TranslationSetupStatus.downloading;
    }
    _translationOn = true;
    state.showImageTranslationOverlay = true;
    _updateTranslationControls();
    await _rememberTranslation(true);
    if (status == TranslationSetupStatus.downloading) {
      bool ready = false;
      try {
        ready = await readerTranslationSetupService.downloadMissing();
      } on Object {
        if (!isClosed) {
          toast('readerTranslationDownloadFailed'.tr);
        }
      }
      unawaited(GgufModelManagerController.instance.refreshStates());
      if (isClosed) {
        return;
      }
      if (!ready) {
        _translationOn = false;
        _updateTranslationControls();
        return;
      }
    }
    if (!isClosed && _translationOn) {
      continuousTranslation.start();
    }
  }

  Future<bool> _confirmModelDownload() async {
    final String models = readerTranslationSetupService
        .missingModels()
        .map(
          (model) => model.size.isEmpty
              ? model.name
              : '${model.name} (${model.size})',
        )
        .join('\n');
    return await Get.dialog<bool>(
          EHDialog(
            title: 'readerTranslationDownloadTitle'.tr,
            content: 'readerTranslationDownloadHint'.trParams({
              'models': models,
            }),
          ),
        ) ==
        true;
  }

  Future<void> _rememberTranslation(bool enabled) =>
      readerTranslationSetupService.setEnabledFor(
        state.readPageInfo.readProgressRecordStorageKey,
        enabled,
      );

  /// An engine went away, e.g. the computer disconnected: switch to another
  /// one that works, once, or pause and say why.
  Future<void> _recoverTranslationSetup() async {
    if (!_translationSetupRecovered) {
      _translationSetupRecovered = true;
      final TranslationSetupStatus status =
          await readerTranslationSetupService.prepare();
      if (isClosed || !_translationOn) {
        return;
      }
      if (status == TranslationSetupStatus.ready) {
        continuousTranslation.start();
        return;
      }
    }
    _translationOn = false;
    toast('readerTranslationSetupRequired'.tr);
    _updateTranslationControls();
  }

  bool get _useContextTranslation =>
      imageTranslationSetting.contextBatchSize.value != ContextBatchSize.one &&
      imageTranslationService.engineRegistry.selectedContextTranslation != null;

  ContinuousPageState _continuousPageState(int index) {
    final GalleryImage? image = state.images[index];
    if (image == null ||
        (state.readPageInfo.mode != ReadMode.online && image.path == null) ||
        (state.readPageInfo.mode == ReadMode.downloaded &&
            image.downloadStatus != DownloadStatus.downloaded)) {
      return ContinuousPageState.waiting;
    }
    final ImageTranslationRequest? request =
        state.imageTranslationRequests[index];
    if (request == null) {
      return ContinuousPageState.pending;
    }
    return switch (imageTranslationService.resultFor(request.cacheKey).status) {
      ImageTranslationStatus.success ||
      ImageTranslationStatus.noText =>
        ContinuousPageState.done,
      ImageTranslationStatus.recognizing ||
      ImageTranslationStatus.translating =>
        ContinuousPageState.waiting,
      _ => ContinuousPageState.pending,
    };
  }

  static const Set<String> _translationSetupErrors = <String>{
    'OCR_NOT_CONFIGURED',
    'OCR_UNSUPPORTED_PLATFORM',
    'TRANSLATOR_NOT_CONFIGURED',
    'API_CONFIGURATION_REQUIRED',
    'HOST_TRANSLATION_NOT_READY',
    'ENGINE_NOT_READY',
    'TRANSLATION_UNAVAILABLE',
    'TRANSLATION_NOT_INSTALLED',
    'UNSUPPORTED_COMBINATION',
  };

  Future<Map<int, ContinuousPageOutcome>> _translateContinuousPages(
    List<int> pages,
  ) async {
    final BuildContext? context = Get.context;
    if (isClosed || context == null) {
      return <int, ContinuousPageOutcome>{
        for (final int page in pages) page: ContinuousPageOutcome.cancelled,
      };
    }
    final int generation = imageTranslationService.beginBatch(pages.length);
    try {
      if (pages.length > 1) {
        await _translatePagesWithContext(
          pages,
          context,
          imageTranslationSetting.contextBatchSize.value,
          generation,
        );
      } else {
        await _translatePagesIndividually(pages, context, generation);
      }
    } finally {
      imageTranslationService.endBatch(generation);
    }
    return <int, ContinuousPageOutcome>{
      for (final int page in pages) page: _continuousOutcome(page),
    };
  }

  ContinuousPageOutcome _continuousOutcome(int index) {
    final ImageTranslationResult result = imageTranslationService.resultFor(
      state.imageTranslationRequests[index]?.cacheKey ?? _batchPageKey(index),
    );
    if (result.needsConfiguration ||
        _translationSetupErrors.contains(result.errorMessage)) {
      return ContinuousPageOutcome.setupRequired;
    }
    return switch (result.status) {
      ImageTranslationStatus.success ||
      ImageTranslationStatus.noText =>
        ContinuousPageOutcome.done,
      ImageTranslationStatus.canceled => ContinuousPageOutcome.cancelled,
      ImageTranslationStatus.downloadError => ContinuousPageOutcome.retry,
      _ => ContinuousPageOutcome.failed,
    };
  }

  void _cancelInpaintingTasks() {
    for (final ImageTranslationRequest request
        in state.imageTranslationRequests.values) {
      imageInpaintingService.cancel(request.cacheKey);
    }
  }

  String getSuperResolutionProgress() {
    int gid = state.readPageInfo.gid!;
    SuperResolutionType type = state.readPageInfo.mode == ReadMode.downloaded
        ? SuperResolutionType.gallery
        : SuperResolutionType.archive;
    SuperResolutionInfo? superResolutionInfo = superResolutionService.get(
      gid,
      type,
    );

    if (superResolutionInfo == null) {
      return '';
    }

    return '(${superResolutionInfo.imageStatuses.where((status) => status == SuperResolutionStatus.success).length}/${superResolutionInfo.imageStatuses.length})';
  }

  void toggleDisplayFirstPageAlone() {
    log.info('toggleDisplayFirstPageAlone->${!state.displayFirstPageAlone}');
    state.displayFirstPageAlone = !state.displayFirstPageAlone;

    layoutLogic.toggleDisplayFirstPageAlone();
    updateSafely([topMenuId, bottomMenuId]);
  }

  List<ItemPosition> getCurrentVisibleThumbnails() {
    return filterAndSortItems(
      state.thumbnailPositionsListener.itemPositions.value,
    );
  }

  /// for some reason like slow loading of some image, [ItemPositions] may be not in index order, and even some of
  /// them are not in viewport
  List<ItemPosition> filterAndSortItems(Iterable<ItemPosition> positions) {
    positions = positions
        .where(
          (item) => !(item.itemTrailingEdge < 0 || item.itemLeadingEdge > 1),
        )
        .toList();
    (positions as List<ItemPosition>).sort((a, b) => a.index - b.index);
    return positions;
  }

  /// Tracks the last read index actually written, so the periodic flush and
  /// the per-page-boundary flush only touch the storage when progress moved.
  int _lastFlushedProgressIndex = -1;

  bool get canSwitchGallery =>
      readSetting.enableAutoSwitchGallery.isTrue &&
      state.readPageInfo.adjacentGalleryFinder != null &&
      switchGalleryHandler != null;

  /// User tries to turn to the page before the first one or after the last one, e.g. by tapping, keys or mouse wheel.
  ///
  /// The first try only shows which gallery is the previous or next one, and trying again switches to it, so that users won't leave
  /// current gallery by accident.
  void handleTurnPageBeyondBoundary(bool next) {
    if (!canSwitchGallery || _isLoadingAdjacentGallery || isSwitchingGallery) {
      return;
    }

    /// Mouse wheel and long pressed keys trigger this continuously, only a try after a pause is regarded as a confirmation
    DateTime now = DateTime.now();
    bool isNewTry = _lastTurnPageBeyondBoundaryTime == null ||
        now.difference(_lastTurnPageBeyondBoundaryTime!) >
            const Duration(milliseconds: 400);
    _lastTurnPageBeyondBoundaryTime = now;

    SwitchGalleryHint? hint = state.switchGalleryHint;
    if (hint != null && hint.next == next) {
      if (isNewTry && hint.gallery != null) {
        _switchGallery(hint.gallery!);
      } else {
        _hideSwitchGalleryHintLater();
      }
      return;
    }

    state.switchGalleryHint = SwitchGalleryHint(
        next: next,
        gallery: state.readPageInfo.adjacentGalleryFinder!.call(next));
    updateSafely([switchGalleryHintId]);
    _hideSwitchGalleryHintLater();
  }

  /// Dragging beyond the first or last page works the same as [handleTurnPageBeyondBoundary]
  void handleScrollNotification(ScrollNotification notification) {
    if (!canSwitchGallery) {
      return;
    }

    /// ignore scrollables in the other axis, e.g. the one of a single image in fit width mode
    Axis axis = effectiveReadDirection == ReadDirection.top2bottomList
        ? Axis.vertical
        : Axis.horizontal;
    if (notification.metrics.axis != axis) {
      return;
    }

    if (notification is ScrollStartNotification) {
      _dragOverscroll = 0;
    } else if (notification is OverscrollNotification &&
        notification.dragDetails != null) {
      _dragOverscroll += notification.overscroll;
    } else if (notification is ScrollEndNotification) {
      double dragOverscroll = _dragOverscroll;
      _dragOverscroll = 0;
      if (dragOverscroll.abs() >= 40) {
        handleTurnPageBeyondBoundary(dragOverscroll > 0);
      }
    }
  }

  void hideSwitchGalleryHint() {
    _switchGalleryHintTimer?.cancel();
    if (state.switchGalleryHint != null) {
      state.switchGalleryHint = null;
      updateSafely([switchGalleryHintId]);
    }
  }

  void _hideSwitchGalleryHintLater() {
    _switchGalleryHintTimer?.cancel();
    _switchGalleryHintTimer =
        Timer(const Duration(seconds: 4), hideSwitchGalleryHint);
  }

  Future<void> _switchGallery(AdjacentGallery gallery) async {
    _isLoadingAdjacentGallery = true;

    ReadPageInfo? readPageInfo;
    try {
      readPageInfo = await gallery.loadReadPageInfo();
    } catch (e, s) {
      log.error('Load adjacent gallery failed: ${gallery.title}', e, s);
    }

    _isLoadingAdjacentGallery = false;

    /// read page is closed while loading
    if (isClosed) {
      return;
    }

    if (readPageInfo == null || readPageInfo.pageCount <= 0) {
      hideSwitchGalleryHint();
      toast('switchGalleryFailed'.tr);
      return;
    }

    log.info(
        'Switch gallery in read page: ${state.readPageInfo.galleryTitle} -> ${readPageInfo.galleryTitle}');

    if (state.autoMode) {
      closeAutoMode();
    }
    isSwitchingGallery = true;
    switchGalleryHandler!.call(readPageInfo);
  }

  void recordReadProgress(int index) {
    /// Only react when the visible page boundary changed; the listener can
    /// fire every scroll frame with the same index.
    if (state.readPageInfo.currentImageIndex == index) {
      return;
    }

    /// left the first or last page
    if (state.switchGalleryHint != null &&
        index != state.readPageInfo.currentImageIndex) {
      hideSwitchGalleryHint();
    }

    state.readPageInfo.currentImageIndex = index;
    _voicePageTurn.onPageChanged(index);
    continuousTranslation.onPageChanged();
    _lanThumbnailFiller?.focus(index);

    /// The thumbnail strip is only on screen while the menu is open; skip its
    /// rebuild when the menu is closed.
    if (state.isMenuOpen) {
      update([sliderId, pageNoId, thumbnailNoId]);
    } else {
      update([sliderId, pageNoId]);
    }

    /// The index changed, so this is a page boundary: persist the progress now
    /// instead of waiting for the periodic 5s flush.
    unawaited(_flushReadProgress());
  }

  void _refreshCurrentTimeAndBatteryLevel() {
    if (readSetting.showStatusInfo.isFalse) {
      return;
    }
    if (!GetPlatform.isDesktop) {
      state.battery.batteryLevel.then((value) {
        state.batteryLevel = value;
        update([batteryId]);
      });
    }
    update([currentTimeId]);
  }

  /// Start or stop the per-second status info timer depending on whether the
  /// status info (current time / battery level) is shown in the read menu.
  void _syncStatusInfoTimer() {
    refreshCurrentTimeAndBatteryLevelTimer.cancel();
    if (readSetting.showStatusInfo.isFalse) {
      return;
    }
    refreshCurrentTimeAndBatteryLevelTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => _refreshCurrentTimeAndBatteryLevel(),
    );
  }

  Future<void> _flushReadProgress() async {
    final int index = state.readPageInfo.currentImageIndex;
    if (index == _lastFlushedProgressIndex) {
      return;
    }
    _lastFlushedProgressIndex = index;
    readProgressService.updateReadProgress(
      state.readPageInfo.readProgressRecordStorageKey,
      index,
    );
  }

  void clearImageContainerSized() {
    state.imageContainerSizes = List.generate(
      state.readPageInfo.pageCount,
      (_) => null,
    );
  }

  Future<void> openReadSetting(BuildContext context) async {
    if (ThemeConfig.isApple) {
      await showReaderQuickSettingsSheet(context, this);
      return;
    }
    await openFullReadSetting(context);
  }

  Future<void> openFullReadSetting(BuildContext context) async {
    if (styleSetting.isInDesktopLayout || styleSetting.isInTabletLayout) {
      await _showReadSettingDrawer(context);
    } else {
      await _pushReadSettingPage();
    }
  }

  Future<void> toggleTranslationFloatingBall() async {
    await readSetting.saveEnableTranslationFloatingBall(
      !readSetting.enableTranslationFloatingBall.value,
    );
    updateSafely([translationMenuId, readerFloatingBallId]);
  }

  Future<void> toggleVoiceFloatingBall() async {
    await fishAudioSetting.saveEnableVoiceFloatingBall(
      !fishAudioSetting.enableVoiceFloatingBall.value,
    );
  }

  Future<void> toggleSpeakCurrentPage(
    BuildContext context, {
    bool forceRegenerate = false,
  }) async {
    _voicePageTurn.cancelPending();
    if (fishAudioSpeechService.isBusy && !forceRegenerate) {
      await fishAudioSpeechService.stop();
      return;
    }
    await _speakPage(
      state.readPageInfo.currentImageIndex,
      context,
      forceRegenerate: forceRegenerate,
    );
  }

  Future<void> _speakPage(
    int pageIndex,
    BuildContext context, {
    bool forceRegenerate = false,
  }) async {
    final bool isMobile = GetPlatform.isAndroid || GetPlatform.isIOS;
    if (isMobile && !lanDeviceTrustService.hasConnectedDevice) {
      toast('fishAudioMobileHostRequired'.tr);
      return;
    }
    final readPageInfo = state.readPageInfo;
    bool isStillOnPage() =>
        !isClosed &&
        identical(state.readPageInfo, readPageInfo) &&
        readPageInfo.currentImageIndex == pageIndex;

    String text = _voiceTextFor(pageIndex);
    if (text.isEmpty) {
      final FishAudioCancelToken token =
          fishAudioSpeechService.beginPreparing(pageIndex);
      try {
        text = await token.guard(
          _recognizeVoiceText(pageIndex, context, token),
        );
      } on FishAudioCancelledException {
        return;
      } catch (e, stack) {
        log.warning('Text recognition for speech failed on page $pageIndex: $e');
        log.trace(stack);
      }
      if (token.isCancelled) {
        return;
      }
      // speakText may return early (e.g. only sound effects), so release the
      // busy state here.
      fishAudioSpeechService.finishPreparing(token);
      if (text.isEmpty) {
        if (isStillOnPage()) {
          toast('readerVoiceNoText'.tr);
        }
        return;
      }
    }
    if (!isStillOnPage()) {
      return;
    }
    await fishAudioSpeechService.speakText(
      pageIndex: pageIndex,
      text: text,
      forceRegenerate: forceRegenerate,
      nextPageText: () =>
          isStillOnPage() ? _voiceTextFor(pageIndex + 1) : null,
    );
  }

  /// Text already known for a page of this gallery. Only the page's own
  /// request key is used: the `batch-page:N` fallback key is shared between
  /// galleries and may hold another gallery's result.
  String _voiceTextFor(int pageIndex) {
    final ImageTranslationRequest? request =
        state.imageTranslationRequests[pageIndex];
    if (request == null) {
      return '';
    }
    return fishAudioPageText(
      imageTranslationService.resultFor(request.cacheKey),
      fishAudioSetting.textSource.value,
    );
  }

  /// Runs the reader's recognition (and, unless reading the original,
  /// translation) flow for one page and returns the text to speak.
  Future<String> _recognizeVoiceText(
    int pageIndex,
    BuildContext context,
    FishAudioCancelToken token,
  ) async {
    bool isAbandoned() =>
        token.isCancelled ||
        isClosed ||
        state.readPageInfo.currentImageIndex != pageIndex;

    // A freshly turned page may not have its image parsed yet.
    for (int i = 0; i < 50 && state.images[pageIndex] == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (isAbandoned()) {
        return '';
      }
    }

    // A batch owns the shared OCR/translation task slots; only wait for it.
    if (!imageTranslationService.isBatchTranslating) {
      imageTranslationService.resetCancelFlag();
      final RecognizedImage? recognized =
          await layoutLogic.recognizeImage(pageIndex, context);
      if (recognized != null) {
        final bool originalOnly = fishAudioSetting.textSource.value ==
            FishAudioTextSource.ocrOriginal;
        if (originalOnly || isAbandoned()) {
          // recognizeImage left the page waiting for a translation that will
          // not run; drop that state.
          imageTranslationService.removeResult(recognized.cacheKey);
          layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
          return originalOnly ? recognized.sourceText.trim() : '';
        }
        await layoutLogic.translateRecognizedImage(
          pageIndex,
          context,
          recognized,
        );
        final String text = _voiceTextFor(pageIndex);
        return text.isNotEmpty ? text : recognized.sourceText.trim();
      }
    }

    // Already recognized (cache), or another flow is working on this page.
    for (int i = 0; i < 300; i++) {
      final ImageTranslationRequest? request =
          state.imageTranslationRequests[pageIndex];
      if (request == null) {
        return '';
      }
      final ImageTranslationResult result =
          imageTranslationService.resultFor(request.cacheKey);
      final String text = _voiceTextFor(pageIndex);
      if (text.isNotEmpty || result.isTerminal) {
        return text;
      }
      if (result.status == ImageTranslationStatus.idle) {
        return '';
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
      if (isAbandoned()) {
        return '';
      }
    }
    return '';
  }

  Future<void> openFishAudioVoiceConfig(BuildContext context) async {
    restoreImmersiveMode();
    if (styleSetting.isInDesktopLayout || styleSetting.isInTabletLayout) {
      await _showFishAudioVoiceDrawer(context);
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => const FractionallySizedBox(
          heightFactor: 0.92,
          child: ReaderVoiceConfigSheet(),
        ),
      );
    }
    applyCurrentImmersiveMode();
    state.focusNode.requestFocus();
  }

  Future<void> _showFishAudioVoiceDrawer(BuildContext context) async {
    final GlobalKey<NavigatorState> configNavigatorKey =
        GlobalKey<NavigatorState>();
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      builder: (dialogContext) {
        double width = MediaQuery.of(context).size.width * 0.55;
        if (width < 360) {
          width = 360;
        }
        if (width > 600) {
          width = 600;
        }
        final Widget content = Navigator(
          key: configNavigatorKey,
          initialRoute: '/',
          onGenerateRoute: (settings) {
            if (settings.name == '/') {
              return _buildDrawerRoute(
                settings: settings,
                useCupertino: preferenceSetting.enableSwipeBackGesture.isTrue,
                builder: (_) => ReaderVoiceConfigSheet(
                  onClose: () => Navigator.of(dialogContext).pop(),
                  onOpenAdvancedSettings: () =>
                      configNavigatorKey.currentState?.pushNamed('/advanced'),
                ),
              );
            }
            if (settings.name == '/advanced') {
              return _buildDrawerRoute(
                settings: settings,
                useCupertino: preferenceSetting.enableSwipeBackGesture.isTrue,
                builder: (_) => const SettingFishAudioPage(),
              );
            }
            return null;
          },
        );
        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            height: double.infinity,
            child: Material(
              elevation: 16,
              color: Colors.transparent,
              child: content,
            ),
          ),
        );
      },
    );
  }

  Future<void> openImageTranslationConfig(BuildContext context) async {
    final String configurationBefore = imageTranslationService.configurationKey;
    restoreImmersiveMode();
    if (styleSetting.isInDesktopLayout || styleSetting.isInTabletLayout) {
      await _showImageTranslationDrawer(context);
    } else {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        builder: (sheetContext) => const FractionallySizedBox(
          heightFactor: 0.92,
          child: ImageTranslationConfigSheet(),
        ),
      );
    }
    if (isClosed) {
      return;
    }
    if (_translationOn &&
        configurationBefore != imageTranslationService.configurationKey) {
      // Translate again with the new settings, starting at the current page.
      for (final ImageTranslationRequest request
          in state.imageTranslationRequests.values) {
        imageTranslationService.removeResult(request.cacheKey);
      }
    }
    continuousTranslation.retryFailed();
    applyCurrentImmersiveMode();
    state.focusNode.requestFocus();
  }

  Future<void> _showImageTranslationDrawer(BuildContext context) async {
    final GlobalKey<NavigatorState> configNavigatorKey =
        GlobalKey<NavigatorState>();
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      builder: (dialogContext) {
        double width = MediaQuery.of(context).size.width * 0.55;
        if (width < 360) {
          width = 360;
        }
        if (width > 600) {
          width = 600;
        }
        final Widget content = Navigator(
          key: configNavigatorKey,
          initialRoute: '/',
          onGenerateRoute: (settings) {
            if (settings.name == '/') {
              return _buildDrawerRoute(
                settings: settings,
                useCupertino: preferenceSetting.enableSwipeBackGesture.isTrue,
                builder: (_) => ImageTranslationConfigSheet(
                  onClose: () => Navigator.of(dialogContext).pop(),
                  onOpenAdvancedSettings: () =>
                      configNavigatorKey.currentState?.pushNamed(
                    '/advanced',
                  ),
                ),
              );
            }
            if (settings.name == '/advanced') {
              return _buildDrawerRoute(
                settings: settings,
                useCupertino: preferenceSetting.enableSwipeBackGesture.isTrue,
                builder: (_) => const SettingImageTranslationPage(),
              );
            }
            return null;
          },
        );
        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            height: double.infinity,
            child: Material(
              color: Theme.of(dialogContext).colorScheme.surface,
              elevation: 16,
              borderRadius: const BorderRadius.horizontal(
                left: Radius.circular(18),
              ),
              clipBehavior: Clip.antiAlias,
              child: content,
            ),
          ),
        );
      },
    );
  }

  Future<void> _translatePagesIndividually(
    List<int> order,
    BuildContext context,
    int generation,
  ) async {
    if (order.isEmpty) {
      return;
    }
    // Pipeline OCR(n+1) || LLM(n) || Repair(n-1) to eliminate idle gaps
    // between stages on desktop multi-page/continuous translation.
    Future<RecognizedImage?>? nextOcr = _safeRecognize(order[0], context);
    Future<void>? pendingRepair;
    try {
      for (int orderPosition = 0; orderPosition < order.length; orderPosition++) {
        final int index = order[orderPosition];
        if (imageTranslationService.isCancelRequested) {
          _cancelRemainingBatchPages(order, orderPosition, generation);
          break;
        }
        final RecognizedImage? recognized = await nextOcr!;
        nextOcr =
            (orderPosition + 1 < order.length &&
                    !imageTranslationService.isCancelRequested)
                ? _safeRecognize(order[orderPosition + 1], context)
                : null;
        if (imageTranslationService.isCancelRequested) {
          _cancelRemainingBatchPages(order, orderPosition, generation);
          break;
        }
        final ({Future<void>? repair}) result =
            await _translateRecognizedPageAndStartRepair(
              index,
              context,
              generation,
              recognized,
            );
        if (pendingRepair != null) {
          await pendingRepair;
        }
        pendingRepair = result.repair;
      }
    } finally {
      if (pendingRepair != null) {
        await pendingRepair;
      }
    }
  }

  /// Translates a single page through the plain per-page engine path (OCR then
  /// numbered-line translation). Shared by the individual batch flow and the
  /// fallback for pages the context pipeline failed.
  Future<void> _translatePageIndividually(
    int index,
    BuildContext context,
    int generation,
  ) async {
    final RecognizedImage? recognized = await _safeRecognize(index, context);
    final ({Future<void>? repair}) result =
        await _translateRecognizedPageAndStartRepair(
          index,
          context,
          generation,
          recognized,
        );
    if (result.repair != null) {
      await result.repair;
    }
  }

  Future<({Future<void>? repair})> _translateRecognizedPageAndStartRepair(
    int index,
    BuildContext context,
    int generation,
    RecognizedImage? recognized,
  ) async {
    final ImageTranslationRequest? request =
        state.imageTranslationRequests[index];
    final String cacheKey = request?.cacheKey ?? _batchPageKey(index);
    Future<void>? repairFuture;
    if (recognized != null) {
      try {
        await layoutLogic.translateRecognizedImage(index, context, recognized);
        repairFuture = layoutLogic.repairTranslatedImage(index);
      } catch (e, stack) {
        log.warning('Image translation failed for page $index: $e');
        log.trace(stack);
        imageTranslationService.markOcrError(
          cacheKey,
          'TRANSLATION_TASK_FAILED',
        );
      }
    } else {
      final ImageTranslationResult result = imageTranslationService.resultFor(
        cacheKey,
      );
      if (result.status == ImageTranslationStatus.success) {
        repairFuture = layoutLogic.repairTranslatedImage(index);
      }
      if (!result.isTerminal) {
        imageTranslationService.markOcrError(
          cacheKey,
          'TRANSLATION_TASK_FAILED',
        );
      }
    }
    imageTranslationService.recordBatchResult(cacheKey, generation: generation);
    return (repair: repairFuture);
  }

  Future<({List<ContextTranslationPage> pages, int processedCount})>
  _recognizeBatchPages(
    List<int> indices,
    BuildContext context,
    int generation,
  ) async {
    final List<ContextTranslationPage> pages = <ContextTranslationPage>[];
    int processedCount = 0;
    for (final int index in indices) {
      if (imageTranslationService.isCancelRequested) {
        break;
      }
      final RecognizedImage? recognized = await _safeRecognize(index, context);
      final ImageTranslationRequest? request =
          state.imageTranslationRequests[index];
      final String cacheKey = request?.cacheKey ?? _batchPageKey(index);
      if (recognized == null || request == null) {
        final ImageTranslationResult result =
            imageTranslationService.resultFor(cacheKey);
        if (!result.isTerminal) {
          imageTranslationService.markOcrError(
            cacheKey,
            'TRANSLATION_TASK_FAILED',
          );
        }
        imageTranslationService.recordBatchResult(
          cacheKey,
          generation: generation,
        );
        processedCount++;
        continue;
      }
      pages.add(
        ContextTranslationPage.fromRecognizedImage(
          pageId: 'page-$index',
          request: request,
          recognized: recognized,
        ),
      );
      processedCount++;
    }
    return (pages: pages, processedCount: processedCount);
  }

  Future<void> _translatePagesWithContext(
    List<int> order,
    BuildContext context,
    ContextBatchSize contextSize,
    int generation,
  ) async {
    final List<List<int>> batches = ContextTranslationBatch.partition(
      order,
      contextSize,
    );
    if (batches.isEmpty) {
      return;
    }
    int processed = 0;
    Future<({List<ContextTranslationPage> pages, int processedCount})>?
    nextBatchOcr = _recognizeBatchPages(batches[0], context, generation);
    Future<void>? pendingRepair;
    try {
      for (int batchIndex = 0; batchIndex < batches.length; batchIndex++) {
        if (imageTranslationService.isCancelRequested) {
          _cancelRemainingBatchPages(order, processed, generation);
          return;
        }
        final ({List<ContextTranslationPage> pages, int processedCount})
        recognizedBatch = await nextBatchOcr!;
        processed += recognizedBatch.processedCount;
        if (imageTranslationService.isCancelRequested) {
          _cancelRemainingBatchPages(order, processed, generation);
          return;
        }
        // Prefetch the next batch's OCR while the current batch runs LLM.
        nextBatchOcr =
            (batchIndex + 1 < batches.length &&
                    !imageTranslationService.isCancelRequested)
                ? _recognizeBatchPages(
                  batches[batchIndex + 1],
                  context,
                  generation,
                )
                : null;
        final List<ContextTranslationPage> pages = recognizedBatch.pages;
        if (pages.isEmpty) {
          continue;
        }
        final String modelVersion =
            switch (imageTranslationSetting.translatorEngine.value) {
          ImageTranslationEngine.api =>
            imageTranslationSetting.translatorModel.value,
          ImageTranslationEngine.localGguf =>
            imageTranslationSetting.localModelId.value,
          ImageTranslationEngine.appleOnDevice => 'apple-on-device',
        };
        final ContextTranslationBatchOutcome outcome =
            await _contextTranslationService.translateBatch(
          ContextTranslationBatch(
            pages: pages,
            batchSize: contextSize,
            modelVersion: modelVersion,
            // Context prompt v2 is paired with the bubble-aware single-page
            // contract; do not hydrate pages generated by the old line prompt.
            promptVersion: 2,
            targetLanguage: imageTranslationSetting.targetLanguage.value,
            ocrConfiguration: <String, dynamic>{
              'engine': imageTranslationSetting.ocrEngine.value.name,
              'onnxModel': imageTranslationSetting.onnxModelId.value,
              'appleLanguage':
                  imageTranslationSetting.appleLiveTextLanguage.value,
            },
            configuration: <String, dynamic>{
              'provider': imageTranslationSetting.translatorProvider.value.name,
              'thinking': imageTranslationSetting.enableThinking.value,
              'mergeTextBlocks': imageTranslationSetting.autoMergeText.value,
            },
          ),
          batchGeneration: generation,
        );
        if (pendingRepair != null) {
          await pendingRepair;
        }
        final List<int> repairIndices = <int>[
          for (final ContextTranslationPage page in pages)
            if (int.tryParse(page.pageId.substring('page-'.length)) != null)
              int.parse(page.pageId.substring('page-'.length)),
        ];
        pendingRepair = Future<void>(() async {
          for (final int index in repairIndices) {
            await layoutLogic.repairTranslatedImage(index);
          }
        });
        // A page the context pipeline failed (engine error, truncated structured
        // response, or line-ID mismatch) falls back to the per-page flow, which
        // only needs the plain numbered-line format. A multi-page context batch
        // must not fail every page just because the model cannot follow the
        // structured-ID contract.
        for (final ContextTranslationPageOutcome pageOutcome in outcome.pages) {
          if (pageOutcome.status == ContextTranslationPageStatus.success ||
              pageOutcome.status == ContextTranslationPageStatus.cached ||
              pageOutcome.status == ContextTranslationPageStatus.canceled) {
            continue;
          }
          final int? index = int.tryParse(
            pageOutcome.pageId.substring('page-'.length),
          );
          if (index == null) {
            continue;
          }
          if (imageTranslationService.isCancelRequested) {
            _cancelRemainingBatchPages(order, processed, generation);
            return;
          }
          await _translatePageIndividually(index, context, generation);
        }
        layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
      }
    } finally {
      if (pendingRepair != null) {
        await pendingRepair;
      }
    }
  }

  String _batchPageKey(int index) => 'batch-page:$index';

  void _cancelRemainingBatchPages(
    List<int> order,
    int fromPosition,
    int generation,
  ) {
    if (!imageTranslationService.isCurrentBatch(generation)) {
      return;
    }
    for (int position = fromPosition; position < order.length; position++) {
      final int index = order[position];
      final String cacheKey = state.imageTranslationRequests[index]?.cacheKey ??
          _batchPageKey(index);
      imageTranslationService.markCanceled(cacheKey);
      imageTranslationService.recordBatchResult(
        cacheKey,
        generation: generation,
      );
    }
  }

  /// Runs a page's OCR stage. Any exception is converted into a terminal
  /// observable status so the batch never counts an OCR exception as success.
  Future<RecognizedImage?> _safeRecognize(
    int index,
    BuildContext context,
  ) async {
    try {
      return await layoutLogic.recognizeImage(index, context);
    } catch (e, stack) {
      log.warning('Image translation OCR failed for page $index: $e');
      log.trace(stack);
      final String cacheKey = state.imageTranslationRequests[index]?.cacheKey ??
          _batchPageKey(index);
      imageTranslationService.markOcrError(cacheKey, 'OCR_FAILED');
      return null;
    }
  }

  /// Toggles whether the inline translation overlay is drawn on the images.
  void toggleImageTranslationOverlay() {
    state.showImageTranslationOverlay = !state.showImageTranslationOverlay;
    updateSafely([translationMenuId]);
    layoutLogic.updateSafely([BaseLayoutLogic.pageId]);
  }

  /// Re-runs recognition and translation for the current page, bypassing the
  /// persistent translation cache.
  Future<void> retranslateCurrentImage(BuildContext context) async {
    await layoutLogic.translateImage(
      state.readPageInfo.currentImageIndex,
      context,
      force: true,
    );
  }

  Future<void> _pushReadSettingPage() async {
    restoreImmersiveMode();
    toRoute(Routes.settingRead, id: fullScreen)?.then((_) {
      applyCurrentImmersiveMode();
      state.focusNode.requestFocus();
    });
  }

  /// The drawer covers only part of read page, so keep immersive mode. Otherwise system bars show up during its animation,
  /// and the drawer and read page jitter because the safe area changes. Toggling immersive mode inside it still applies at once.
  Future<void> _showReadSettingDrawer(BuildContext context) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      barrierColor: Colors.black.withValues(alpha: 0.4),
      builder: (context) {
        double width = MediaQuery.of(context).size.width * 0.55;
        if (width < 360) {
          width = 360;
        }
        if (width > 600) {
          width = 600;
        }
        return Align(
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width,
            child: Builder(
              builder: (context) {
                final Widget content = Navigator(
                  key: const Key('readPageLogic'),
                  initialRoute: '/',
                  onGenerateRoute: (settings) {
                    final bool useCupertino =
                        preferenceSetting.enableSwipeBackGesture.isTrue;
                    if (settings.name == '/') {
                      return _buildDrawerRoute(
                        builder: (_) => SettingReadPage(),
                        settings: settings,
                        useCupertino: useCupertino,
                      );
                    }
                    if (settings.name == '/keyboard_shortcuts') {
                      return _buildDrawerRoute(
                        builder: (_) => const SettingKeyboardShortcutsPage(),
                        settings: settings,
                        useCupertino: useCupertino,
                      );
                    }
                    if (settings.name == '/tap_zone_style') {
                      return _buildDrawerRoute(
                          builder: (_) => const SettingTapZonePage(),
                          settings: settings,
                          useCupertino: useCupertino);
                    }
                    return null;
                  },
                );

                if (ThemeConfig.isApple) {
                  final ColorScheme colorScheme = Theme.of(context).colorScheme;
                  return DecoratedBox(
                    decoration: BoxDecoration(
                      color: colorScheme.surface,
                      borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(18),
                      ),
                      border: Border.all(
                        color: colorScheme.outline.withValues(alpha: 0.4),
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.18),
                          blurRadius: 24,
                          offset: const Offset(-4, 0),
                        ),
                      ],
                    ),
                    child: ClipRRect(
                      borderRadius: const BorderRadius.horizontal(
                        left: Radius.circular(18),
                      ),
                      child: content,
                    ),
                  );
                }

                return Material(elevation: 16, child: content);
              },
            ),
          ),
        );
      },
    );

    state.focusNode.requestFocus();
  }

  Route _buildDrawerRoute({
    required Widget Function(BuildContext) builder,
    required RouteSettings settings,
    required bool useCupertino,
  }) {
    if (useCupertino) {
      return PageRouteBuilder(
        pageBuilder: (context, __, ___) => builder(context),
        transitionsBuilder: (_, animation, __, child) => SlideTransition(
          position: Tween<Offset>(
            begin: const Offset(1, 0),
            end: Offset.zero,
          ).animate(
            CurvedAnimation(parent: animation, curve: Curves.easeInOut),
          ),
          child: child,
        ),
        settings: settings,
      );
    }
    return PageRouteBuilder(
      pageBuilder: (context, __, ___) => builder(context),
      transitionsBuilder: (_, animation, __, child) =>
          FadeTransition(opacity: animation, child: child),
      settings: settings,
    );
  }
}

class _SessionParseCache {
  final List<GalleryThumbnail?> thumbnails;
  final List<GalleryImage?> images;
  final int thumbnailsCountPerPage;

  _SessionParseCache({
    required this.thumbnails,
    required this.images,
    required this.thumbnailsCountPerPage,
  });
}
