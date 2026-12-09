import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/engine/engine.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/inference/ctd_model_evidence.dart';
import 'package:jhentai/src/service/inference/ctd_onnx_inference_engine.dart';
import 'package:jhentai/src/service/inference/migan_model_evidence.dart';
import 'package:jhentai/src/service/inference/inpainting_inference_engine.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/ppocr_det_inference_engine.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

class _FakeInpaintEngine implements InpaintEngine {
  _FakeInpaintEngine({this.failure, this.outputBytes = const [1, 2, 3]});

  final String? failure;
  final List<int> outputBytes;
  List<PolygonMask> lastMasks = [];
  int calls = 0;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'onnx-migan-inpaint',
    kind: EngineKind.inpaint,
    displayName: 'fake inpaint',
    platforms: <EnginePlatform>{EnginePlatform.macos},
  );

  @override
  bool get isReady => true;

  @override
  EngineTask<String> inpaint(ImageProcessingRequest request) =>
      EngineTask<String>.start(
        operation: (EngineTaskContext context) async {
          calls++;
          if (failure != null) {
            throw EngineException(
              code: failure!,
              message: 'fake failure',
              engineId: descriptor.id,
            );
          }
          context.cancellation.throwIfCancelled();
          await request.outputPathFile.parent.create(recursive: true);
          lastMasks = request.polygonMasks;
          await request.outputPathFile.writeAsBytes(outputBytes, flush: true);
          return request.outputPath;
        },
      );
}

class _FakeDetectionEngine implements DetectionEngine {
  _FakeDetectionEngine({
    String id = 'ctd-detection',
    this.masks = const <PolygonMask>[],
  }) : descriptor = EngineDescriptor(
         id: id,
         kind: EngineKind.detection,
         displayName: 'fake $id',
         platforms: <EnginePlatform>{EnginePlatform.macos},
       );

  final List<PolygonMask> masks;
  int calls = 0;

  @override
  final EngineDescriptor descriptor;

  @override
  bool get isReady => true;

  @override
  EngineTask<DetectionResult> detect(EngineImageRequest request) =>
      EngineTask<DetectionResult>.start(
        operation: (EngineTaskContext context) async {
          calls++;
          context.cancellation.throwIfCancelled();
          return DetectionResult(regions: const [], polygonMasks: masks);
        },
      );
}

extension on ImageProcessingRequest {
  File get outputPathFile => File(outputPath);
}

