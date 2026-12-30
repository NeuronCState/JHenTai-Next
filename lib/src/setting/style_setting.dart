import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

import '../model/jh_layout.dart';

enum UiStyleMode {
  defaultFlutter,
  appleFlutter,
  appleSwiftUI,
}

StyleSetting styleSetting = StyleSetting();

class StyleSetting
    with JHLifeCircleBeanWithConfigStorage
    implements JHLifeCircleBean {
  Rx<ThemeMode> themeMode = ThemeMode.system.obs;
  Rx<Color> lightThemeColor = UIConfig.defaultLightThemeColor.obs;
  Rx<Color> darkThemeColor = UIConfig.defaultDarkThemeColor.obs;
  Rx<ListMode> listMode = ListMode.listWithTags.obs;
  RxnInt crossAxisCountInWaterFallFlow = RxnInt(null);
  RxnInt crossAxisCountInGridDownloadPageForGroup = RxnInt(null);
  RxnInt crossAxisCountInGridDownloadPageForGallery = RxnInt(null);
  RxnInt crossAxisCountInDetailPage = RxnInt(null);
  RxMap<String, ListMode> pageListMode = <String, ListMode>{}.obs;
  RxMap<String, ListMode> nativePageListMode = <String, ListMode>{}.obs;
  RxBool moveCover2RightSide = false.obs;
  RxBool appleVisualStyle = true.obs;
  Rx<AppleAccentPreset> appleAccentPreset = AppleAccentPreset.monochrome.obs;
  RxBool preferNativeAppleUI = isAppleOS26Plus.obs;

  bool get shouldUseNativeAppleUI =>
      isAppleOS26Plus && appleVisualStyle.value && preferNativeAppleUI.value;

  static List<UiStyleMode> availableUiStyleModesFor({
    required bool supportsSwiftUI,
  }) {
    return supportsSwiftUI
        ? const <UiStyleMode>[
            UiStyleMode.defaultFlutter,
            UiStyleMode.appleFlutter,
            UiStyleMode.appleSwiftUI,
          ]
        : const <UiStyleMode>[
            UiStyleMode.defaultFlutter,
            UiStyleMode.appleFlutter,
          ];
  }

  static List<UiStyleMode> get availableUiStyleModes =>
      availableUiStyleModesFor(supportsSwiftUI: isAppleOS26Plus);

  UiStyleMode get uiStyleMode {
    if (shouldUseNativeAppleUI) {
      return UiStyleMode.appleSwiftUI;
    }
    return appleVisualStyle.value
        ? UiStyleMode.appleFlutter
        : UiStyleMode.defaultFlutter;
  }
  static Size _safePhysicalSize() {
    final FlutterView? view = PlatformDispatcher.instance.views.firstOrNull;
    return view?.physicalSize ?? Size.zero;
  }

  static double _safeLogicalWidth() {
    final FlutterView? view = PlatformDispatcher.instance.views.firstOrNull;
    if (view == null || view.devicePixelRatio <= 0) {
      return GetPlatform.isDesktop ? 1024 : 390;
    }
    return view.physicalSize.width / view.devicePixelRatio;
  }

  Rx<LayoutMode> layout = _safeLogicalWidth() < 600
      ? LayoutMode.mobileV2.obs
      : GetPlatform.isDesktop
          ? LayoutMode.desktop.obs
          : LayoutMode.tabletV2.obs;

  /// Whether to apply [portraitLayout] or [landscapeLayout] by the current window orientation instead of [layout].
  RxBool layoutFollowOrientation = false.obs;
  Rx<LayoutMode> portraitLayout = LayoutMode.mobileV2.obs;
  Rx<LayoutMode> landscapeLayout = GetPlatform.isDesktop ? LayoutMode.desktop.obs : LayoutMode.tabletV2.obs;

  bool get isInWaterFlowListMode =>
      listMode.value == ListMode.waterfallFlowBig ||
      listMode.value == ListMode.waterfallFlowSmall ||
      listMode.value == ListMode.waterfallFlowMedium;

  Brightness currentBrightness() => themeMode.value == ThemeMode.system
      ? PlatformDispatcher.instance.platformBrightness
      : themeMode.value == ThemeMode.light
          ? Brightness.light
          : Brightness.dark;

  /// If the current window width is too small, App will degrade to mobile mode. Use [actualLayout] to indicate actual layout.
  LayoutMode actualLayout = _safeLogicalWidth() < 600
      ? LayoutMode.mobileV2
      : GetPlatform.isDesktop
          ? LayoutMode.desktop
          : LayoutMode.tabletV2;

  bool get isInMobileLayout =>
      actualLayout == LayoutMode.mobileV2 || actualLayout == LayoutMode.mobile;

  bool get isInTabletLayout =>
      actualLayout == LayoutMode.tabletV2 || actualLayout == LayoutMode.tablet;

  bool get isInV1Layout =>
      actualLayout == LayoutMode.mobile || actualLayout == LayoutMode.tablet;

  bool get isInV2Layout =>
      actualLayout == LayoutMode.mobileV2 ||
      actualLayout == LayoutMode.tabletV2;

  bool get isInDesktopLayout => actualLayout == LayoutMode.desktop;

  /// Whether the current window is wider than it is high.
  bool get isLandscape {
    final Size size = _safePhysicalSize();
    return size.width > size.height;
  }

  /// The layout chosen by user for the current window orientation, may be degraded by [resolveActualLayout].
  LayoutMode get preferredLayout {
    if (layoutFollowOrientation.isFalse) {
      return layout.value;
    }
    return isLandscape ? landscapeLayout.value : portraitLayout.value;
  }

  /// The layout actually applied for [layoutMode], degrade to mobile layout if the window width is under 600.
  LayoutMode resolveActualLayout(LayoutMode layoutMode) {
    if (layoutMode == LayoutMode.mobileV2 || layoutMode == LayoutMode.mobile || Get.width < 600) {
      return LayoutMode.mobileV2;
    }
    if (layoutMode == LayoutMode.tabletV2 || layoutMode == LayoutMode.tablet) {
      return LayoutMode.tabletV2;
    }
    return LayoutMode.desktop;
  }

  @override
  ConfigEnum get configEnum => ConfigEnum.styleSetting;

  @override
  void applyBeanConfig(String configString) {
    Map map = jsonDecode(configString);

    final int? themeModeIndex = (map['themeMode'] as num?)?.toInt();
    if (themeModeIndex != null &&
        themeModeIndex >= 0 &&
        themeModeIndex < ThemeMode.values.length) {
      themeMode.value = ThemeMode.values[themeModeIndex];
    }
    lightThemeColor.value =
        Color(map['lightThemeColor'] ?? lightThemeColor.value.toARGB32());
    darkThemeColor.value =
        Color(map['darkThemeColor'] ?? darkThemeColor.value.toARGB32());
    final int? listModeIndex = (map['listMode'] as num?)?.toInt();
    if (listModeIndex != null &&
        listModeIndex >= 0 &&
        listModeIndex < ListMode.values.length) {
      listMode.value = ListMode.values[listModeIndex];
    }
    if (map.containsKey('crossAxisCountInWaterFallFlow')) {
      crossAxisCountInWaterFallFlow.value =
          (map['crossAxisCountInWaterFallFlow'] as num?)?.toInt();
    }
    if (map.containsKey('crossAxisCountInGridDownloadPageForGroup')) {
      crossAxisCountInGridDownloadPageForGroup.value =
          (map['crossAxisCountInGridDownloadPageForGroup'] as num?)?.toInt();
    }
    if (map.containsKey('crossAxisCountInGridDownloadPageForGallery')) {
      crossAxisCountInGridDownloadPageForGallery.value =
          (map['crossAxisCountInGridDownloadPageForGallery'] as num?)?.toInt();
    }
    if (map.containsKey('crossAxisCountInDetailPage')) {
      crossAxisCountInDetailPage.value =
          (map['crossAxisCountInDetailPage'] as num?)?.toInt();
    }
    if (map['pageListMode'] is Map) {
      final Map<String, ListMode> nextPageListMode = <String, ListMode>{};
      (map['pageListMode'] as Map).forEach((dynamic route, dynamic idx) {
        final int? i = (idx as num?)?.toInt();
        if (route is String && i != null && i >= 0 && i < ListMode.values.length) {
          nextPageListMode[route] = ListMode.values[i];
        }
      });
      pageListMode.value = nextPageListMode;
      if (map['nativePageListMode'] is! Map) {
        nativePageListMode.value = Map<String, ListMode>.from(nextPageListMode);
      }
    }
    if (map['nativePageListMode'] is Map) {
      final Map<String, ListMode> nextNativePageListMode = <String, ListMode>{};
      (map['nativePageListMode'] as Map).forEach((dynamic route, dynamic idx) {
        final int? i = (idx as num?)?.toInt();
        if (route is String && i != null && i >= 0 && i < ListMode.values.length) {
          nextNativePageListMode[route] = ListMode.values[i];
        }
      });
      nativePageListMode.value = nextNativePageListMode;
    }
    moveCover2RightSide.value =
        map['moveCover2RightSide'] ?? moveCover2RightSide.value;
    appleVisualStyle.value =
        map['appleVisualStyle'] ?? appleVisualStyle.value;
    final String? rawPreset = map['appleAccentPreset'] as String?;
    if (rawPreset != null) {
      appleAccentPreset.value = AppleAccentPreset.values.firstWhere(
        (AppleAccentPreset preset) => preset.name == rawPreset,
        orElse: () => AppleAccentPreset.monochrome,
      );
    }
    ThemeConfig.appleAccentPreset = appleAccentPreset.value;
    preferNativeAppleUI.value =
        map['preferNativeAppleUI'] ??
        (isAppleOS26Plus && appleVisualStyle.value);
    ThemeConfig.appleVisualStyleEnabled = appleVisualStyle.value;
    layout.value = _layoutAt(map['layout'], layout.value);
    layoutFollowOrientation.value =
        map['layoutFollowOrientation'] ?? layoutFollowOrientation.value;
    portraitLayout.value = _migrateV1Layout(
      _layoutAt(map['portraitLayout'], portraitLayout.value),
    );
    landscapeLayout.value = _migrateV1Layout(
      _layoutAt(map['landscapeLayout'], landscapeLayout.value),
    );

    /// old layout has been removed in v5.0.0
    if (isInV1Layout) {
      layout.value = _safeLogicalWidth() < 600
          ? LayoutMode.mobileV2
          : GetPlatform.isDesktop
              ? LayoutMode.desktop
              : LayoutMode.tabletV2;
    }
    actualLayout = preferredLayout;
  }

  static LayoutMode _layoutAt(Object? raw, LayoutMode fallback) {
    final int? idx = (raw as num?)?.toInt();
    if (idx != null && idx >= 0 && idx < LayoutMode.values.length) {
      return LayoutMode.values[idx];
    }
    return fallback;
  }

  LayoutMode _migrateV1Layout(LayoutMode layoutMode) {
    if (layoutMode == LayoutMode.mobile) {
      return LayoutMode.mobileV2;
    }
    if (layoutMode == LayoutMode.tablet) {
      return LayoutMode.tabletV2;
    }
    return layoutMode;
  }

  @override
  String toConfigString() {
    return jsonEncode({
      'themeMode': themeMode.value.index,
      'lightThemeColor': lightThemeColor.value.toARGB32(),
      'darkThemeColor': darkThemeColor.value.toARGB32(),
      'listMode': listMode.value.index,
      'crossAxisCountInWaterFallFlow': crossAxisCountInWaterFallFlow.value,
      'crossAxisCountInGridDownloadPageForGroup':
          crossAxisCountInGridDownloadPageForGroup.value,
      'crossAxisCountInGridDownloadPageForGallery':
          crossAxisCountInGridDownloadPageForGallery.value,
      'crossAxisCountInDetailPage': crossAxisCountInDetailPage.value,
      'pageListMode': pageListMode
          .map((route, listMode) => MapEntry(route, listMode.index)),
      'nativePageListMode': nativePageListMode
          .map((route, listMode) => MapEntry(route, listMode.index)),
      'moveCover2RightSide': moveCover2RightSide.value,
      'appleVisualStyle': appleVisualStyle.value,
      'appleAccentPreset': appleAccentPreset.value.name,
      'preferNativeAppleUI': preferNativeAppleUI.value,
      'layout': layout.value.index,
      'layoutFollowOrientation': layoutFollowOrientation.value,
      'portraitLayout': portraitLayout.value.index,
      'landscapeLayout': landscapeLayout.value.index,
    });
  }

  /// Extracts the leading major OS version integer from
  /// `Platform.operatingSystemVersion` (e.g. `"Version 26.0 (Build ...)"` -> `26`).
  @visibleForTesting
  static int? parseOsMajorVersion(String versionString) {
    final RegExpMatch? match =
        RegExp(r'(?:Version\s+)?(\d+)(?:\.\d+)?').firstMatch(versionString);
    if (match == null) {
      return null;
    }
    return int.tryParse(match.group(1)!);
  }

  /// Whether the current device is running Apple OS 26+ (iOS/iPadOS/macOS 26+).
  static bool get isAppleOS26Plus => shouldAutoEnableAppleVisualStyle();

  /// Auto-enables Apple Visual Style on first launch for Apple OS 26+ devices
  /// (iOS 26+, iPadOS 26+, macOS 26+).
  @visibleForTesting
  static bool shouldAutoEnableAppleVisualStyle({
    bool? isWeb,
    bool? isAppleOs,
    String? operatingSystemVersion,
  }) {
    if (isWeb ?? kIsWeb) {
      return false;
    }
    final bool apple = isAppleOs ?? (Platform.isIOS || Platform.isMacOS);
    if (!apple) {
      return false;
    }
    final int? major = parseOsMajorVersion(
      operatingSystemVersion ?? Platform.operatingSystemVersion,
    );
    // OS 26 gate: major >= 26, same threshold as NativeHostManager.supportsNativeUI.
    return major != null && major >= 26;
  }

  /// Replays theme, locale, and layout after leaving native mode.
  Future<void> reapplyFlutterPresentation() async {
    if (Get.context == null) {
      return;
    }
    // This is invoked from the host's app.setNativeMode handler. Keep it
    // best-effort so a failure here can never skip the caller's later
    // AppleNativeShellService.forceSync()/relayout cleanup.
    try {
      Get.changeThemeMode(themeMode.value);
      Get.rootController.theme = ThemeConfig.theme(
        lightThemeColor.value,
        Brightness.light,
      );
      Get.rootController.darkTheme = ThemeConfig.theme(
        darkThemeColor.value,
        Brightness.dark,
      );
    } catch (error, stack) {
      log.warning('reapplyFlutterPresentation theme failed', error, true);
      log.trace(stack);
    }
    try {
      preferenceSetting.reapplyLocale();
    } catch (error, stack) {
      log.warning('reapplyFlutterPresentation locale failed', error, true);
      log.trace(stack);
    }
    try {
      await Get.forceAppUpdate();
    } catch (error, stack) {
      log.warning('reapplyFlutterPresentation reassemble failed', error, true);
      log.trace(stack);
    }
  }

  @override
  Future<void> doInitBean() async {
    appleVisualStyle.value = true;
    preferNativeAppleUI.value = isAppleOS26Plus;
    ThemeConfig.appleVisualStyleEnabled = true;
    ThemeConfig.appleAccentPreset = appleAccentPreset.value;
  }

  @override
  void doAfterBeanReady() {
    // Migrate configurations created before Apple navigation made the bottom
    // bar mandatory. The in-memory value is cleared synchronously; the config
    // write is allowed to finish after the first frame.
    unawaited(_migrateAppleNavigationPreference());
    ever(themeMode, (_) {
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        Get.changeThemeMode(themeMode.value);
        AppleNativeShellService.instance.scheduleSync();
      }
    });
    ever(appleVisualStyle, (enabled) async {
      ThemeConfig.appleVisualStyleEnabled = enabled;
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        Get.rootController.theme =
            ThemeConfig.theme(lightThemeColor.value, Brightness.light);
        Get.rootController.darkTheme =
            ThemeConfig.theme(darkThemeColor.value, Brightness.dark);
        await Get.forceAppUpdate();
        AppleNativeShellService.instance.scheduleSync();
      }
    });
    ever(appleAccentPreset, (AppleAccentPreset preset) async {
      ThemeConfig.appleAccentPreset = preset;
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        Get.rootController.theme =
            ThemeConfig.theme(lightThemeColor.value, Brightness.light);
        Get.rootController.darkTheme =
            ThemeConfig.theme(darkThemeColor.value, Brightness.dark);
        await Get.forceAppUpdate();
      }
    });
    ever(preferenceSetting.locale, (_) {
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        AppleNativeShellService.instance.scheduleSync();
      }
    });
    ever(preferenceSetting.hideBottomBar, (_) {
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        AppleNativeShellService.instance.scheduleSync();
      }
    });
    if (Get.context != null && !nativeBridgeService.isNativeMode) {
      AppleNativeShellService.instance.scheduleSync();
    }
  }

  Future<void> saveThemeMode(ThemeMode themeMode) async {
    log.debug('saveThemeMode:${themeMode.name}');
    this.themeMode.value = themeMode;
    await saveBeanConfig();
  }

  Future<void> saveLightThemeColor(Color color) async {
    log.debug('saveLightThemeColor:$color');
    this.lightThemeColor.value = color;
    await saveBeanConfig();
  }

  Future<void> saveDarkThemeColor(Color color) async {
    log.debug('saveDarkThemeColor:$color');
    this.darkThemeColor.value = color;
    await saveBeanConfig();
  }

  Future<void> saveListMode(ListMode listMode) async {
    log.debug('saveListMode:${listMode.name}');
    this.listMode.value = listMode;
    await saveBeanConfig();
  }

  Future<void> saveCrossAxisCountInWaterFallFlow(
      int? crossAxisCountInWaterFallFlow) async {
    log.debug(
        'saveCrossAxisCountInWaterFallFlow:$crossAxisCountInWaterFallFlow');
    this.crossAxisCountInWaterFallFlow.value = crossAxisCountInWaterFallFlow;
    await saveBeanConfig();
  }

  Future<void> saveCrossAxisCountInGridDownloadPageForGroup(
      int? crossAxisCountInGridDownloadPageForGroup) async {
    log.debug(
        'saveCrossAxisCountInGridDownloadPageForGroup:$crossAxisCountInGridDownloadPageForGroup');
    this.crossAxisCountInGridDownloadPageForGroup.value =
        crossAxisCountInGridDownloadPageForGroup;
    await saveBeanConfig();
  }

  Future<void> saveCrossAxisCountInGridDownloadPageForGallery(
      int? crossAxisCountInGridDownloadPageForGallery) async {
    log.debug(
        'saveCrossAxisCountInGridDownloadPageForGallery:$crossAxisCountInGridDownloadPageForGallery');
    this.crossAxisCountInGridDownloadPageForGallery.value =
        crossAxisCountInGridDownloadPageForGallery;
    await saveBeanConfig();
  }

  Future<void> saveCrossAxisCountInDetailPage(
      int? crossAxisCountInDetailPage) async {
    log.debug('saveCrossAxisCountInDetailPage:$crossAxisCountInDetailPage');
    this.crossAxisCountInDetailPage.value = crossAxisCountInDetailPage;
    await saveBeanConfig();
  }

  Future<void> savePageListMode(String routeName, ListMode? listMode) async {
    log.debug('savePageListMode:$routeName, $listMode');
    if (listMode == null) {
      this.pageListMode.remove(routeName);
    } else {
      this.pageListMode[routeName] = listMode;
    }
    await saveBeanConfig();
  }

  Future<void> saveNativePageListMode(
    String routeName,
    ListMode? listMode,
  ) async {
    log.debug('saveNativePageListMode:$routeName, $listMode');
    if (listMode == null) {
      this.nativePageListMode.remove(routeName);
    } else {
      this.nativePageListMode[routeName] = listMode;
    }
    await saveBeanConfig();
  }

  Future<void> saveMoveCover2RightSide(bool moveCover2RightSide) async {
    log.debug('saveMoveCover2RightSide:$moveCover2RightSide');
    this.moveCover2RightSide.value = moveCover2RightSide;
    await saveBeanConfig();
  }

  Future<void> saveAppleVisualStyle(bool enabled) async {
    log.debug('saveAppleVisualStyle:$enabled');
    await _resetAppleNavigationPreference(enabled);
    ThemeConfig.appleVisualStyleEnabled = enabled;
    appleVisualStyle.value = enabled;
    if (!kIsWeb && !Platform.isIOS) {
      preferNativeAppleUI.value = enabled;
    }
    await saveBeanConfig();
  }

  Future<void> saveAppleAccentPreset(AppleAccentPreset preset) async {
    log.debug('saveAppleAccentPreset:${preset.name}');
    ThemeConfig.appleAccentPreset = preset;
    appleAccentPreset.value = preset;
    await saveBeanConfig();
  }

  Future<void> savePreferNativeAppleUI(bool enabled) async {
    log.debug('savePreferNativeAppleUI:$enabled');
    preferNativeAppleUI.value = enabled;
    await saveBeanConfig();
  }

  Future<void> saveUiStyleMode(UiStyleMode mode) async {
    switch (mode) {
      case UiStyleMode.defaultFlutter:
        await saveUiPresentationMode(
          appleVisualStyle: false,
          preferNativeAppleUI: false,
        );
        return;
      case UiStyleMode.appleFlutter:
        await saveUiPresentationMode(
          appleVisualStyle: true,
          preferNativeAppleUI: false,
        );
        return;
      case UiStyleMode.appleSwiftUI:
        await saveUiPresentationMode(
          appleVisualStyle: true,
          preferNativeAppleUI: isAppleOS26Plus,
        );
        return;
    }
  }

  Future<void> saveUiPresentationMode({
    required bool appleVisualStyle,
    required bool preferNativeAppleUI,
  }) async {
    log.debug(
      'saveUiPresentationMode:appleVisualStyle=$appleVisualStyle,preferNativeAppleUI=$preferNativeAppleUI',
    );
    await _resetAppleNavigationPreference(appleVisualStyle);
    ThemeConfig.appleVisualStyleEnabled = appleVisualStyle;
    this.appleVisualStyle.value = appleVisualStyle;
    this.preferNativeAppleUI.value = preferNativeAppleUI;
    await saveBeanConfig();
  }

  Future<void> _resetAppleNavigationPreference(bool appleStyleEnabled) async {
    if (!appleStyleEnabled || !preferenceSetting.hideBottomBar.value) {
      return;
    }
    await preferenceSetting.saveHideBottomBar(false);
  }

  Future<void> _migrateAppleNavigationPreference() async {
    try {
      await _resetAppleNavigationPreference(appleVisualStyle.value);
    } catch (error, stack) {
      log.warning('Failed to migrate Apple navigation preference', error, true);
      log.trace(stack);
    }
  }

  Future<void> saveLayoutMode(LayoutMode layoutMode) async {
    log.debug('saveLayoutMode:${layoutMode.name}');
    this.layout.value = layoutMode;
    await saveBeanConfig();
  }

  Future<void> saveLayoutFollowOrientation(bool layoutFollowOrientation) async {
    log.debug('saveLayoutFollowOrientation:$layoutFollowOrientation');
    this.layoutFollowOrientation.value = layoutFollowOrientation;
    await saveBeanConfig();
  }

  Future<void> savePortraitLayout(LayoutMode layoutMode) async {
    log.debug('savePortraitLayout:${layoutMode.name}');
    this.portraitLayout.value = layoutMode;
    await saveBeanConfig();
  }

  Future<void> saveLandscapeLayout(LayoutMode layoutMode) async {
    log.debug('saveLandscapeLayout:${layoutMode.name}');
    this.landscapeLayout.value = layoutMode;
    await saveBeanConfig();
  }
}

enum ListMode {
  listWithoutTags,
  listWithTags,
  waterfallFlowSmall,
  waterfallFlowBig,
  flat,
  flatWithoutTags,
  waterfallFlowMedium,
  timeline,
}
