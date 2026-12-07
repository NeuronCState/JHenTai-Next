import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/utils/screen_size_util.dart';
import 'package:macos_window_utils/macos_window_utils.dart';
import 'package:path/path.dart' as path;
import 'package:throttling/throttling.dart';
import 'package:tray_manager/tray_manager.dart';
import 'package:window_manager/window_manager.dart';

import '../setting/advanced_setting.dart';
import '../setting/preference_setting.dart';
import '../setting/style_setting.dart';
import 'app_update_service.dart';
import 'jh_service.dart';
import 'lan_device_trust_service.dart';
import 'lan_sharing_runtime.dart';
import 'log.dart';
import 'path_service.dart';

WindowService windowService = WindowService();

class WindowService
    with JHLifeCircleBeanErrorCatch, WidgetsBindingObserver
    implements JHLifeCircleBean, WindowListener, TrayListener {
  bool windowManagerInited = false;
  Future<void>? _flutterWindowInitialization;

  /// True while the "stay resident" mode is active: closing the window hides it
  /// and keeps the app (and its LAN sharing server) running in the background.
  bool _residentModeActive = false;
  bool _silentModeActive = false;
  bool _quitting = false;

  bool get isSilentModeActive => _silentModeActive;

  double windowWidth = 1280;
  double windowHeight = 720;
  bool isMaximized = false;
  bool isFullScreen = false;

  double leftColumnWidthRatio = 1 - 0.618;

  final Debouncing windowResizedDebouncing =
      Debouncing(duration: const Duration(milliseconds: 300));
  final Debouncing columnResizedDebouncing =
      Debouncing(duration: const Duration(milliseconds: 300));

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies
    ..addAll([
      localConfigService,
      preferenceSetting,
      styleSetting,
      appUpdateService,
      advancedSetting,
      pathService
    ]);

  @override
  Future<void> doInitBean() async {
    windowWidth = await localConfigService
        .read(configKey: ConfigEnum.windowWidth)
        .then((value) => value != null ? double.parse(value) : windowWidth);
    windowHeight = await localConfigService
        .read(configKey: ConfigEnum.windowHeight)
        .then((value) => value != null ? double.parse(value) : windowHeight);
    isMaximized = await localConfigService
        .read(configKey: ConfigEnum.windowMaximize)
        .then((value) => value != null ? value == 'true' : isMaximized);
    isFullScreen = await localConfigService
        .read(configKey: ConfigEnum.windowFullScreen)
        .then((value) => value != null ? value == 'true' : isFullScreen);
    leftColumnWidthRatio = await localConfigService
        .read(configKey: ConfigEnum.leftColumnWidthRatio)
        .then((value) =>
            value != null ? double.parse(value) : leftColumnWidthRatio);
    leftColumnWidthRatio = max(0.01, leftColumnWidthRatio);

    await initializeFlutterWindow();
  }

  Future<void> initializeFlutterWindow() async {
    if (!GetPlatform.isDesktop || nativeBridgeService.isNativeMode) {
      return;
    }
    final pendingInitialization = _flutterWindowInitialization;
    if (pendingInitialization != null) {
      await pendingInitialization;
      return;
    }
    if (windowManagerInited) {
      await _syncMacOSAppearance();
      return;
    }
    await (_flutterWindowInitialization = _initializeFlutterWindow());
  }

  Future<void> _initializeFlutterWindow() async {
    try {
      // On macOS the host mounts Flutter before requesting this initialization.
      // window_manager resolves its main window through the registrar's view.
      await windowManager.ensureInitialized();

      await windowManager.waitUntilReadyToShow(WindowOptions(
        center: true,
        size: Size(windowWidth, windowHeight),
        // The macOS host restores these properties when attaching Flutter.
        backgroundColor: GetPlatform.isMacOS ? null : Colors.transparent,
        skipTaskbar: false,
        title: 'JHenTai-Next',
        titleBarStyle: GetPlatform.isMacOS
            ? null
            : GetPlatform.isWindows || ThemeConfig.isApple
                ? TitleBarStyle.hidden
                : TitleBarStyle.normal,
      ));

      if (GetPlatform.isMacOS) {
        await WindowManipulator.initialize();
      }
      windowManagerInited = true;
      if (nativeBridgeService.isNativeMode) {
        return;
      }

      await _syncMacOSAppearance();
      if (nativeBridgeService.isNativeMode) {
        return;
      }
      await windowManager.show();
      await windowManager.focus();
      if (preferenceSetting.launchInFullScreen.isTrue) {
        await windowManager.setFullScreen(true);
      }
      if (isMaximized) {
        await windowManager.maximize();
      }
      if (advancedSetting.lanStayResident.value || _silentModeActive) {
        unawaited(_applyResidentMode(true));
      }
    } finally {
      _flutterWindowInitialization = null;
    }
  }

  @override
  Future<void> doAfterBeanReady() async {
    WidgetsBinding.instance.addObserver(this);
    ever(styleSetting.themeMode, (_) => unawaited(_syncMacOSAppearance()));
    ever(advancedSetting.lanStayResident, (enabled) async {
      await _applyResidentMode(enabled || _silentModeActive);
    });
    if (advancedSetting.lanStayResident.value || _silentModeActive) {
      await _applyResidentMode(true);
    }
  }

  Future<void> setSilentModeActive(bool active) async {
    _silentModeActive = active;
    await _applyResidentMode(advancedSetting.lanStayResident.value || _silentModeActive);
  }

  @override
  void didChangePlatformBrightness() {
    if (styleSetting.themeMode.value == ThemeMode.system) {
      unawaited(_syncMacOSAppearance());
    }
  }

  Future<void> _syncMacOSAppearance() async {
    if (!GetPlatform.isMacOS ||
        !windowManagerInited ||
        nativeBridgeService.isNativeMode) {
      return;
    }
    final Brightness brightness = styleSetting.themeMode.value == ThemeMode.system
        ? PlatformDispatcher.instance.platformBrightness
        : styleSetting.currentBrightness();
    await WindowManipulator.overrideMacOSBrightness(
      dark: brightness == Brightness.dark,
    );
  }

  /// Switches the desktop "stay resident" mode on/off. While active, closing
  /// the window hides it (the app and its LAN sharing server keep running) and
  /// a system tray icon restores it; otherwise the window closes normally.
  Future<void> _applyResidentMode(bool enabled) async {
    if (!GetPlatform.isDesktop || !windowManagerInited) {
      return;
    }
    if (enabled && !_residentModeActive) {
      try {
        trayManager.addListener(this);
        await _setupTray();
      } on Object catch (error, stack) {
        trayManager.removeListener(this);
        log.warning('Set up system tray failed: $error');
        log.trace(stack);
        return;
      }
      _residentModeActive = true;
      windowManager.addListener(this);
      await windowManager.setPreventClose(true);
    } else if (!enabled && _residentModeActive) {
      _residentModeActive = false;
      await windowManager.setPreventClose(false);
      windowManager.removeListener(this);
      try {
        trayManager.removeListener(this);
        await trayManager.destroy();
      } on Object catch (error, stack) {
        log.warning('Destroy system tray failed: $error');
        log.trace(stack);
      }
    }
  }

  Future<void> _setupTray() async {
    await trayManager.setIcon(await _trayIconPath());
    await trayManager.setToolTip('JHenTai-Next');
    await trayManager.setContextMenu(
      Menu(items: [
        MenuItem(key: 'show', label: 'lanResidentShow'.tr),
        MenuItem.separator(),
        MenuItem(key: 'quit', label: 'lanResidentQuit'.tr),
      ]),
    );
  }

  /// Materializes the bundled tray icon to a real file path, which the native
  /// tray plugin requires.
  Future<String> _trayIconPath() async {
    final File file = File(
      path.join(pathService.tempDir.path, 'jh_tray_icon.png'),
    );
    if (!await file.exists()) {
      final ByteData data =
          await rootBundle.load('assets/icon/JHenTai_512.png');
      await file.writeAsBytes(data.buffer.asUint8List(), flush: true);
    }
    return file.path;
  }

  @override
  void onWindowClose() {
    if (_residentModeActive) {
      // Keep the app resident (LAN sharing stays up): hide instead of closing.
      windowManager.hide();
    }
  }

  @override
  void onWindowFocus() {}

  @override
  void onWindowBlur() {}

  @override
  void onWindowMaximize() {}

  @override
  void onWindowUnmaximize() {}

  @override
  void onWindowMinimize() {}

  @override
  void onWindowRestore() {}

  @override
  void onWindowResize() {}

  @override
  void onWindowResized() {}

  @override
  void onWindowMove() {}

  @override
  void onWindowMoved() {}

  @override
  void onWindowEnterFullScreen() {}

  @override
  void onWindowLeaveFullScreen() {}

  @override
  void onWindowDocked() {}

  @override
  void onWindowUndocked() {}

  @override
  void onWindowEvent(String eventName) {}

  @override
  void onTrayIconMouseDown() {
    windowManager.show();
    windowManager.focus();
  }

  @override
  void onTrayIconMouseUp() {}

  @override
  void onTrayIconRightMouseDown() {
    trayManager.popUpContextMenu();
  }

  @override
  void onTrayIconRightMouseUp() {}

  @override
  void onTrayMenuItemClick(MenuItem menuItem) {
    if (menuItem.key == 'show') {
      windowManager.show();
      windowManager.focus();
    } else if (menuItem.key == 'quit') {
      unawaited(_quitGracefully());
    }
  }

  Future<void> _quitGracefully() async {
    if (_quitting) {
      return;
    }
    _quitting = true;
    try {
      await windowManager.setPreventClose(false);
    } catch (_) {}
    try {
      await lanSharingRuntime.stop().timeout(const Duration(seconds: 2));
    } catch (e) {
      log.warning('Failed to stop LAN sharing runtime during tray quit', e);
    }
    try {
      await lanDeviceTrustService.close().timeout(const Duration(seconds: 2));
    } catch (e) {
      log.warning('Failed to close LAN device trust service during tray quit', e);
    }
    try {
      await trayManager.destroy();
    } catch (_) {}
    exit(0);
  }

  void handleDoubleColumnResized(UnmodifiableListView<double> ratios) {
    if (leftColumnWidthRatio == ratios[0]) {
      return;
    }

    columnResizedDebouncing.debounce(() {
      leftColumnWidthRatio = max(0.01, ratios[0]);

      log.info('Resize left column ratio to: $leftColumnWidthRatio');
      localConfigService.write(
          configKey: ConfigEnum.leftColumnWidthRatio,
          value: leftColumnWidthRatio.toString());
    });
  }

  void handleWindowResized() {
    windowResizedDebouncing.debounce(() {
      windowWidth = fullScreenWidth;
      windowHeight = screenHeight;

      log.info('Resize window to: $windowWidth x $windowHeight');

      localConfigService.write(
          configKey: ConfigEnum.windowWidth, value: windowWidth.toString());
      localConfigService.write(
          configKey: ConfigEnum.windowHeight, value: windowHeight.toString());
    });
  }

  Future<int> saveMaximizeWindow(bool isMaximized) {
    log.info(isMaximized ? 'Maximized window' : 'Restored window');

    this.isMaximized = isMaximized;
    return localConfigService.write(
        configKey: ConfigEnum.windowMaximize, value: isMaximized.toString());
  }

  Future<int> saveFullScreen(bool isFullScreen) {
    log.info(isFullScreen ? 'Enter full screen' : 'Leave full screen');

    this.isFullScreen = isFullScreen;
    return localConfigService.write(
        configKey: ConfigEnum.windowFullScreen, value: isFullScreen.toString());
  }
}
