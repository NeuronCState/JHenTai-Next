import 'dart:convert';
import 'dart:ui';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/tap_zone_config.dart';
import 'package:jhentai/src/service/log.dart';

import '../service/jh_service.dart';

ReadSetting readSetting = ReadSetting();

class ReadSetting
    with JHLifeCircleBeanWithConfigStorage
    implements JHLifeCircleBean {
  RxBool enableImmersiveMode = true.obs;
  RxBool keepScreenAwakeWhenReading = true.obs;
  RxBool enableCustomReadBrightness = false.obs;
  RxInt customBrightness = 50.obs;
  RxInt imageSpace = 6.obs;
  RxBool showThumbnails = true.obs;
  RxBool showScrollBar = true.obs;
  RxBool showStatusInfo = true.obs;
  RxBool enableTranslationFloatingBall = true.obs;
  RxBool enableBookmarkFloatingBall = false.obs;
  RxBool enableSuperResolutionFloatingBall = false.obs;
  RxBool enableSmartAutoSpread = false.obs;
  RxBool enableAdaptive3DLUT = false.obs;
  RxBool enableHDRTVNet = false.obs;
  RxBool enablePageTurnByVolumeKeys = (GetPlatform.isIOS ? false : true).obs;
  RxBool enablePageTurnAnime = true.obs;
  final RxBool enableSwipePageTurnAnimation = true.obs;
  final Rx<ReaderBackground> readerBackground = ReaderBackground.black.obs;
  final RxDouble doubleTapZoomScale = 2.5.obs;
  bool get followSwipe =>
      enablePageTurnAnime.value || enableSwipePageTurnAnimation.value;
  double get readerMaxZoom =>
      enableDoubleTapToScaleUp.value ? doubleTapZoomScale.value : 2.5;
  RxBool enableDoubleTapToScaleUp = false.obs;
  RxBool enableTapDragToScaleUp = false.obs;
  RxBool enableBottomMenu = false.obs;
  RxBool enableAutoSwitchGallery = false.obs;
  Rx<DeviceDirection> deviceDirection = DeviceDirection.followSystem.obs;
  Rx<ReadDirection> readDirection = GetPlatform.isMobile
      ? ReadDirection.top2bottomList.obs
      : ReadDirection.left2rightList.obs;
  RxBool enableOrientationSpecificReadDirection = false.obs;
  Rx<ReadDirection> portraitReadDirection = GetPlatform.isMobile
      ? ReadDirection.top2bottomList.obs
      : ReadDirection.left2rightList.obs;
  Rx<ReadDirection> landscapeReadDirection = ReadDirection.left2rightList.obs;
  RxBool notchOptimization = false.obs;
  RxInt imageRegionWidthRatio = 100.obs;
  RxInt portraitImageRegionWidthRatio = 100.obs;
  RxInt landscapeImageRegionWidthRatio = 100.obs;
  RxnString tapZoneConfigJson = RxnString();
  RxBool useThirdPartyViewer = false.obs;
  RxnString thirdPartyViewerPath = RxnString();
  RxDouble autoModeInterval = 2.0.obs;
  Rx<AutoModeStyle> autoModeStyle = AutoModeStyle.turnPage.obs;
  Rx<TurnPageMode> turnPageMode = TurnPageMode.adaptive.obs;

  /// Online preloads default to 2 screens/pages ahead: enough for fast
  /// flipping, but still conservative because E-Hentai rate-limits page
  /// requests. The request *rate* stays bounded by the read page's executor
  /// (10 image-page parses/sec); the preload distance only decides how far
  /// ahead the queue is filled, not how fast requests are issued.
  RxInt preloadDistance = 2.obs;
  RxInt preloadDistanceLocal = GetPlatform.isIOS ? 3.obs : 8.obs;
  RxInt preloadPageCount = 2.obs;
  RxInt preloadPageCountLocal = 3.obs;
  Rx<FailedImageRetryScope> failedImageRetryScope =
      FailedImageRetryScope.retryCurrentPageAndAfter.obs;

  /// Automatically retry an online image when its loading progress stalls.
  RxBool enableImageTimeoutRetry = true.obs;
  RxInt imageTimeoutRetryCount = 1.obs;
  RxInt imageTimeoutRetryInterval = 2000.obs;
  RxBool displayFirstPageAlone = true.obs;
  RxBool portraitDisplayFirstPageAlone = true.obs;
  RxBool landscapeDisplayFirstPageAlone = true.obs;
  static bool _isWideInitialView() {
    if (GetPlatform.isDesktop) {
      return true;
    }
    final FlutterView? view = PlatformDispatcher.instance.views.firstOrNull;
    if (view == null || view.devicePixelRatio <= 0) {
      return false;
    }
    return view.physicalSize.width / view.devicePixelRatio >= 600;
  }

  RxBool enableMaxImageKilobyte = _isWideInitialView() ? false.obs : true.obs;
  RxInt maxImageKilobyte = (1024 * 5).obs;
  RxBool autoDetectWebtoon = false.obs;

  static const List<ReadDirection> selectableReadDirections = <ReadDirection>[
    ReadDirection.top2bottomList,
    ReadDirection.left2rightSinglePage,
    ReadDirection.left2rightSinglePageFitWidth,
    ReadDirection.left2rightList,
    ReadDirection.right2leftSinglePage,
    ReadDirection.right2leftSinglePageFitWidth,
    ReadDirection.right2leftList,
  ];

  static ReadDirection normalizeReadDirection(ReadDirection d) => switch (d) {
    ReadDirection.left2rightDoubleColumn => ReadDirection.left2rightSinglePage,
    ReadDirection.right2leftDoubleColumn => ReadDirection.right2leftSinglePage,
    _ => d,
  };

  static bool isListDirection(ReadDirection d) =>
      d == ReadDirection.top2bottomList ||
      d == ReadDirection.left2rightList ||
      d == ReadDirection.right2leftList;

  static bool isDoubleColumnDirection(ReadDirection d) =>
      d == ReadDirection.left2rightDoubleColumn ||
      d == ReadDirection.right2leftDoubleColumn;

  static bool isSinglePageDirection(ReadDirection d) =>
      d == ReadDirection.left2rightSinglePage ||
      d == ReadDirection.right2leftSinglePage ||
      d == ReadDirection.left2rightSinglePageFitWidth ||
      d == ReadDirection.right2leftSinglePageFitWidth;

  static bool isFitWidthDirection(ReadDirection d) =>
      d == ReadDirection.left2rightSinglePageFitWidth ||
      d == ReadDirection.right2leftSinglePageFitWidth;

  static bool isRight2LeftDirection(ReadDirection d) =>
      d == ReadDirection.right2leftSinglePage ||
      d == ReadDirection.right2leftSinglePageFitWidth ||
      d == ReadDirection.right2leftDoubleColumn ||
      d == ReadDirection.right2leftList;

  bool get isInListReadDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isListDirection(portraitReadDirection.value) ||
          isListDirection(landscapeReadDirection.value);
    }
    return isListDirection(readDirection.value);
  }

  bool get isEveryInListReadDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isListDirection(portraitReadDirection.value) &&
          isListDirection(landscapeReadDirection.value);
    }
    return isListDirection(readDirection.value);
  }

  bool get isInSinglePageReadDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isSinglePageDirection(portraitReadDirection.value) ||
          isSinglePageDirection(landscapeReadDirection.value);
    }
    return isSinglePageDirection(readDirection.value);
  }

  bool get isInFitWidthReadDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isFitWidthDirection(portraitReadDirection.value) ||
          isFitWidthDirection(landscapeReadDirection.value);
    }
    return isFitWidthDirection(readDirection.value);
  }

  bool get isInDoubleColumnReadDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isDoubleColumnDirection(portraitReadDirection.value) ||
          isDoubleColumnDirection(landscapeReadDirection.value);
    }
    return isDoubleColumnDirection(readDirection.value);
  }

  bool get isInRight2LeftDirection {
    if (enableOrientationSpecificReadDirection.isTrue && GetPlatform.isMobile) {
      return isRight2LeftDirection(portraitReadDirection.value) ||
          isRight2LeftDirection(landscapeReadDirection.value);
    }
    return isRight2LeftDirection(readDirection.value);
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.readSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);
    enableSwipePageTurnAnimation.value =
        map['enableSwipePageTurnAnimation'] as bool? ?? true;
    final background = map['readerBackground'];
    readerBackground.value =
        ReaderBackground.values.firstWhereOrNull(
          (value) => value.name == background,
        ) ??
        ReaderBackground.black;
    final zoom = map['doubleTapZoomScale'];
    doubleTapZoomScale.value =
        zoom is num && zoom.isFinite ? zoom.toDouble().clamp(1.5, 5.0) : 2.5;

    enableImmersiveMode.value =
        map['enableImmersiveMode'] ?? enableImmersiveMode.value;
    keepScreenAwakeWhenReading.value =
        map['keepScreenAwakeWhenReading'] ?? keepScreenAwakeWhenReading.value;
    enableCustomReadBrightness.value =
        map['enableCustomReadBrightness'] ?? enableCustomReadBrightness.value;
    customBrightness.value = map['customBrightness'] ?? customBrightness.value;
    imageSpace.value = map['imageSpace'] ?? imageSpace.value;
    showThumbnails.value = map['showThumbnails'] ?? showThumbnails.value;
    showScrollBar.value = map['showScrollBar'] ?? showScrollBar.value;
    showStatusInfo.value = map['showStatusInfo'] ?? showStatusInfo.value;
    enableTranslationFloatingBall.value =
        map['enableTranslationFloatingBall'] ??
            enableTranslationFloatingBall.value;
    enableBookmarkFloatingBall.value =
        map['enableBookmarkFloatingBall'] ?? enableBookmarkFloatingBall.value;
    enableSuperResolutionFloatingBall.value =
        map['enableSuperResolutionFloatingBall'] ??
            enableSuperResolutionFloatingBall.value;
    enableSmartAutoSpread.value =
        map['enableSmartAutoSpread'] ?? enableSmartAutoSpread.value;
    enableAdaptive3DLUT.value =
        map['enableAdaptive3DLUT'] ?? enableAdaptive3DLUT.value;
    enableHDRTVNet.value = map['enableHDRTVNet'] ?? enableHDRTVNet.value;
    enablePageTurnByVolumeKeys.value =
        map['enablePageTurnByVolumeKeys'] ?? enablePageTurnByVolumeKeys.value;
    enablePageTurnAnime.value =
        map['enablePageTurnAnime'] ?? enablePageTurnAnime.value;
    enableDoubleTapToScaleUp.value =
        map['enableDoubleTapToScaleUp'] ?? enableDoubleTapToScaleUp.value;
    enableTapDragToScaleUp.value =
        map['enableTapDragToScaleUp'] ?? enableTapDragToScaleUp.value;
    enableBottomMenu.value = map['enableBottomMenu'] ?? enableBottomMenu.value;
    enableAutoSwitchGallery.value =
        map['enableAutoSwitchGallery'] ?? enableAutoSwitchGallery.value;
    autoModeInterval.value = map['autoModeInterval'] ?? autoModeInterval.value;
    autoModeStyle.value = _enumAt(
      AutoModeStyle.values,
      map['autoModeStyle'],
      autoModeStyle.value,
    );
    deviceDirection.value = _enumAt(
      DeviceDirection.values,
      map['deviceDirection'],
      deviceDirection.value,
    );
    readDirection.value = normalizeReadDirection(
      _enumAt(
        ReadDirection.values,
        map['readDirection'],
        readDirection.value,
      ),
    );
    notchOptimization.value =
        map['notchOptimization'] ?? notchOptimization.value;
    imageRegionWidthRatio.value =
        map['imageRegionWidthRatio'] ?? imageRegionWidthRatio.value;
    portraitImageRegionWidthRatio.value =
        map['portraitImageRegionWidthRatio'] ??
            map['imageRegionWidthRatio'] ??
            portraitImageRegionWidthRatio.value;
    landscapeImageRegionWidthRatio.value =
        map['landscapeImageRegionWidthRatio'] ??
            map['imageRegionWidthRatio'] ??
            landscapeImageRegionWidthRatio.value;
    tapZoneConfigJson.value =
        map['tapZoneConfig'] ?? _migrateLegacyTapZones(map).toJsonString();
    _cachedTapZoneConfig = null;
    useThirdPartyViewer.value =
        map['useThirdPartyViewer'] ?? useThirdPartyViewer.value;
    thirdPartyViewerPath.value =
        map.containsKey('thirdPartyViewerPath')
            ? map['thirdPartyViewerPath']
            : thirdPartyViewerPath.value;
    turnPageMode.value = _enumAt(
      TurnPageMode.values,
      map['turnPageMode'],
      turnPageMode.value,
    );
    preloadDistance.value = map['preloadDistance'] ?? preloadDistance.value;
    preloadDistanceLocal.value =
        map['preloadDistanceLocal'] ?? preloadDistanceLocal.value;
    preloadPageCount.value = map['preloadPageCount'] ?? preloadPageCount.value;
    preloadPageCountLocal.value =
        map['preloadPageCountLocal'] ?? preloadPageCountLocal.value;
    failedImageRetryScope.value = _enumAt(
      FailedImageRetryScope.values,
      map['failedImageRetryScope'],
      failedImageRetryScope.value,
    );
    enableImageTimeoutRetry.value =
        map['enableImageTimeoutRetry'] ?? enableImageTimeoutRetry.value;
    final int timeoutRetryCount =
        map['imageTimeoutRetryCount'] ?? imageTimeoutRetryCount.value;
    imageTimeoutRetryCount.value = timeoutRetryCount.clamp(1, 5).toInt();
    final int timeoutRetryInterval =
        map['imageTimeoutRetryInterval'] ?? imageTimeoutRetryInterval.value;
    imageTimeoutRetryInterval.value =
        const <int>[500, 1000, 1500, 2000].contains(timeoutRetryInterval)
            ? timeoutRetryInterval
            : imageTimeoutRetryInterval.value;
    displayFirstPageAlone.value =
        map['displayFirstPageAlone'] ?? displayFirstPageAlone.value;
    portraitDisplayFirstPageAlone.value =
        map['portraitDisplayFirstPageAlone'] ??
            map['displayFirstPageAlone'] ??
            portraitDisplayFirstPageAlone.value;
    landscapeDisplayFirstPageAlone.value =
        map['landscapeDisplayFirstPageAlone'] ??
            map['displayFirstPageAlone'] ??
            landscapeDisplayFirstPageAlone.value;
    enableMaxImageKilobyte.value =
        map['enableMaxImageKilobyte'] ?? enableMaxImageKilobyte.value;
    maxImageKilobyte.value = map['maxImageKilobyte'] ?? maxImageKilobyte.value;
    enableOrientationSpecificReadDirection.value =
        map['enableOrientationSpecificReadDirection'] ??
            enableOrientationSpecificReadDirection.value;
    autoDetectWebtoon.value =
        map['autoDetectWebtoon'] ?? autoDetectWebtoon.value;

    /// On first load, migrate existing readDirection to both portrait and landscape
    portraitReadDirection.value = normalizeReadDirection(
      _enumAt(
        ReadDirection.values,
        map['portraitReadDirection'] ?? map['readDirection'],
        portraitReadDirection.value,
      ),
    );
    landscapeReadDirection.value = normalizeReadDirection(
      _enumAt(
        ReadDirection.values,
        map['landscapeReadDirection'] ?? map['readDirection'],
        landscapeReadDirection.value,
      ),
    );
  }

  static T _enumAt<T extends Enum>(List<T> values, Object? raw, T fallback) {
    final int? idx = (raw as num?)?.toInt();
    if (idx != null && idx >= 0 && idx < values.length) {
      return values[idx];
    }
    return fallback;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'enableImmersiveMode': enableImmersiveMode.value,
      'keepScreenAwakeWhenReading': keepScreenAwakeWhenReading.value,
      'enableCustomReadBrightness': enableCustomReadBrightness.value,
      'customBrightness': customBrightness.value,
      'imageSpace': imageSpace.value,
      'showThumbnails': showThumbnails.value,
      'showScrollBar': showScrollBar.value,
      'showStatusInfo': showStatusInfo.value,
      'enableTranslationFloatingBall': enableTranslationFloatingBall.value,
      'enableBookmarkFloatingBall': enableBookmarkFloatingBall.value,
      'enableSuperResolutionFloatingBall':
          enableSuperResolutionFloatingBall.value,
      'enableSmartAutoSpread': enableSmartAutoSpread.value,
      'enableAdaptive3DLUT': enableAdaptive3DLUT.value,
      'enableHDRTVNet': enableHDRTVNet.value,
      'enablePageTurnByVolumeKeys': enablePageTurnByVolumeKeys.value,
      'enablePageTurnAnime': enablePageTurnAnime.value,
      'enableSwipePageTurnAnimation': enableSwipePageTurnAnimation.value,
      'readerBackground': readerBackground.value.name,
      'doubleTapZoomScale': doubleTapZoomScale.value,
      'enableDoubleTapToScaleUp': enableDoubleTapToScaleUp.value,
      'enableTapDragToScaleUp': enableTapDragToScaleUp.value,
      'enableBottomMenu': enableBottomMenu.value,
      'enableAutoSwitchGallery': enableAutoSwitchGallery.value,
      'autoModeInterval': autoModeInterval.value,
      'autoModeStyle': autoModeStyle.value.index,
      'deviceDirection': deviceDirection.value.index,
      'readDirection': readDirection.value.index,
      'notchOptimization': notchOptimization.value,
      'imageRegionWidthRatio': imageRegionWidthRatio.value,
      'portraitImageRegionWidthRatio': portraitImageRegionWidthRatio.value,
      'landscapeImageRegionWidthRatio': landscapeImageRegionWidthRatio.value,
      'tapZoneConfig': tapZoneConfigJson.value,
      'useThirdPartyViewer': useThirdPartyViewer.value,
      'thirdPartyViewerPath': thirdPartyViewerPath.value,
      'turnPageMode': turnPageMode.value.index,
      'preloadDistance': preloadDistance.value,
      'preloadDistanceLocal': preloadDistanceLocal.value,
      'preloadPageCount': preloadPageCount.value,
      'preloadPageCountLocal': preloadPageCountLocal.value,
      'failedImageRetryScope': failedImageRetryScope.value.index,
      'enableImageTimeoutRetry': enableImageTimeoutRetry.value,
      'imageTimeoutRetryCount': imageTimeoutRetryCount.value,
      'imageTimeoutRetryInterval': imageTimeoutRetryInterval.value,
      'displayFirstPageAlone': displayFirstPageAlone.value,
      'portraitDisplayFirstPageAlone': portraitDisplayFirstPageAlone.value,
      'landscapeDisplayFirstPageAlone': landscapeDisplayFirstPageAlone.value,
      'enableMaxImageKilobyte': enableMaxImageKilobyte.value,
      'maxImageKilobyte': maxImageKilobyte.value,
      'enableOrientationSpecificReadDirection':
          enableOrientationSpecificReadDirection.value,
      'autoDetectWebtoon': autoDetectWebtoon.value,
      'portraitReadDirection': portraitReadDirection.value.index,
      'landscapeReadDirection': landscapeReadDirection.value.index,
    });
  }

  @override
  Future<void> doInitBean() async {}

  @override
  void doAfterBeanReady() {}

  Future<void> saveEnableImmersiveMode(bool value) async {
    log.debug('saveEnableImmersiveMode:$value');
    enableImmersiveMode.value = value;
    await saveBeanConfig();
  }

  Future<void> saveKeepScreenAwakeWhenReading(bool value) async {
    log.debug('saveKeepScreenAwakeWhenReading:$value');
    keepScreenAwakeWhenReading.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableCustomReadBrightness(bool value) async {
    log.debug('saveEnableCustomReadBrightness:$value');
    enableCustomReadBrightness.value = value;
    await saveBeanConfig();
  }

  Future<void> saveCustomBrightness(int value) async {
    log.debug('saveCustomBrightness:$value');
    customBrightness.value = value;
    await saveBeanConfig();
  }

  Future<void> saveImageSpace(int value) async {
    log.debug('saveImageSpace:$value');
    imageSpace.value = value;
    await saveBeanConfig();
  }

  Future<void> saveShowThumbnails(bool value) async {
    log.debug('saveShowThumbnails:$value');
    showThumbnails.value = value;
    await saveBeanConfig();
  }

  Future<void> saveShowScrollBar(bool value) async {
    log.debug('saveShowScrollBar:$value');
    showScrollBar.value = value;
    await saveBeanConfig();
  }

  Future<void> saveShowStatusInfo(bool value) async {
    log.debug('saveShowStatusInfo:$value');
    showStatusInfo.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableBookmarkFloatingBall(bool value) async {
    log.debug('saveEnableBookmarkFloatingBall:$value');
    enableBookmarkFloatingBall.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableSuperResolutionFloatingBall(bool value) async {
    log.debug('saveEnableSuperResolutionFloatingBall:$value');
    enableSuperResolutionFloatingBall.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableSmartAutoSpread(bool value) async {
    log.debug('saveEnableSmartAutoSpread:$value');
    enableSmartAutoSpread.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableAdaptive3DLUT(bool value) async {
    log.debug('saveEnableAdaptive3DLUT:$value');
    enableAdaptive3DLUT.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableHDRTVNet(bool value) async {
    log.debug('saveEnableHDRTVNet:$value');
    enableHDRTVNet.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableTranslationFloatingBall(bool value) async {
    log.debug('saveEnableTranslationFloatingBall:$value');
    enableTranslationFloatingBall.value = value;
    await saveBeanConfig();
  }

  Future<void> saveAutoModeInterval(double value) async {
    log.debug('saveAutoModeInterval:$value');
    autoModeInterval.value = value;
    await saveBeanConfig();
  }

  Future<void> saveAutoModeStyle(AutoModeStyle value) async {
    log.debug('saveAutoModeStyle:${value.name}');
    autoModeStyle.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDeviceDirection(DeviceDirection value) async {
    log.debug('saveDeviceDirection:${value.name}');
    deviceDirection.value = value;
    await saveBeanConfig();
  }

  Future<void> saveReadDirection(ReadDirection value) async {
    final ReadDirection normalized = normalizeReadDirection(value);
    log.debug('saveReadDirection:${normalized.name}');
    readDirection.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveNotchOptimization(bool value) async {
    log.debug('saveNotchOptimization:$value');
    notchOptimization.value = value;
    await saveBeanConfig();
  }

  Future<void> saveImageRegionWidthRatio(int value) async {
    log.debug('saveImageRegionWidthRatio:$value');
    imageRegionWidthRatio.value = value;
    await saveBeanConfig();
  }

  Future<void> savePortraitImageRegionWidthRatio(int value) async {
    log.debug('savePortraitImageRegionWidthRatio:$value');
    portraitImageRegionWidthRatio.value = value;
    await saveBeanConfig();
  }

  Future<void> saveLandscapeImageRegionWidthRatio(int value) async {
    log.debug('saveLandscapeImageRegionWidthRatio:$value');
    landscapeImageRegionWidthRatio.value = value;
    await saveBeanConfig();
  }

  TapZoneConfig? _cachedTapZoneConfig;

  /// Keep existing gesture preferences when upgrading to the configurable grid.
  TapZoneConfig _migrateLegacyTapZones(Map map) {
    final bool disabled = map['disablePageTurningOnTap'] == true;
    final bool reverse = map['reverseTurnPageDirection'] == true;
    final int middle =
        (map['gestureRegionWidthRatio'] as int? ?? 60).clamp(1, 98);
    final TapZoneAction left = disabled
        ? TapZoneAction.none
        : reverse
            ? TapZoneAction.flipRight
            : TapZoneAction.flipLeft;
    final TapZoneAction right = disabled
        ? TapZoneAction.none
        : reverse
            ? TapZoneAction.flipLeft
            : TapZoneAction.flipRight;
    return TapZoneConfig(
      actions: [
        for (int row = 0; row < 3; row++) ...[
          left,
          TapZoneAction.toggleMenu,
          right
        ]
      ],
      leftColumnWidthRatio: (100 - middle) ~/ 2,
      middleColumnWidthRatio: middle,
    );
  }

  TapZoneConfig get tapZoneConfig {
    if (_cachedTapZoneConfig != null) {
      return _cachedTapZoneConfig!;
    }
    String? json = tapZoneConfigJson.value;
    if (json == null) {
      return _cachedTapZoneConfig = TapZoneConfig.classic();
    }
    try {
      return _cachedTapZoneConfig = TapZoneConfig.fromJsonString(json);
    } catch (e) {
      log.error('Failed to parse tapZoneConfig, fallback to classic', e);
      return _cachedTapZoneConfig = TapZoneConfig.classic();
    }
  }

  Future<void> saveTapZoneConfig(TapZoneConfig value) async {
    log.debug('saveTapZoneConfig:${value.toJsonString()}');
    _cachedTapZoneConfig = value;
    tapZoneConfigJson.value = value.toJsonString();
    await saveBeanConfig();
  }

  Future<void> saveUseThirdPartyViewer(bool value) async {
    log.debug('saveUseThirdPartyViewer:$value');
    useThirdPartyViewer.value = value;
    await saveBeanConfig();
  }

  Future<void> saveThirdPartyViewerPath(String? value) async {
    log.debug('saveThirdPartyViewerPath:$value');
    thirdPartyViewerPath.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnablePageTurnByVolumeKeys(bool value) async {
    log.debug('saveEnablePageTurnByVolumeKeys:$value');
    enablePageTurnByVolumeKeys.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSwipePageTurnAnimation(bool value) async {
    enableSwipePageTurnAnimation.value = value;
    await saveBeanConfig();
  }

  Future<void> saveReaderBackground(ReaderBackground value) async {
    readerBackground.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDoubleTapZoomScale(double value) async {
    if (!value.isFinite) return;
    doubleTapZoomScale.value = value.clamp(1.5, 5.0);
    await saveBeanConfig();
  }

  Future<void> saveEnablePageTurnAnime(bool value) async {
    log.debug('saveEnablePageTurnAnime:$value');
    enablePageTurnAnime.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableDoubleTapToScaleUp(bool value) async {
    log.debug('saveEnableDoubleTapToScaleUp:$value');
    enableDoubleTapToScaleUp.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableTapDragToScaleUp(bool value) async {
    log.debug('saveEnableTapDragToScaleUp:$value');
    enableTapDragToScaleUp.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableBottomMenu(bool value) async {
    log.debug('saveEnableBottomMenu:$value');
    enableBottomMenu.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableAutoSwitchGallery(bool value) async {
    log.debug('saveEnableAutoSwitchGallery:$value');
    enableAutoSwitchGallery.value = value;
    await saveBeanConfig();
  }

  Future<void> saveTurnPageMode(TurnPageMode value) async {
    log.debug('saveTurnPageMode:${value.name}');
    turnPageMode.value = value;
    await saveBeanConfig();
  }

  Future<void> savePreloadDistance(int value) async {
    log.debug('savePreloadDistance:$value');
    preloadDistance.value = value;
    await saveBeanConfig();
  }

  Future<void> savePreloadDistanceLocal(int value) async {
    log.debug('savePreloadDistanceLocal:$value');
    preloadDistanceLocal.value = value;
    await saveBeanConfig();
  }

  Future<void> savePreloadPageCount(int value) async {
    log.debug('savePreloadPageCount:$value');
    preloadPageCount.value = value;
    await saveBeanConfig();
  }

  Future<void> saveFailedImageRetryScope(FailedImageRetryScope value) async {
    log.debug('saveFailedImageRetryScope:$value');
    failedImageRetryScope.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableImageTimeoutRetry(bool value) async {
    log.debug('saveEnableImageTimeoutRetry:$value');
    enableImageTimeoutRetry.value = value;
    await saveBeanConfig();
  }

  Future<void> saveImageTimeoutRetryCount(int value) async {
    log.debug('saveImageTimeoutRetryCount:$value');
    imageTimeoutRetryCount.value = value.clamp(1, 5).toInt();
    await saveBeanConfig();
  }

  Future<void> saveImageTimeoutRetryInterval(int value) async {
    if (!const <int>[500, 1000, 1500, 2000].contains(value)) {
      return;
    }
    log.debug('saveImageTimeoutRetryInterval:$value');
    imageTimeoutRetryInterval.value = value;
    await saveBeanConfig();
  }

  Future<void> savePreloadPageCountLocal(int value) async {
    log.debug('savePreloadPageCountLocal:$value');
    preloadPageCountLocal.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDisplayFirstPageAlone(bool value) async {
    log.debug('saveDisplayFirstPageAlone:$value');
    displayFirstPageAlone.value = value;
    await saveBeanConfig();
  }

  Future<void> savePortraitDisplayFirstPageAlone(bool value) async {
    log.debug('savePortraitDisplayFirstPageAlone:$value');
    portraitDisplayFirstPageAlone.value = value;
    await saveBeanConfig();
  }

  Future<void> saveLandscapeDisplayFirstPageAlone(bool value) async {
    log.debug('saveLandscapeDisplayFirstPageAlone:$value');
    landscapeDisplayFirstPageAlone.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableMaxImageKilobyte(bool value) async {
    log.debug('saveEnableMaxImageKilobyte:$value');
    enableMaxImageKilobyte.value = value;
    await saveBeanConfig();
  }

  Future<void> saveMaxImageKilobyte(int value) async {
    log.debug('saveMaxImageKilobyte:$value');
    maxImageKilobyte.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableOrientationSpecificReadDirection(bool value) async {
    log.debug('saveEnableOrientationSpecificReadDirection:$value');
    enableOrientationSpecificReadDirection.value = value;
    await saveBeanConfig();
  }

  Future<void> saveAutoDetectWebtoon(bool value) async {
    log.debug('saveAutoDetectWebtoon:$value');
    autoDetectWebtoon.value = value;
    await saveBeanConfig();
  }

  Future<void> savePortraitReadDirection(ReadDirection value) async {
    final ReadDirection normalized = normalizeReadDirection(value);
    log.debug('savePortraitReadDirection:${normalized.name}');
    portraitReadDirection.value = normalized;
    await saveBeanConfig();
  }

  Future<void> saveLandscapeReadDirection(ReadDirection value) async {
    final ReadDirection normalized = normalizeReadDirection(value);
    log.debug('saveLandscapeReadDirection:${normalized.name}');
    landscapeReadDirection.value = normalized;
    await saveBeanConfig();
  }
}

enum ReaderBackground {
  black(Color(0xFF000000)),
  darkGrey(Color(0xFF242424)),
  white(Color(0xFFFFFFFF));

  const ReaderBackground(this.color);

  final Color color;
  Color get foreground =>
      this == white ? const Color(0xFF000000) : const Color(0xFFFFFFFF);
}

enum DeviceDirection { followSystem, landscape, portrait }

enum ReadDirection {
  top2bottomList,
  left2rightSinglePage,
  left2rightSinglePageFitWidth,
  left2rightDoubleColumn,
  left2rightList,
  right2leftSinglePage,
  right2leftSinglePageFitWidth,
  right2leftDoubleColumn,
  right2leftList,
}

enum TurnPageMode {
  image,
  screen,

  /// if one image covers the whole screen => screen
  /// else => image
  adaptive,
}

enum AutoModeStyle { scroll, turnPage }

/// How wide a retry is when the user taps a failed online image to reload it.
enum FailedImageRetryScope {
  /// only the tapped image
  retrySingleImage,

  /// the tapped image and every failed image after it
  retryCurrentPageAndAfter,

  /// every failed image in the whole gallery
  retryAllFailedImages,
}
