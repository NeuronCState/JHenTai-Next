import 'dart:convert';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/service/engine/context_translation_contract.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

class _MemoryImageTranslationSetting extends ImageTranslationSetting {
  _MemoryImageTranslationSetting({super.isApplePlatform});

  int saveCount = 0;

  @override
  Future<int> saveBeanConfig() async => ++saveCount;
}

void main() {
  group('Lite edition', () {
    setUp(() => debugLiteEditionOverride = true);
    tearDown(() => debugLiteEditionOverride = null);

    final String fullConfig = jsonEncode({
      'ocrEngine': 'onnx',
      'translatorEngine': 'localGguf',
      'enableBubbleDetection': true,
      'imageProcessingDisplayMode': 'repairedBackgroundEmbeddedText',
    });

    test('Apple first run stays on Live Text', () async {
      final setting = _MemoryImageTranslationSetting(
        isApplePlatform: true,
      );
      await setting.doInitBean();
      await setting.doAfterBeanReady();

      expect(setting.isLiteLiveTextOnly, isTrue);
      expect(setting.isUnavailableInLite, isFalse);
      expect(setting.ocrEngine.value, ImageOcrEngine.appleLiveText);
      expect(
        setting.translatorEngine.value,
        ImageTranslationEngine.appleOnDevice,
      );
      expect(setting.enableBubbleDetection.value, isFalse);
    });

    test('Apple replaces model-based selections of a Full config', () {
      final setting = _MemoryImageTranslationSetting(
        isApplePlatform: true,
      )..applyBeanConfig(fullConfig);

      expect(setting.ocrEngine.value, ImageOcrEngine.appleLiveText);
      expect(
        setting.translatorEngine.value,
        ImageTranslationEngine.appleOnDevice,
      );
      expect(setting.enableBubbleDetection.value, isFalse);
      expect(
        setting.imageProcessingDisplayMode.value,
        ImageProcessingDisplayMode.overlay,
      );
    });

    test('other platforms get no Live Text', () async {
      final setting = _MemoryImageTranslationSetting(
        isApplePlatform: false,
      )..applyBeanConfig(
        jsonEncode({
          'ocrEngine': 'appleLiveText',
          'translatorEngine': 'appleOnDevice',
        }),
      );
      await setting.doAfterBeanReady();

      expect(setting.isLiteLiveTextOnly, isFalse);
      expect(setting.isUnavailableInLite, isTrue);
      expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
      expect(setting.translatorEngine.value, ImageTranslationEngine.api);
    });
  });

  test('Apple defaults use unified PP-OCRv6 small OCR and on-device translation', () async {
    final setting = _MemoryImageTranslationSetting(isApplePlatform: true);

    expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
    expect(
      setting.translatorEngine.value,
      ImageTranslationEngine.appleOnDevice,
    );

    await setting.doAfterBeanReady();
    expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
    expect(setting.appleLiveTextAutoSelected.value, isTrue);
    expect(setting.saveCount, 1);
  });

  test('non-Apple defaults keep ONNX and API', () async {
    final setting = _MemoryImageTranslationSetting(isApplePlatform: false);

    await setting.doAfterBeanReady();

    expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
    expect(setting.translatorEngine.value, ImageTranslationEngine.api);
    expect(setting.saveCount, 1);
  });

  for (final ocrAlreadyMigrated in [false, true]) {
    test(
      'Apple migrates a keyless API once (OCR migrated: $ocrAlreadyMigrated)',
      () async {
        final setting = _MemoryImageTranslationSetting(isApplePlatform: true)
          ..applyBeanConfig(
            jsonEncode({
              'ocrEngine': 'onnx',
              'appleLiveTextAutoSelected': ocrAlreadyMigrated,
              'translatorEngine': 'api',
              'translatorApiKey': ' ',
              'contextBatchSize': 'four',
            }),
          );

        await setting.doAfterBeanReady();

        expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
        expect(
          setting.translatorEngine.value,
          ImageTranslationEngine.appleOnDevice,
        );
        expect(setting.appleLiveTextUseThirdPartyApi.value, isFalse);
        expect(setting.contextBatchSize.value, ContextBatchSize.one);
        expect(setting.saveCount, 1);

        await setting.saveOcrEngine(ImageOcrEngine.mangaOcr);
        await setting.saveTranslatorEngine(ImageTranslationEngine.api);
        final restored = _MemoryImageTranslationSetting(isApplePlatform: true)
          ..applyBeanConfig(setting.toConfigString());
        await restored.doAfterBeanReady();

        expect(restored.ocrEngine.value, ImageOcrEngine.mangaOcr);
        expect(restored.translatorEngine.value, ImageTranslationEngine.api);
        expect(restored.saveCount, 0);
      },
    );
  }

  for (final config in [
    {
      'translatorEngine': 'api',
      'translatorEndpoint': 'https://example.com',
      'translatorApiKey': 'test-key',
    },
    {'translatorApiKey': 'test-key'},
    {'translatorEngine': 'localGguf', 'localModelId': 'test-model'},
  ]) {
    final engine = config['translatorEngine'] ?? 'api';
    test(
      'Apple preserves $engine with saved fields ${config.keys.join(', ')}',
      () async {
        final setting = _MemoryImageTranslationSetting(isApplePlatform: true)
          ..applyBeanConfig(jsonEncode({'ocrEngine': 'onnx', ...config}));

        await setting.doAfterBeanReady();

        expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
        expect(setting.translatorEngine.value.name, engine);
        expect(setting.translatorApiKey.value, config['translatorApiKey']);
        if (config.containsKey('translatorEndpoint')) {
          expect(setting.isTranslatorConfigured, isTrue);
        }
        if (config.containsKey('localModelId')) {
          expect(setting.localModelId.value, config['localModelId']);
        }
      },
    );
  }

  test('image translation settings round-trip through config JSON', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.applyBeanConfig('''
    {
      "ocrEngine": "appleLiveText",
      "appleLiveTextLanguage": "ja-JP,en-US",
      "appleLiveTextAutoSelected": true,
      "appleLiveTextUseThirdPartyApi": true,
      "lastCustomOcrEngine": "paddleOcr"
    }
    ''');

    expect(setting.ocrEngine.value, ImageOcrEngine.appleLiveText);
    expect(setting.isAppleLiveTextMode, isTrue);
    expect(setting.appleLiveTextLanguage.value, 'ja-JP,en-US');
    expect(setting.appleLiveTextAutoSelected.value, isTrue);
    expect(setting.appleLiveTextUseThirdPartyApi.value, isTrue);
    // "paddleOcr" no longer exists in the enum; custom mode is fixed to ONNX.
    expect(setting.lastCustomOcrEngine.value, ImageOcrEngine.onnx);
    // The API toggle is on, so translation is not fully on-device.
    expect(setting.usesAppleOnDeviceTranslation, isFalse);

    final Map<String, dynamic> encoded =
        jsonDecode(setting.toConfigString()) as Map<String, dynamic>;
    expect(encoded['ocrEngine'], 'appleLiveText');
    expect(encoded['appleLiveTextLanguage'], 'ja-JP,en-US');
    expect(encoded['appleLiveTextAutoSelected'], isTrue);
    expect(encoded['appleLiveTextUseThirdPartyApi'], isTrue);
    expect(encoded['translatorEngine'], 'api');
    expect(encoded['lastCustomOcrEngine'], 'onnx');
  });

  test('unknown OCR engine degrades safely to the current value', () {
    final setting = ImageTranslationSetting()
      ..ocrEngine.value = ImageOcrEngine.onnx;
    setting.applyBeanConfig('{"ocrEngine": "unknownEngine"}');
    expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
  });

  test('auto-translate-gallery-text setting survives a config round-trip', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    expect(setting.autoTranslateGalleryText.value, isFalse);

    setting.autoTranslateGalleryText.value = true;
    final String config = setting.toConfigString();

    final ImageTranslationSetting restored = ImageTranslationSetting();
    restored.applyBeanConfig(config);
    expect(restored.autoTranslateGalleryText.value, isTrue);
  });

  test('bubble detection and background style survive a config round-trip', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.enableBubbleDetection.value = false;
    setting.translationBackgroundColor.value = const Color(0xFFB8D8FF);
    setting.translationBackgroundOpacity.value = 0.65;

    final ImageTranslationSetting restored = ImageTranslationSetting();
    restored.applyBeanConfig(setting.toConfigString());
    expect(restored.enableBubbleDetection.value, isFalse);
    expect(restored.translationBackgroundColor.value, const Color(0xFFB8D8FF));
    expect(restored.translationBackgroundOpacity.value, closeTo(0.65, 0.001));
  });

  test('bubble detection forces automatic merge', () async {
    final _MemoryImageTranslationSetting setting =
        _MemoryImageTranslationSetting();
    setting.autoMergeText.value = false;
    await setting.saveEnableBubbleDetection(true);
    expect(setting.enableBubbleDetection.value, isTrue);
    expect(setting.autoMergeText.value, isTrue);
    await setting.saveAutoMergeText(false);
    expect(setting.autoMergeText.value, isTrue);
  });

  test('context batch size round-trips only through fixed values', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.translatorEngine.value = ImageTranslationEngine.api;
    setting.contextBatchSize.value = ContextBatchSize.eight;

    final ImageTranslationSetting restored = ImageTranslationSetting();
    restored.applyBeanConfig(setting.toConfigString());
    expect(restored.contextBatchSize.value, ContextBatchSize.eight);

    restored.applyBeanConfig('{"contextBatchSize":"unsupported"}');
    expect(restored.contextBatchSize.value, ContextBatchSize.one);
  });

  test(
    'image-processing mode persists and rejects unavailable raster mode',
    () {
      final ImageTranslationSetting setting = ImageTranslationSetting();
      expect(
        setting.imageProcessingDisplayMode.value,
        ImageProcessingDisplayMode.overlay,
        reason: 'CTD and MI-GAN must remain opt-in',
      );
      setting.imageProcessingDisplayMode.value =
          ImageProcessingDisplayMode.repairedBackgroundEmbeddedText;

      final ImageTranslationSetting restored = ImageTranslationSetting();
      restored.applyBeanConfig(setting.toConfigString());
      expect(
        restored.imageProcessingDisplayMode.value,
        ImageProcessingDisplayMode.repairedBackgroundEmbeddedText,
      );

      restored.applyBeanConfig(
        '{"imageProcessingDisplayMode":"translatedImage"}',
      );
      expect(
        restored.imageProcessingDisplayMode.value,
        ImageProcessingDisplayMode.overlay,
      );
    },
  );

  test('Apple translator resets unsupported context batching', () async {
    final _MemoryImageTranslationSetting setting =
        _MemoryImageTranslationSetting();
    setting.contextBatchSize.value = ContextBatchSize.four;

    await setting.saveTranslatorEngine(ImageTranslationEngine.appleOnDevice);

    expect(setting.contextBatchSize.value, ContextBatchSize.one);
  });

  test('Apple Live Text auto language survives a config round-trip', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.appleLiveTextLanguage.value = 'auto';

    final ImageTranslationSetting restored = ImageTranslationSetting();
    restored.applyBeanConfig(setting.toConfigString());

    expect(restored.appleLiveTextLanguage.value, 'auto');
  });

  test('ONNX OCR can select Apple Translation independently', () {
    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.applyBeanConfig('''
    {
      "ocrEngine": "onnx",
      "translatorEngine": "appleOnDevice"
    }
    ''');

    expect(setting.isAppleLiveTextMode, isFalse);
    expect(
      setting.translatorEngine.value,
      ImageTranslationEngine.appleOnDevice,
    );
    expect(setting.usesAppleOnDeviceTranslation, isTrue);
  });

  test('changing OCR preserves the selected translation engine', () async {
    final _MemoryImageTranslationSetting setting =
        _MemoryImageTranslationSetting();
    setting.translatorEngine.value = ImageTranslationEngine.appleOnDevice;

    await setting.saveOcrEngine(ImageOcrEngine.appleLiveText);
    await setting.saveOcrEngine(ImageOcrEngine.onnx);

    expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
    expect(
      setting.translatorEngine.value,
      ImageTranslationEngine.appleOnDevice,
    );
    expect(setting.saveCount, 2);
  });

  test('changing translator preserves the selected OCR engine', () async {
    final _MemoryImageTranslationSetting setting =
        _MemoryImageTranslationSetting();
    setting.ocrEngine.value = ImageOcrEngine.appleLiveText;

    await setting.saveTranslatorEngine(ImageTranslationEngine.api);
    await setting.saveTranslatorEngine(ImageTranslationEngine.localGguf);

    expect(setting.ocrEngine.value, ImageOcrEngine.appleLiveText);
    expect(setting.translatorEngine.value, ImageTranslationEngine.localGguf);
    expect(setting.saveCount, 2);
  });

  test(
    'combined save persists OCR and translator without deriving either',
    () async {
      final _MemoryImageTranslationSetting setting =
          _MemoryImageTranslationSetting();

      await setting.save(
        ocrEngine: ImageOcrEngine.onnx,
        appleLiveTextLanguage: 'auto',
        translatorEngine: ImageTranslationEngine.appleOnDevice,
        translatorProvider: ImageTranslationProvider.openAICompatible,
        translatorEndpoint: '',
        translatorApiKey: '',
        translatorModel: 'unused',
        targetLanguage: '简体中文',
      );

      expect(setting.ocrEngine.value, ImageOcrEngine.onnx);
      expect(
        setting.translatorEngine.value,
        ImageTranslationEngine.appleOnDevice,
      );
      expect(setting.saveCount, 1);
    },
  );
}
