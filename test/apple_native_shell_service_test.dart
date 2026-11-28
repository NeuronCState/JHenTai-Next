import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/apple_native_shell_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

void main() {
  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
    styleSetting.appleVisualStyle.value = false;
    styleSetting.themeMode.value = ThemeMode.system;
    preferenceSetting.hideBottomBar.value = false;
    AppleNativeShellService.instance.setHomeActive(false);
    AppleNativeShellService.instance.setDrawerOpen(false);
    AppleNativeShellService.instance.setKeyboardOpen(false);
    AppleNativeShellService.instance.setSelectedIndex(0);
    Get.reset();
  });

  test('non-iOS host disables native UIKit runtime controls cleanly', () {
    ThemeConfig.appleVisualStyleEnabled = true;
    expect(AppleNativeShellService.isSupportedPlatform, isFalse);
    expect(AppleNativeShellService.useNativeControls, isFalse);
    expect(AppleNativeShellService.useNativeTabShell, isFalse);
  });

  test('themeModeKey maps light, dark, and system modes cleanly', () {
    styleSetting.themeMode.value = ThemeMode.light;
    expect(AppleNativeShellService.instance.themeModeKey, 'light');

    styleSetting.themeMode.value = ThemeMode.dark;
    expect(AppleNativeShellService.instance.themeModeKey, 'dark');

    styleSetting.themeMode.value = ThemeMode.system;
    expect(AppleNativeShellService.instance.themeModeKey, 'system');
  });

  testWidgets('route observers track home, modals, and left sub-routes safely', (
    WidgetTester tester,
  ) async {
    final AppleNativeShellService shell = AppleNativeShellService.instance;
    final PageRoute<void> homeRoute = MaterialPageRoute<void>(
      settings: const RouteSettings(name: Routes.home),
      builder: (_) => const SizedBox(),
    );
    final PageRoute<void> detailsRoute = MaterialPageRoute<void>(
      settings: const RouteSettings(name: Routes.details),
      builder: (_) => const SizedBox(),
    );
    final PageRoute<void> leftSubRoute = MaterialPageRoute<void>(
      settings: const RouteSettings(name: Routes.settingStyle),
      builder: (_) => const SizedBox(),
    );

    expect(() {
      shell.rootRouteObserver.didPush(homeRoute, null);
      shell.rootRouteObserver.didPush(detailsRoute, homeRoute);
      shell.rootRouteObserver.didPop(detailsRoute, homeRoute);
      shell.leftRouteObserver.didPush(leftSubRoute, null);
      shell.leftRouteObserver.didPop(leftSubRoute, null);
      shell.setDrawerOpen(true);
      shell.setDrawerOpen(false);
      shell.setKeyboardOpen(true);
      shell.setKeyboardOpen(false);
      shell.setSelectedIndex(1);
    }, returnsNormally);
  });
}
