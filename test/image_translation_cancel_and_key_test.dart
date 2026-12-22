import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/engine/engine.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

class _FakeTranslationEngine extends TranslationEngine
    implements EngineReadiness {
  int calls = 0;
  Completer<void> warmUp = Completer<void>()..complete();
  Completer<void> warming = Completer<void>();
  void Function()? duringTranslate;

  @override
  EngineDescriptor get descriptor => engineRegistry
      .findTranslation('api-translation')!
      .descriptor;

  @override
  bool get isReady => true;

  @override
  Future<bool> ensureReady() async {
    if (!warming.isCompleted) warming.complete();
    await warmUp.future;
    return true;
  }

  @override
  EngineTask<TranslationResult> translate(TranslationEngineRequest request) {
    calls++;
    duringTranslate?.call();
    return EngineTask<TranslationResult>.start(
      operation:
          (_) async => const TranslationResult(
            translatedText: 'done',
            lines: <String>['done'],
          ),
    );
  }
}

class _FakeOcrEngine extends OcrEngine {
  @override
  EngineDescriptor get descriptor =>
      engineRegistry.findOcr('apple-live-text-ocr')!.descriptor;

  @override
  bool get isReady => true;

  @override
  EngineTask<OcrResult> recognize(OcrEngineRequest request) =>
      EngineTask<OcrResult>.start(
        operation:
            (_) async => const OcrResult(
              blocks: <RecognizedTextBlock>[
                RecognizedTextBlock(text: 'source', confidence: 1),
              ],
              imageWidth: 10,
              imageHeight: 10,
            ),
      );
}

class _Registry extends EngineRegistry {
  _Registry(this.fake);

  final _FakeTranslationEngine fake;

  @override
  OcrEngine get selectedOcr => _FakeOcrEngine();

  @override
  TranslationEngine get selectedTranslation => fake;
}

class _Service extends ImageTranslationService {
  _Service(this.registry);

  final _Registry registry;

  @override
  EngineRegistry get engineRegistry => registry;
}

