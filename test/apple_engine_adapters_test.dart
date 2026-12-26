import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/engine/apple_engine_adapters.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('sanitizeAppleTranslationOutput', () {
    test('collapses contiguous doubled CJK translation', () {
      expect(
        sanitizeAppleTranslationOutput('你好！你好！', source: 'こんにちは！'),
        '你好！',
      );
    });

    test('collapses newline-separated doubled translation', () {
      expect(
        sanitizeAppleTranslationOutput('快停下来\n快停下来', source: 'やめて'),
        '快停下来',
      );
    });

    test('collapses space-separated doubled Latin translation', () {
      expect(
        sanitizeAppleTranslationOutput(
          'Stop right there! Stop right there!',
          source: 'そこで止まれ！',
        ),
        'Stop right there!',
      );
    });

    test('preserves intentional repetition when source is also doubled', () {
      expect(
        sanitizeAppleTranslationOutput('好的！好的！', source: 'はい！はい！'),
        '好的！好的！',
      );
    });

    test('leaves short and normal translations unchanged', () {
      expect(sanitizeAppleTranslationOutput('哈哈', source: 'ハハ'), '哈哈');
      expect(sanitizeAppleTranslationOutput('你好世界', source: 'こんにちは世界'), '你好世界');
    });
  });

  group('AppleLiveTextOcrEngine', () {
    const MethodChannel channel = MethodChannel(
      'test.apple_live_text_ocr_channel',
    );

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test(
      'auto mode passes empty languages list and automaticallyDetectsLanguage=true',
      () async {
        if (!Platform.isIOS && !Platform.isMacOS) {
          return;
        }
        Map<Object?, Object?>? capturedArgs;
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, (MethodCall call) async {
              expect(call.method, 'recognizeText');
              capturedArgs = call.arguments as Map<Object?, Object?>;
              return <String, Object?>{
                'width': 100.0,
                'height': 100.0,
                'lines': <Map<String, Object?>>[
                  <String, Object?>{
                    'text': 'Bonjour',
                    'confidence': 0.99,
                    'left': 10.0,
                    'top': 10.0,
                    'width': 50.0,
                    'height': 20.0,
                  },
                ],
              };
            });

        final AppleLiveTextOcrEngine engine = AppleLiveTextOcrEngine(
          channel: channel,
        );
        final OcrResult result =
            await engine
                .recognize(
                  const OcrEngineRequest(
                    imagePath: '/tmp/sample.png',
                    configuration: <String, dynamic>{'language': 'auto'},
                  ),
                )
                .future;

        expect(result.blocks.length, 1);
        expect(capturedArgs?['languages'], isEmpty);
        expect(capturedArgs?['automaticallyDetectsLanguage'], isTrue);
      },
    );
  });

  group('AppleTranslationEngine', () {
    const MethodChannel channel = MethodChannel(
      'test.apple_translation_channel',
    );

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    test('deduplicates repeated translation returned by native channel', () async {
      if (!Platform.isIOS && !Platform.isMacOS) {
        return;
      }
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (MethodCall call) async {
            expect(call.method, 'translateText');
            return <String, Object?>{
              'lines': <String>['你在做什么？你在做什么？'],
            };
          });

      final AppleTranslationEngine engine = AppleTranslationEngine(
        channel: channel,
      );
      final TranslationResult result =
          await engine
              .translate(
                const TranslationEngineRequest(
                  blocks: <RecognizedTextBlock>[
                    RecognizedTextBlock(
                      text: '何してるの？',
                      confidence: 1.0,
                      left: 10,
                      top: 10,
                      width: 80,
                      height: 20,
                    ),
                  ],
                  targetLanguage: 'zh-Hans',
                ),
              )
              .future;

      expect(result.groupTranslations, <String>['你在做什么？']);
      expect(result.translatedText, '你在做什么？');
    });
  });

  group('splitGroupTranslationIntoLines', () {
    test('handles very short translation across multiple lines without error', () {
      final List<String> lines = splitGroupTranslationIntoLines(
        translation: '啊。',
        sourceLines: const <String>['ああ', 'あああ', 'ああああ', 'あああああ'],
      );
      expect(lines.length, 4);
      expect(lines.join(), '啊。');
    });
  });
}
