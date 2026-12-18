import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';

/// Coordinates the real iOS UIKit shell (`UITabBarController`, `UIAlertController`,
/// and native UIKit platform view controls) when Apple visual style is enabled
/// on a physical/simulator iOS runtime.
class AppleNativeShellService {
  AppleNativeShellService._();

  static final AppleNativeShellService instance = AppleNativeShellService._();

  static const MethodChannel _channel =
      MethodChannel('jhentai/apple_native_shell');

  static bool get isSupportedPlatform => !kIsWeb && Platform.isIOS;

  static bool get useNativeControls =>
      isSupportedPlatform && ThemeConfig.isApple;

  static bool get useNativeTabShell => useNativeControls;

  bool _initialized = false;
  bool _syncScheduled = false;
  bool _homeActive = false;
  bool _drawerOpen = false;
  bool _keyboardOpen = false;
  int _selectedIndex = 0;

  final Set<Route<dynamic>> _rootOverlays = <Route<dynamic>>{};
  final Set<Route<dynamic>> _leftOverlays = <Route<dynamic>>{};

  final NavigatorObserver rootRouteObserver = _AppleNativeRootRouteObserver();
  final NavigatorObserver leftRouteObserver = _AppleNativeLeftRouteObserver();

  void ensureInitialized() {
    if (_initialized || !isSupportedPlatform) {
      return;
    }
    _initialized = true;
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    if (call.method == 'onTabSelected') {
      final int? index = call.arguments as int?;
      if (index != null && Get.isRegistered<MobileLayoutPageV2Logic>()) {
        Get.find<MobileLayoutPageV2Logic>().handleTapNavigationBarButton(index);
      }
    }
    return null;
  }

  String get themeModeKey {
    switch (styleSetting.themeMode.value) {
      case ThemeMode.light:
        return 'light';
      case ThemeMode.dark:
        return 'dark';
      case ThemeMode.system:
        return 'system';
    }
  }

  void setHomeActive(bool active) {
    if (_homeActive == active) {
      return;
    }
    _homeActive = active;
    scheduleSync();
  }

  void setSelectedIndex(int index) {
    if (_selectedIndex == index) {
      return;
    }
    _selectedIndex = index;
    scheduleSync();
  }

  void setDrawerOpen(bool open) {
    if (_drawerOpen == open) {
      return;
    }
    _drawerOpen = open;
    scheduleSync();
  }

  void setKeyboardOpen(bool open) {
    if (_keyboardOpen == open) {
      return;
    }
    _keyboardOpen = open;
    scheduleSync();
  }

  void scheduleSync() {
    if (!isSupportedPlatform) {
      return;
    }
    ensureInitialized();
    if (_syncScheduled) {
      return;
    }
    _syncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _syncScheduled = false;
      unawaited(_pushSync());
    });
  }

  /// Pushes the tab shell even when the cached flags have not changed.
  void forceSync() {
    if (!isSupportedPlatform) {
      return;
    }
    ensureInitialized();
    _syncScheduled = false;
    unawaited(_pushSync());
  }

  Future<void> _pushSync() async {
    if (!isSupportedPlatform) {
      return;
    }
    final bool visible =
        useNativeTabShell &&
        _homeActive &&
        !preferenceSetting.effectiveHideBottomBar &&
        !_drawerOpen &&
        !_keyboardOpen &&
        _rootOverlays.isEmpty &&
        _leftOverlays.isEmpty &&
        !FullScreenPageObserver.hasFullScreenPage;

    try {
      await _channel.invokeMethod<void>('syncTabShell', <String, dynamic>{
        'enabled': useNativeTabShell,
        'visible': visible,
        'selectedIndex': _selectedIndex,
        'themeMode': themeModeKey,
        'tabs': <Map<String, String>>[
          <String, String>{
            'title': 'mainSite'.tr,
            'symbol': 'house',
            'selectedSymbol': 'house.fill',
          },
          <String, String>{
            'title': 'download'.tr,
            'symbol': 'arrow.down.circle',
            'selectedSymbol': 'arrow.down.circle.fill',
          },
          <String, String>{
            'title': 'setting'.tr,
            'symbol': 'gearshape',
            'selectedSymbol': 'gearshape.fill',
          },
        ],
      });
    } on MissingPluginException {
      // Safe no-op during tests or non-iOS bindings.
    } on PlatformException catch (error) {
      log.warning('AppleNativeShell syncTabShell failed', error);
    }
  }

  Future<bool?> showAlert({
    required String title,
    String? message,
    String? cancelTitle,
    required String confirmTitle,
  }) async {
    ensureInitialized();
    try {
      return await _channel.invokeMethod<bool>(
        'showAlert',
        <String, dynamic>{
          'title': title,
          'message': message,
          'cancelTitle': cancelTitle,
          'confirmTitle': confirmTitle,
          'themeMode': themeModeKey,
        },
      );
    } on MissingPluginException {
      return null;
    } on PlatformException catch (error) {
      log.warning('AppleNativeShell showAlert failed', error);
      return null;
    }
  }

  void _onRootPushed(Route<dynamic> route) {
    final String? name = route.settings.name?.split('?')[0];
    if (route is PageRoute && name == Routes.home) {
      _homeActive = true;
      _rootOverlays.clear();
    } else if (route is PageRoute && name == Routes.lock) {
      _homeActive = false;
    } else {
      _rootOverlays.add(route);
    }
    scheduleSync();
  }

  void _onRootPopped(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _rootOverlays.remove(route);
    final String? prevName = previousRoute?.settings.name?.split('?')[0];
    if (previousRoute is PageRoute && prevName == Routes.home) {
      _homeActive = true;
    }
    scheduleSync();
  }

  void _onRootReplaced(Route<dynamic>? newRoute, Route<dynamic>? oldRoute) {
    if (oldRoute != null) {
      _rootOverlays.remove(oldRoute);
    }
    if (newRoute != null) {
      _onRootPushed(newRoute);
    } else {
      scheduleSync();
    }
  }

  void _onLeftPushed(Route<dynamic> route) {
    final String? name = route.settings.name?.split('?')[0];
    if (name != Routes.mobileLayoutV2) {
      _leftOverlays.add(route);
      scheduleSync();
    }
  }

  void _onLeftPopped(Route<dynamic> route) {
    if (_leftOverlays.remove(route)) {
      scheduleSync();
    }
  }

  void _onLeftReplaced(Route<dynamic>? newRoute, Route<dynamic>? oldRoute) {
    if (oldRoute != null) {
      _leftOverlays.remove(oldRoute);
    }
    if (newRoute != null) {
      _onLeftPushed(newRoute);
    } else {
      scheduleSync();
    }
  }
}

class _AppleNativeRootRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onRootPushed(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onRootPopped(route, previousRoute);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onRootPopped(route, previousRoute);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    AppleNativeShellService.instance._onRootReplaced(newRoute, oldRoute);
  }
}

class _AppleNativeLeftRouteObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onLeftPushed(route);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onLeftPopped(route);
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    AppleNativeShellService.instance._onLeftPopped(route);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    AppleNativeShellService.instance._onLeftReplaced(newRoute, oldRoute);
  }
}
