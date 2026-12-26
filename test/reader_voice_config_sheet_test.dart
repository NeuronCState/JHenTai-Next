import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/l18n/locale_text.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/widget/image_translation_config_sheet.dart';
import 'package:jhentai/src/widget/reader_voice_config_sheet.dart';

void main() {
  setUp(() {
    Get.testMode = true;
    if (!Get.isRegistered<LanDeviceTrustService>()) {
      Get.put<LanDeviceTrustService>(
        LanDeviceTrustService(registerWithGet: false),
      );
    }
  });

  tearDown(() {
    Get.reset();
  });

  Widget wrap(Widget child) => GetMaterialApp(
    translations: LocaleText(),
    locale: const Locale('zh', 'CN'),
    home: Scaffold(body: child),
  );

  testWidgets('ReaderVoiceConfigSheet keeps advanced sampling collapsed initially', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(
      wrap(const ReaderVoiceConfigSheet(isMobileOverride: false)),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('reader-voice-floating-ball-toggle')),
      findsOneWidget,
    );
    expect(find.text('Temperature'), findsNothing);

    final Finder advanced = find.byKey(
      const ValueKey('reader-voice-advanced-section'),
    );
    await tester.scrollUntilVisible(
      advanced,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(advanced);
    await tester.pumpAndSettle();

    expect(find.text('Temperature'), findsOneWidget);
    expect(find.text('Top-P'), findsOneWidget);
    expect(find.text('Repetition Penalty'), findsOneWidget);
  });

  testWidgets('ReaderVoiceConfigSheet hides unimplemented options', (
    WidgetTester tester,
  ) async {
    fishAudioSetting.textSource.value = FishAudioTextSource.vlmScript;
    addTearDown(
      () => fishAudioSetting.textSource.value =
          FishAudioTextSource.translatedFirst,
    );
    await tester.binding.setSurfaceSize(const Size(800, 4000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      wrap(const ReaderVoiceConfigSheet(isMobileOverride: false)),
    );
    await tester.pumpAndSettle();

    expect(find.text('readerVoiceMultiSpeaker'.tr), findsNothing);
    expect(find.text('readerVoiceSourceVlm'.tr), findsNothing);
    expect(find.text('readerVoiceSourceTranslated'.tr), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('ImageTranslationConfigSheet exposes floating ball toggle', (
    WidgetTester tester,
  ) async {
    await tester.pumpWidget(wrap(const ImageTranslationConfigSheet()));
    await tester.pump();

    expect(
      find.byKey(const ValueKey('image-translation-floating-ball-toggle')),
      GetPlatform.isDesktop ? findsNothing : findsOneWidget,
    );
  });
}
