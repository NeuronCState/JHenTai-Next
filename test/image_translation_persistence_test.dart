import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

void main() {
  late Directory temporaryDirectory;
  late File sourceImage;

  setUp(() async {
    pathService.tempDir = Directory.systemTemp;
    temporaryDirectory = await Directory.systemTemp.createTemp(
      'jh-image-translation-persistence',
    );
    sourceImage = File('${temporaryDirectory.path}/source.img');
    await sourceImage.writeAsBytes(<int>[1, 2, 3, 4, 5, 6]);
  });

  tearDown(() async {
    await temporaryDirectory.delete(recursive: true);
  });

  test(
    'context overlay rehydrates after viewport release and cache eviction',
    () async {
      final service = ImageTranslationService();
      service.setTranslationCacheDirectoryForTesting(temporaryDirectory);
      final request = ImageTranslationRequest(
        cacheKey: 'context-page',
        imagePath: sourceImage.path,
      );
      final sourceKey = (await service.persistentKeyForRequest(request))!;
      const persisted = ImageTranslationResult(
        status: ImageTranslationStatus.success,
        sourceText: 'source',
        translatedText: 'context translation',
      );
      await service.writePersistentResultForKey('context-key', persisted);
      await service.registerContextHydrationKey(sourceKey, 'context-key');
      service.publishResult(request.cacheKey, persisted);
      service.releaseInMemoryResult(request.cacheKey);
      expect(
        service.resultFor(request.cacheKey).status,
        ImageTranslationStatus.idle,
      );
      expect(await service.hydrateResult(request), isTrue);
      expect(
        service.resultFor(request.cacheKey).translatedText,
        'context translation',
      );
      for (int i = 0; i <= ImageTranslationService.maxCachedResults; i++) {
        service.publishResult('other-$i', persisted);
      }
      expect(
        service.resultFor(request.cacheKey).status,
        ImageTranslationStatus.idle,
      );
      expect(await service.hydrateResult(request), isTrue);
      final previousTarget = imageTranslationSetting.targetLanguage.value;
      try {
        imageTranslationSetting.targetLanguage.value = 'different-target';
        service.releaseInMemoryResult(request.cacheKey);
        expect(
          await service.hydrateResult(request),
          isFalse,
          reason:
              'a changed translation setting must not use the context alias',
        );
      } finally {
        imageTranslationSetting.targetLanguage.value = previousTarget;
      }
      final reopened = ImageTranslationService();
      reopened.setTranslationCacheDirectoryForTesting(temporaryDirectory);
      expect(await reopened.hydrateResult(request), isTrue);
      expect(
        reopened.resultFor(request.cacheKey).translatedText,
        'context translation',
      );
      await reopened.writePersistentResultForRequest(
        request,
        const ImageTranslationResult(
          status: ImageTranslationStatus.success,
          translatedText: 'new single-page translation',
        ),
      );
      reopened.releaseInMemoryResult(request.cacheKey);
      expect(await reopened.hydrateResult(request), isTrue);
      expect(
        reopened.resultFor(request.cacheKey).translatedText,
        'new single-page translation',
      );
      await sourceImage.writeAsBytes([9, 8, 7]);
      service.releaseInMemoryResult(request.cacheKey);
      expect(
        await service.hydrateResult(request),
        isFalse,
        reason: 'changed source bytes must not use a previous context alias',
      );
    },
  );

  test(
    'persistent translation hydrates from bytes read from a real file',
    () async {
      final ImageTranslationService service = ImageTranslationService();
      service.setTranslationCacheDirectoryForTesting(temporaryDirectory);
      final ImageTranslationRequest request = ImageTranslationRequest(
        cacheKey: 'page-1',
        imagePath: sourceImage.path,
      );
      const ImageTranslationResult persisted = ImageTranslationResult(
        status: ImageTranslationStatus.success,
        sourceText: 'source',
        translatedText: 'translated',
        translatedGroups: <String>['完整的一句译文。'],
        mergeTextBlocks: false,
        blocks: <RecognizedTextBlock>[
          RecognizedTextBlock(text: 'source', confidence: 0.99),
        ],
        imageWidth: 10,
        imageHeight: 20,
      );

      await service.writePersistentResultForRequest(request, persisted);
      service.removeResult(request.cacheKey);

      expect(await service.hydrateResult(request), isTrue);
      final ImageTranslationResult hydrated = service.resultFor(
        request.cacheKey,
      );
      expect(hydrated.status, ImageTranslationStatus.success);
      expect(hydrated.translatedText, 'translated');
      expect(hydrated.translatedGroups, equals(<String>['完整的一句译文。']));
      expect(hydrated.mergeTextBlocks, isFalse);
      expect(hydrated.fromCache, isTrue);
    },
  );

  test(
    'cached recognition does not throw while releasing source bytes',
    () async {
      final ImageTranslationService service = ImageTranslationService();
      service.setTranslationCacheDirectoryForTesting(temporaryDirectory);
      final ImageTranslationRequest request = ImageTranslationRequest(
        cacheKey: 'page-2',
        imagePath: sourceImage.path,
      );
      await service.writePersistentResultForRequest(
        request,
        const ImageTranslationResult(
          status: ImageTranslationStatus.success,
          sourceText: 'cached source',
          translatedText: 'cached translation',
        ),
      );

      expect(await service.recognizeImage(request), isNull);
      final ImageTranslationResult result = service.resultFor(request.cacheKey);
      expect(result.status, ImageTranslationStatus.success);
      expect(result.fromCache, isTrue);
    },
  );
}
