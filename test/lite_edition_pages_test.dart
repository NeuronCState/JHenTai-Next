import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/pages/setting/advanced/fish_audio/setting_fish_audio_page.dart';
import 'package:jhentai/src/pages/setting/advanced/image_translation/setting_image_translation_page.dart';
import 'package:jhentai/src/pages/setting/advanced/inference/setting_inference_page.dart';
import 'package:jhentai/src/pages/setting/advanced/super_resolution/setting_super_resolution_page.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:jhentai/src/widget/image_translation_config_sheet.dart';
import 'package:jhentai/src/widget/lite_edition_placeholder.dart';
import 'package:jhentai/src/widget/reader_voice_config_sheet.dart';

void main() {
  late ImageTranslationSetting originalSetting;

  setUp(() {
    Get.testMode = true;
    originalSetting = imageTranslationSetting;
    debugLiteEditionOverride = true;
  });

  tearDown(() {
    debugLiteEditionOverride = null;
    imageTranslationSetting = originalSetting;
    Get.reset();
  });

  void useApplePlatform(bool supported) {
    imageTranslationSetting = ImageTranslationSetting(
      isApplePlatform: supported,
    );
  }

  final Map<String, Widget> unsupported = <String, Widget>{
    'inference': const SettingInferencePage(),
    'image translation': const SettingImageTranslationPage(),
    'super resolution': const SettingSuperResolutionPage(),
    'voice': const SettingFishAudioPage(isMobileOverride: false),
    'translation sheet': const Scaffold(body: ImageTranslationConfigSheet()),
    'voice sheet': const Scaffold(
      body: ReaderVoiceConfigSheet(isMobileOverride: false),
    ),
  };
  unsupported.forEach((String name, Widget page) {
    testWidgets('$name is empty and shows Lite', (WidgetTester tester) async {
      useApplePlatform(false);
      await tester.pumpWidget(GetMaterialApp(home: page));

      expect(find.byType(LiteEditionPlaceholder), findsOneWidget);
      expect(find.text('liteEditionUnavailableTitle'), findsOneWidget);
      expect(find.text('liteEditionUnavailableHint'), findsOneWidget);
      expect(find.byType(ListTile), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  testWidgets('Apple only offers Live Text OCR', (
    WidgetTester tester,
  ) async {
    useApplePlatform(true);
    await tester.pumpWidget(
      const GetMaterialApp(home: SettingImageTranslationPage()),
    );

    final EHCodexStyleDropdown<ImageOcrEngine> ocr = tester.widget(
      find.byKey(const ValueKey('image-translation-ocr-engine')),
    );
    expect(
      ocr.items.map((DropdownMenuItem<ImageOcrEngine> item) => item.value),
      <ImageOcrEngine>[ImageOcrEngine.appleLiveText],
    );
    expect(
      find.byKey(const ValueKey('image-translation-bubble-detection')),
      findsNothing,
    );
  });

  testWidgets('Apple AI page only lists entries', (
    WidgetTester tester,
  ) async {
    useApplePlatform(true);
    await tester.pumpWidget(const GetMaterialApp(home: SettingInferencePage()));

    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text('imageTextTranslation'), findsOneWidget);
  });
}