void main() {
  late Directory temp;
  late _FakeTranslationEngine engine;
  late _Service service;
  const ImageTranslationRequest request = ImageTranslationRequest(
    cacheKey: 'page',
    imagePath: 'unused',
  );

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('jh-translation-cancel');
    pathService.tempDir = temp;
    engine = _FakeTranslationEngine();
    service = _Service(_Registry(engine))
      ..setTranslationCacheDirectoryForTesting(temp);
  });

  tearDown(() => temp.delete(recursive: true));

  RecognizedImage recognized() => RecognizedImage(
    cacheKey: 'page',
    persistentKey: 'persisted',
    sourceHash: 'hash',
    sourcePath: 'unused',
    sourceText: 'source',
    blocks: const <RecognizedTextBlock>[
      RecognizedTextBlock(text: 'source', confidence: 1),
    ],
    imageWidth: 10,
    imageHeight: 10,
    configurationKey: service.configurationKey,
  );

  test('a cancel between OCR and translation starts no translation', () async {
    final RecognizedImage image = recognized();
    service.cancelBatch();
    await service.translateRecognizedText(request, image);

    expect(engine.calls, 0);
    expect(service.resultFor('page').status, ImageTranslationStatus.canceled);
  });

  test('a cancel while the engine warms up starts no translation', () async {
    engine.warmUp = Completer<void>();
    final Future<void> running = service.translateRecognizedText(
      request,
      recognized(),
    );
    await engine.warming.future;
    service.cancelBatch();
    engine.warmUp.complete();
    await running;

    expect(engine.calls, 0);
    expect(service.resultFor('page').status, ImageTranslationStatus.canceled);
  });

  test('a result is persisted only if settings did not change mid-flight', () async {
    final String target = imageTranslationSetting.targetLanguage.value;
    addTearDown(() => imageTranslationSetting.targetLanguage.value = target);
    engine.duringTranslate =
        () => imageTranslationSetting.targetLanguage.value = 'another';

    await service.translateRecognizedText(request, recognized());

    expect(service.resultFor('page').status, ImageTranslationStatus.success);
    expect(await service.readPersistentResultForKey('persisted'), isNull);

    engine.duringTranslate = null;
    await service.translateRecognizedText(request, recognized());
    expect(await service.readPersistentResultForKey('persisted'), isNotNull);
  });

  test('OCR-only speech leaves the page translatable and speakable', () async {
    final bool merge = imageTranslationSetting.autoMergeText.value;
    final ImageTranslationEngine translator =
        imageTranslationSetting.translatorEngine.value;
    imageTranslationSetting.autoMergeText.value = false;
    imageTranslationSetting.translatorEngine.value =
        ImageTranslationEngine.appleOnDevice;
    addTearDown(() {
      imageTranslationSetting.autoMergeText.value = merge;
      imageTranslationSetting.translatorEngine.value = translator;
    });
    await File('${temp.path}/1.jpg').writeAsString('page 1');
    await File('${temp.path}/2.jpg').writeAsString('page 2');
    final NativeReaderSessionManager manager = NativeReaderSessionManager(
      imageResolver: NativeImageResolver(
        cacheDirectoryProvider: () async => temp,
      ),
      translationService: service,
      readProgressLoader: (_) async => 0,
      bookmarkLoader: (_) async => <int>[],
    );
    final String session =
        (await manager.openSession(<String, dynamic>{
              'source': 'local',
              'localPath': temp.path,
            }))['sessionId']
            as String;
    Future<Map<String, dynamic>> speak(int page) =>
        manager.extractPageSpeechText(<String, dynamic>{
          'sessionId': session,
          'pageIndex': page,
          'textSource': 'ocrOriginal',
        });

    expect((await speak(0))['text'], 'source');
    final Map<String, dynamic> translated = await manager.getPageImage(
      <String, dynamic>{
        'sessionId': session,
        'pageIndex': 0,
        'preferTranslation': true,
      },
    );
    expect(translated['translationError'], isNull);
    expect(translated['isTranslated'], isTrue);

    // A cancel left over from an earlier reader must not mute later speech.
    service.cancelBatch();
    expect((await speak(1))['text'], 'source');
  });

  test('every translation setting changes the in-memory and disk keys', () async {
    final File source = await File('${temp.path}/source').writeAsString('x');
    final ImageTranslationRequest real = ImageTranslationRequest(
      cacheKey: 'page',
      imagePath: source.path,
    );
    Future<(String, String)> keys() async => (
      service.configurationKey,
      (await service.persistentKeyForRequest(real))!,
    );
    final setting = imageTranslationSetting;
    final (String, String) original = await keys();
    final Map<String, void Function() Function()> changes =
        <String, void Function() Function()>{
          'target': () {
            final previous = setting.targetLanguage.value;
            setting.targetLanguage.value = 'another';
            return () => setting.targetLanguage.value = previous;
          },
          'engine': () {
            final previous = setting.translatorEngine.value;
            setting.translatorEngine.value = ImageTranslationEngine.values
                .firstWhere((value) => value != previous);
            return () => setting.translatorEngine.value = previous;
          },
          'model': () {
            final previous = setting.translatorModel.value;
            final local = setting.localModelId.value;
            setting.translatorModel.value = 'another-model';
            setting.localModelId.value = 'another-model';
            return () {
              setting.translatorModel.value = previous;
              setting.localModelId.value = local;
            };
          },
          'thinking prompt': () {
            final previous = setting.enableThinking.value;
            setting.enableThinking.value = !previous;
            return () => setting.enableThinking.value = previous;
          },
        };
    for (final MapEntry<String, void Function() Function()> change
        in changes.entries) {
      final void Function() restore = change.value();
      final (String, String) changed = await keys();
      restore();
      expect(changed.$1, isNot(original.$1), reason: change.key);
      expect(changed.$2, isNot(original.$2), reason: change.key);
    }
    expect(await keys(), original);
  });
}