PolygonMask _squareMask() => const PolygonMask(
  points: <EnginePoint>[
    EnginePoint(x: 1, y: 1),
    EnginePoint(x: 5, y: 1),
    EnginePoint(x: 5, y: 5),
    EnginePoint(x: 1, y: 5),
  ],
  confidence: 0.95,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('scanline masks clip off-page edges and union overlapping polygons', () {
    const triangle = PolygonMask(
      points: [
        EnginePoint(x: -2, y: -2),
        EnginePoint(x: 4, y: -2),
        EnginePoint(x: 4, y: 4),
      ],
    );
    final mask = rasterizeInpaintingMask(6, 6, [triangle, _squareMask()]);
    expect(mask.sublist(0, 6), [0, 0, 0, 0, 255, 255]);
    expect(mask.sublist(2 * 6, 3 * 6), [255, 0, 0, 0, 0, 255]);
    expect(mask.sublist(5 * 6), everyElement(255));
  });

  test(
    'embeds translated text and reuses the checked raster across readers',
    () async {
      final root = await Directory.systemTemp.createTemp('jh-embedded-test-');
      addTearDown(() => root.delete(recursive: true));
      final background = image.Image(width: 160, height: 120, numChannels: 4);
      image.fill(background, color: image.ColorRgba8(238, 238, 238, 255));
      final png = image.encodePng(background);
      final source = await File('${root.path}/source.png').writeAsBytes(png);
      const translatedMask = PolygonMask(
        points: [
          EnginePoint(x: 20, y: 25),
          EnginePoint(x: 60, y: 25),
          EnginePoint(x: 60, y: 35),
          EnginePoint(x: 20, y: 35),
        ],
      );
      const unrelatedMask = PolygonMask(
        points: [
          EnginePoint(x: 130, y: 100),
          EnginePoint(x: 150, y: 100),
          EnginePoint(x: 150, y: 110),
          EnginePoint(x: 130, y: 110),
        ],
      );
      final detector = _FakeDetectionEngine(
        masks: [translatedMask, unrelatedMask],
      );
      final inpainter = _FakeInpaintEngine(outputBytes: png);
      final registry = EngineRegistry(
        detectionEngine: detector,
        inpaintEngine: inpainter,
      );
      ImageInpaintingService open() =>
          ImageInpaintingService(registry: registry)
            ..setCacheDirectoryForTesting(Directory('${root.path}/cache'))
            ..setDisplayMode(
              ImageProcessingDisplayMode.repairedBackgroundEmbeddedText,
            );
      const translation = ImageTranslationResult(
        status: ImageTranslationStatus.success,
        imageWidth: 160,
        imageHeight: 120,
        translatedGroups: ['A full bubble'],
        blocks: [
          RecognizedTextBlock(
            text: 'Original',
            confidence: 1,
            left: 14,
            top: 19,
            width: 85,
            height: 38,
          ),
        ],
      );
      final service = open();
      final first = await service.detectAndRepair(
        requestKey: 'first',
        sourcePath: source.path,
        translation: translation,
      );
      expect(first.status, InpaintingStatus.success);
      expect(first.translatedImagePath, isNotNull, reason: first.errorCode);
      expect(inpainter.lastMasks, [translatedMask]);
      expect(service.displayPathFor('first'), first.translatedImagePath);
      expect(service.shouldDrawTranslationOverlay('first'), isFalse);
      final raster =
          image.decodePng(
            await File(first.translatedImagePath!).readAsBytes(),
          )!;
      expect((raster.width, raster.height), (160, 120));
      var changed = 0;
      for (final pixel in raster) {
        if (pixel.r != 238 || pixel.g != 238 || pixel.b != 238) {
          changed++;
          expect(pixel.x, inInclusiveRange(10, 102));
          expect(pixel.y, inInclusiveRange(16, 59));
        }
      }
      expect(changed, greaterThan(0));
      expect(await source.readAsBytes(), png);

      final restarted = open();
      final cached = await restarted.detectAndRepair(
        requestKey: 'second',
        sourcePath: source.path,
        translation: translation,
        cacheOnly: true,
      );
      expect(cached.fromCache, isTrue);
      expect(cached.translatedImagePath, first.translatedImagePath);
      final edited = await restarted.detectAndRepair(
        requestKey: 'edited',
        sourcePath: source.path,
        translation: translation.copyWith(translatedGroups: ['Edited words']),
      );
      expect(edited.translatedImagePath, isNot(cached.translatedImagePath));
      expect((detector.calls, inpainter.calls), (1, 1));
    },
  );

  test(
    'CTD adapter preserves polygon masks and projects compatibility boxes',
    () async {
      final CtdDetectionEngineAdapter adapter = CtdDetectionEngineAdapter(
        runner: (
          String path,
          EngineCancellationToken token,
          void Function(double) onProgress,
        ) async {
          token.throwIfCancelled();
          onProgress(1);
          return CtdDetectionOutput(polygonMasks: <PolygonMask>[_squareMask()]);
        },
      );

      final DetectionResult result =
          await adapter
              .detect(const EngineImageRequest(imagePath: 'page.png'))
              .future;

      expect(adapter.isReady, isTrue);
      expect(result.polygonMasks.single.points, hasLength(4));
      expect(result.regions.single.left, 1);
      expect(result.regions.single.top, 1);
      expect(result.regions.single.width, 4);
      expect(result.regions.single.height, 4);
    },
  );

  test(
    'an adapter without a CTD runtime remains explicitly unavailable',
    () async {
      final CtdDetectionEngineAdapter adapter = CtdDetectionEngineAdapter();
      expect(adapter.isReady, isFalse);
      await expectLater(
        adapter.detect(const EngineImageRequest(imagePath: 'page.png')).future,
        throwsA(
          isA<EngineException>().having(
            (EngineException error) => error.code,
            'code',
            'model_unavailable',
          ),
        ),
      );
      expect(CtdModelEvidence.modelArtifactPinned, isTrue);
      expect(CtdModelEvidence.nativeRuntimeVerified, isTrue);
    },
  );

  test('CTD segmentation becomes source-coordinate polygons, not boxes', () {
    final Float32List probabilities = Float32List(8 * 8);
    for (int y = 2; y <= 4; y++) {
      for (int x = 1; x <= 3; x++) {
        probabilities[y * 8 + x] = 0.9;
      }
    }
    // This active pixel is in the padded area and must be ignored.
    probabilities[7 * 8 + 7] = 1;

    final List<PolygonMask> masks = ctdPolygonsFromSegmentation(
      probabilities: probabilities,
      mapWidth: 8,
      mapHeight: 8,
      activeWidth: 6,
      activeHeight: 6,
      sourceWidth: 60,
      sourceHeight: 120,
      dilationRadius: 0,
      minimumPixels: 4,
    );

    expect(masks, hasLength(1));
    expect(masks.single.isValid, isTrue);
    expect(masks.single.points.length, greaterThanOrEqualTo(4));
    expect(masks.single.left, closeTo(10, 0.01));
    expect(masks.single.top, closeTo(40, 0.01));
    expect(masks.single.right, closeTo(30, 0.01));
    expect(masks.single.bottom, closeTo(80, 0.01));
  });

  test(
    'inpainting cache is independent and keeps the source hash unchanged',
    () async {
      final Directory root = await Directory.systemTemp.createTemp(
        'jhentai-ctd-inpainting-test-',
      );
      addTearDown(() => root.delete(recursive: true));
      final File source = File('${root.path}/source.bin');
      await source.writeAsBytes(<int>[7, 8, 9, 10], flush: true);
      final Directory cache = Directory('${root.path}/cache');
      final _FakeInpaintEngine fake = _FakeInpaintEngine();
      final EngineRegistry registry = EngineRegistry(inpaintEngine: fake);
      final ImageInpaintingService service = ImageInpaintingService(
        registry: registry,
      )..setCacheDirectoryForTesting(cache);

      final String originalHash = await source.sha256ForTest();
      final InpaintingResult first = await service.repair(
        requestKey: 'page-1',
        sourcePath: source.path,
        polygonMasks: <PolygonMask>[_squareMask()],
      );
      expect(first.status, InpaintingStatus.success);
      expect(first.outputPath, isNot(source.path));
      expect(await source.sha256ForTest(), originalHash);
      expect(await File(first.outputPath!).exists(), isTrue);

      final ImageInpaintingService restarted = ImageInpaintingService(
        registry: registry,
      )..setCacheDirectoryForTesting(cache);
      final InpaintingResult cached = await restarted.repair(
        requestKey: 'page-1',
        sourcePath: source.path,
        polygonMasks: <PolygonMask>[_squareMask()],
      );
      expect(cached.status, InpaintingStatus.success);
      expect(cached.fromCache, isTrue);
      expect(fake.calls, 1);

      restarted.setDisplayMode(
        ImageProcessingDisplayMode.repairedBackgroundEmbeddedText,
      );
      expect(restarted.displayPathFor('page-1'), cached.outputPath);
      restarted.setDisplayMode(ImageProcessingDisplayMode.translatedImage);
      expect(restarted.shouldDrawTranslationOverlay('page-1'), isTrue);
      final File translated = File('${root.path}/translated.png')
        ..writeAsBytesSync(<int>[4, 5, 6]);
      restarted.publishTranslatedImage('page-1', translated.path);
      expect(restarted.displayPathFor('page-1'), translated.path);
      expect(restarted.shouldDrawTranslationOverlay('page-1'), isFalse);

      await restarted.clearCache(requestKey: 'page-1');
      expect(await File(cached.outputPath!).exists(), isFalse);
      expect(await source.exists(), isTrue);
      expect(await source.sha256ForTest(), originalHash);
    },
  );

  test('production pipeline passes CTD polygons to MI-GAN', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'jhentai-ctd-migan-pipeline-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File source = File('${root.path}/source.bin')
      ..writeAsBytesSync(<int>[9, 8, 7]);
    final _FakeDetectionEngine detector = _FakeDetectionEngine(
      masks: <PolygonMask>[_squareMask()],
    );
    final _FakeInpaintEngine inpainter = _FakeInpaintEngine();
    final ImageInpaintingService service = ImageInpaintingService(
      registry: EngineRegistry(
        detectionEngine: detector,
        inpaintEngine: inpainter,
      ),
    )..setCacheDirectoryForTesting(Directory('${root.path}/cache'));

    final InpaintingResult result = await service.detectAndRepair(
      requestKey: 'page-1',
      sourcePath: source.path,
    );

    expect(result.status, InpaintingStatus.success);
    expect(detector.calls, 1);
    expect(inpainter.calls, 1);
    expect(result.outputPath, isNot(source.path));
    expect(await source.readAsBytes(), <int>[9, 8, 7]);
  });

  test('CTD with no text falls back without invoking MI-GAN', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'jhentai-ctd-no-text-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File source = File('${root.path}/source.bin')
      ..writeAsBytesSync(<int>[1]);
    final _FakeInpaintEngine inpainter = _FakeInpaintEngine();
    final ImageInpaintingService service = ImageInpaintingService(
      registry: EngineRegistry(
        detectionEngine: _FakeDetectionEngine(),
        inpaintEngine: inpainter,
      ),
    )..setCacheDirectoryForTesting(Directory('${root.path}/cache'));

    final InpaintingResult result = await service.detectAndRepair(
      requestKey: 'page-1',
      sourcePath: source.path,
    );

    expect(result.status, InpaintingStatus.failed);
    expect(result.errorCode, 'ctd_no_text');
    expect(result.fallbackToOverlay, isTrue);
    expect(inpainter.calls, 0);
  });

  test('inpainting failure explicitly falls back to overlay', () async {
    final Directory root = await Directory.systemTemp.createTemp(
      'jhentai-ctd-inpainting-failure-',
    );
    addTearDown(() => root.delete(recursive: true));
    final File source = File('${root.path}/source.bin')
      ..writeAsBytesSync(<int>[1, 2, 3]);
    final ImageInpaintingService service = ImageInpaintingService(
      registry: EngineRegistry(
        inpaintEngine: _FakeInpaintEngine(failure: 'native_failed'),
      ),
    )..setCacheDirectoryForTesting(Directory('${root.path}/cache'));

    final InpaintingResult result = await service.repair(
      requestKey: 'page-1',
      sourcePath: source.path,
      polygonMasks: <PolygonMask>[_squareMask()],
    );
    expect(result.status, InpaintingStatus.failed);
    expect(result.errorCode, 'native_failed');
    expect(result.fallbackToOverlay, isTrue);
    expect(await source.readAsBytes(), <int>[1, 2, 3]);
  });

  test('ModelScope MI-GAN manifest is pinned to the inspected artifact', () {
    final ModelDescriptor descriptor =
        OnnxModelCatalog().find(OnnxModelStore.miganInpaintManifestId)!;
    final ModelArtifactDescriptor artifact = descriptor.artifacts.single;
    expect(artifact.sizeBytes, MiganModelEvidence.artifactSizeBytes);
    expect(artifact.sha256, MiganModelEvidence.artifactSha256);
    expect(artifact.sources.single.url, MiganModelEvidence.artifactUrl);
    expect(descriptor.engineIds, contains('onnx-migan-inpaint'));
    expect(descriptor.licenseName, contains('metadata unset'));
    expect(descriptor.supportsImages, isFalse);
  });

  test('official CTD ONNX release is pinned as a runtime download', () {
    final ModelDescriptor descriptor =
        OnnxModelCatalog().find(OnnxModelStore.ctdDetectionManifestId)!;
    final ModelArtifactDescriptor artifact = descriptor.artifacts.single;
    expect(artifact.sizeBytes, CtdModelEvidence.artifactSizeBytes);
    expect(artifact.sha256, CtdModelEvidence.artifactSha256);
    expect(artifact.sources.single.url, CtdModelEvidence.artifactUrl);
    expect(descriptor.engineIds, contains('ctd-detection'));
    expect(descriptor.licenseName, contains('GPL-3.0-only'));
  });

  test('PP-OCRv6 det small standalone manifest is registered in catalog', () {
    final ModelDescriptor descriptor =
        OnnxModelCatalog().find(OnnxModelStore.ppocrDetDetectionManifestId)!;
    final ModelArtifactDescriptor artifact = descriptor.artifacts.single;
    expect(artifact.fileName, 'PP-OCRv6_det_small.onnx');
    expect(artifact.sizeBytes, 9929594);
    expect(descriptor.engineIds, contains('ppocr-v6-det-small'));
    expect(descriptor.licenseName, 'Apache-2.0');
  });

  test(
    'ppocrPolygonsFromProbabilityMap emits clamped polygons and filters low-score noise',
    () {
      final Float32List probabilities = Float32List(16 * 16);
      // High-confidence text component near bottom-right corner to verify clamping.
      for (int y = 10; y <= 14; y++) {
        for (int x = 10; x <= 15; x++) {
          probabilities[y * 16 + x] = 0.92;
        }
      }
      // Low-confidence noise below boxThreshold (0.5).
      for (int y = 1; y <= 2; y++) {
        for (int x = 1; x <= 3; x++) {
          probabilities[y * 16 + x] = 0.35;
        }
      }

      final List<PolygonMask> masks = ppocrPolygonsFromProbabilityMap(
        probabilities: probabilities,
        mapWidth: 16,
        mapHeight: 16,
        sourceWidth: 160,
        sourceHeight: 160,
      );

      expect(masks, hasLength(1));
      final PolygonMask mask = masks.single;
      expect(mask.isValid, isTrue);
      expect(mask.points, hasLength(4));
      for (final EnginePoint point in mask.points) {
        expect(point.x, inInclusiveRange(0, 160));
        expect(point.y, inInclusiveRange(0, 160));
      }
    },
  );

  test(
    'PP-OCRv6 det adapter wraps masks into DetectionResult and rejects invalid runner state',
    () async {
      final PpocrDetDetectionEngineAdapter unready =
          PpocrDetDetectionEngineAdapter();
      expect(unready.isReady, isFalse);

      final PpocrDetDetectionEngineAdapter adapter =
          PpocrDetDetectionEngineAdapter(
            runner: (
              String path,
              EngineCancellationToken token,
              void Function(double) onProgress,
            ) async {
              token.throwIfCancelled();
              onProgress(1);
              return CtdDetectionOutput(
                polygonMasks: <PolygonMask>[_squareMask()],
              );
            },
          );

      final DetectionResult result =
          await adapter
              .detect(const EngineImageRequest(imagePath: 'page.png'))
              .future;
      expect(adapter.isReady, isTrue);
      expect(adapter.descriptor.id, 'ppocr-v6-det-small');
      expect(result.polygonMasks, hasLength(1));
      expect(result.regions.single.width, 4);
    },
  );

  test(
    'ImageInpaintingService dispatches to ppocr-v6-det-small when selected',
    () async {
      final InpaintingDetectionEngine previous =
          imageTranslationSetting.inpaintingDetectionEngine.value;
      addTearDown(
        () =>
            imageTranslationSetting.inpaintingDetectionEngine.value = previous,
      );
      imageTranslationSetting.inpaintingDetectionEngine.value =
          InpaintingDetectionEngine.ppocrV6DetSmall;

      final Directory root = await Directory.systemTemp.createTemp(
        'jhentai-ppocr-det-pipeline-',
      );
      addTearDown(() => root.delete(recursive: true));
      final File source = File('${root.path}/source.bin')
        ..writeAsBytesSync(<int>[5, 6, 7]);
      final _FakeDetectionEngine ctdDetector = _FakeDetectionEngine(
        id: 'ctd-detection',
        masks: <PolygonMask>[_squareMask()],
      );
      final _FakeDetectionEngine ppocrDetector = _FakeDetectionEngine(
        id: 'ppocr-v6-det-small',
        masks: <PolygonMask>[_squareMask()],
      );
      final _FakeInpaintEngine inpainter = _FakeInpaintEngine();
      final ImageInpaintingService service = ImageInpaintingService(
        registry: EngineRegistry(
          detectionEngine: ctdDetector,
          ppocrDetDetectionEngine: ppocrDetector,
          inpaintEngine: inpainter,
        ),
      )..setCacheDirectoryForTesting(Directory('${root.path}/cache'));

      final InpaintingResult result = await service.detectAndRepair(
        requestKey: 'page-ppocr',
        sourcePath: source.path,
      );

      expect(result.status, InpaintingStatus.success);
      expect(ctdDetector.calls, 0);
      expect(ppocrDetector.calls, 1);
      expect(inpainter.calls, 1);
    },
  );
}

extension on File {
  Future<String> sha256ForTest() async =>
      (await sha256.bind(openRead()).first).toString();
}
