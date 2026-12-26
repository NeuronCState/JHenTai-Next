import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/pages/setting/advanced/fish_audio/fish_audio_controller.dart';
import 'package:jhentai/src/pages/setting/advanced/fish_audio/setting_fish_audio_page.dart';
import 'package:jhentai/src/service/engine/fish_audio_host_probe.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';

class _FakeHostProbe extends FishAudioHostProbe {
  _FakeHostProbe(this.env);

  final FishAudioHostEnvironment env;

  @override
  Future<FishAudioHostEnvironment> probe({required String storagePath}) async =>
      env;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    Get.testMode = true;
    tempDir = await Directory.systemTemp.createTemp('fish_audio_page_test_');
    if (!Get.isRegistered<LanDeviceTrustService>()) {
      Get.put<LanDeviceTrustService>(
        LanDeviceTrustService(registerWithGet: false),
      );
    }
  });

  tearDown(() async {
    Get.reset();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Widget wrap(Widget child) => GetMaterialApp(
    translations: LocaleText(),
    locale: const Locale('zh', 'CN'),
    home: child,
  );

  testWidgets('host mode expands Recommended and collapses All by default', (
    WidgetTester tester,
  ) async {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: tempDir.path,
      arch: 'arm64',
      isAppleSilicon: true,
      totalRamBytes: 32 * 1024 * 1024 * 1024,
      freeDiskBytes: 120 * 1024 * 1024 * 1024,
    );
    final FishAudioController controller = FishAudioController(
      probe: _FakeHostProbe(env),
      store: FishAudioModelStore(rootDirectory: tempDir),
      storagePathOverride: tempDir.path,
    );
    await tester.runAsync(() => controller.initialize());

    await tester.pumpWidget(
      wrap(
        SettingFishAudioPage(
          isMobileOverride: false,
          controllerOverride: controller,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Recommended section is expanded by default; scroll down to inspect it.
    final Finder recModel = find.text('Fish Audio 3 (Drama 3) · MLX 4-bit');
    await tester.scrollUntilVisible(
      recModel,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(recModel, findsOneWidget);

    // All section is collapsed by default, so Windows-only INT4 is hidden.
    expect(find.text('Fish Audio 3 (Drama 3) · INT4 (W4A16)'), findsNothing);

    // Scroll to and tap the All section to expand it. ensureVisible first:
    // scrollUntilVisible can stop with the header half below the viewport,
    // where tap() would miss it.
    final Finder allSection = find.byKey(
      const ValueKey('fish-audio-all-section'),
    );
    await tester.scrollUntilVisible(
      allSection,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(allSection);
    await tester.pumpAndSettle();
    await tester.tap(allSection);
    await tester.pumpAndSettle();

    expect(find.text('Fish Audio 3 (Drama 3) · INT4 (W4A16)'), findsOneWidget);
    expect(
      find.text('Fish Audio 3 (Drama 3) · MLX 8-bit'),
      findsOneWidget,
    );
    expect(
      find.byType(ExpansionTile),
      findsNWidgets(2),
    );
    expect(FishAudioModelCatalog.models.length, 11);
  });

  testWidgets('mobile mode blocks local downloads when disconnected from host', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      wrap(const SettingFishAudioPage(isMobileOverride: true)),
    );
    await tester.pumpAndSettle();

    expect(find.text('需连接桌面主机后使用'), findsOneWidget);
    expect(
      find.byKey(const ValueKey('fish-audio-connect-host-button')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('fish-audio-recommended-section')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('fish-audio-all-section')),
      findsNothing,
    );
  });
}
