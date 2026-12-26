import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/inference_task.dart';
import 'package:jhentai/src/service/inference/native_image_decoder.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/inference/onnx_super_resolution_engine.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:path/path.dart' as p;
import 'package:swipelab_webp/swipelab_webp.dart';

import 'smoke_helpers.dart';

void registerSrAndMediaSmokeTests(Directory Function() getTempDir) {
  test('Native WebP q80 encode + Apple CGImageSource decode & downscale', () async {
    final Directory tempDir = getTempDir();
    const int width = 256;
    const int height = 192;
    final Uint8List rgba = Uint8List(width * height * 4);
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final int idx = (y * width + x) * 4;
        final bool checker = ((x ~/ 16) + (y ~/ 16)).isEven;
        rgba[idx] = checker ? (x & 0xff) : (255 - (x & 0xff));
        rgba[idx + 1] = (y * 255 ~/ height) & 0xff;
        rgba[idx + 2] = checker ? 200 : 40;
        rgba[idx + 3] = 255;
      }
    }

    final Stopwatch sw = Stopwatch()..start();
    final Uint8List? webp = WebPEncoder.encodeRgba(
      rgba: rgba,
      width: width,
      height: height,
      quality: 80.0,
    );
    expect(webp, isNotNull);
    expect(isValidWebp(webp!), isTrue);

    final String webpPath = p.join(tempDir.path, 'sample.webp');
    await File(webpPath).writeAsBytes(webp, flush: true);

    if (Platform.isMacOS || Platform.isIOS) {
      const MethodChannel decoder = MethodChannel(
        'jhentai/native_image_decoder',
      );
      final Map<Object?, Object?>? resp = await decoder
          .invokeMethod<Map<Object?, Object?>>('decodeRgb', <String, dynamic>{
            'path': webpPath,
            'maxLongEdge': 128,
          });
      sw.stop();
      expect(resp, isNotNull);
      expect((resp!['width'] as num?)?.toInt(), 128);
      expect((resp['height'] as num?)?.toInt(), 96);
      expect((resp['originalWidth'] as num?)?.toInt(), width);
      expect((resp['originalHeight'] as num?)?.toInt(), height);
      final Uint8List rgb = resp['rgb'] as Uint8List;
      expect(rgb.length, 128 * 96 * 3);
      // ignore: avoid_print
      print(
        '[SMOKE] WebP q80 + CGImageSource: elapsed=${sw.elapsedMilliseconds}ms '
        'encoded=${webp.length}B decoded=${resp['width']}x${resp['height']} '
        'from ${resp['originalWidth']}x${resp['originalHeight']}',
      );
    }

    final Stopwatch skiaSw = Stopwatch()..start();
    final skiaDecoded = await decodeRgbFast(webp, maxLongEdge: 128);
    skiaSw.stop();
    expect(skiaDecoded, isNotNull);
    expect(skiaDecoded!.width, 128);
    expect(skiaDecoded.height, 96);
    expect(skiaDecoded.originalWidth, width);
    expect(skiaDecoded.originalHeight, height);
    expect(skiaDecoded.rgb.length, 128 * 96 * 3);
    // ignore: avoid_print
    print(
      '[SMOKE] Skia decodeRgbFast: elapsed=${skiaSw.elapsedMilliseconds}ms '
      'decoded=${skiaDecoded.width}x${skiaDecoded.height} '
      'from ${skiaDecoded.originalWidth}x${skiaDecoded.originalHeight}',
    );
  });

  test(
    'ONNX SR adaptive tile sizing, maxOutputLongEdge cap & cancellation',
    () async {
      final Directory tempDir = getTempDir();
      final bool isMobile = Platform.isIOS || Platform.isAndroid;
      final int s2 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(2);
      final int s4 = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(4);
      expect(s2, isMobile ? 224 : 544);
      expect(s4, isMobile ? 224 : 320);

      final img.Image canvas = img.Image(width: 240, height: 180, numChannels: 3);
      for (int y = 0; y < 180; y++) {
        for (int x = 0; x < 240; x++) {
          final bool dark = ((x ~/ 24) + (y ~/ 24)).isEven;
          canvas.setPixelRgb(
            x,
            y,
            dark ? 30 : 230,
            (y * 255 ~/ 180) & 0xff,
            (x * 255 ~/ 240) & 0xff,
          );
        }
      }
      final String pngPath = p.join(tempDir.path, 'sr_cap_input.png');
      await File(pngPath).writeAsBytes(img.encodePng(canvas), flush: true);

      // 1. Pre-cancelled token aborts before running any tile.
      int tileCalls = 0;
      final InferenceCancellationToken preCancelled = InferenceCancellationToken()
        ..cancel('pre-cancel');
      final OnnxSuperResolutionInferenceEngine cancelEngine =
          OnnxSuperResolutionInferenceEngine(
        runtime: OnnxRuntime.instance,
        providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
        model: const OnnxSuperResolutionModelInfo(
          modelPath: 'unused.onnx',
          fingerprint: 'unused',
          scale: 2,
        ),
        tileRunnerOverride: (Float32List input, int size) async {
          tileCalls++;
          return Float32List(size * 2 * size * 2 * 3);
        },
      );
      await expectLater(
        cancelEngine.upscale(
          inputPath: pngPath,
          outputPath: p.join(tempDir.path, 'pre_cancelled.webp'),
          scale: 2,
          cancellationToken: preCancelled,
        ),
        throwsA(isA<InferenceCancelledException>()),
      );
      expect(tileCalls, 0);

      // 2. Mid-run cancellation aborts cleanly during tile execution.
      final InferenceCancellationToken midToken = InferenceCancellationToken();
      final OnnxSuperResolutionInferenceEngine midEngine =
          OnnxSuperResolutionInferenceEngine(
        runtime: OnnxRuntime.instance,
        providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
        model: const OnnxSuperResolutionModelInfo(
          modelPath: 'unused.onnx',
          fingerprint: 'unused',
          scale: 2,
        ),
        tileRunnerOverride: (Float32List input, int size) async {
          midToken.cancel('mid-run-cancel');
          return Float32List(size * 2 * size * 2 * 3);
        },
      );
      await expectLater(
        midEngine.upscale(
          inputPath: pngPath,
          outputPath: p.join(tempDir.path, 'mid_cancelled.webp'),
          scale: 2,
          cancellationToken: midToken,
        ),
        throwsA(isA<InferenceCancelledException>()),
      );

      // 3. maxOutputLongEdge cap scales working input so output stays bounded.
      final String cappedOut = p.join(tempDir.path, 'sr_capped.webp');
      final OnnxSuperResolutionInferenceEngine capEngine =
          OnnxSuperResolutionInferenceEngine(
        runtime: OnnxRuntime.instance,
        providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
        model: const OnnxSuperResolutionModelInfo(
          modelPath: 'stub.onnx',
          fingerprint: 'stub-cap',
          scale: 2,
        ),
        tileRunnerOverride: (Float32List input, int size) async {
          final int outSide = size * 2;
          final Float32List out = Float32List(outSide * outSide * 3);
          out.fillRange(0, out.length, 0.5);
          return out;
        },
      );
      await capEngine.upscale(
        inputPath: pngPath,
        outputPath: cappedOut,
        scale: 2,
        maxOutputLongEdge: 240,
      );
      final Uint8List cappedBytes = await File(cappedOut).readAsBytes();
      expect(isValidWebp(cappedBytes), isTrue);
      final img.Image? decoded = img.decodeWebP(cappedBytes);
      expect(decoded, isNotNull);
      expect(decoded!.width, 240);
      expect(decoded.height, 180);
      // ignore: avoid_print
      print(
        '[SMOKE] SR tile/cap/cancel: s2=$s2 s4=$s4 '
        'capped=${decoded.width}x${decoded.height}',
      );
    },
  );

  test(
    'ONNX Super-Resolution real installed models (2x/4x or stub fallback) & UI loop',
    () async {
      final Directory tempDir = getTempDir();
      OnnxModelStore.instance.rootOverride = null;
      await pathService.doInitBean();

      final bool ok = await OnnxRuntime.instance.initialize();
      expect(ok, isTrue);

      const int srcW = 240;
      const int srcH = 180;
      final img.Image canvas = img.Image(
        width: srcW,
        height: srcH,
        numChannels: 3,
      );
      for (int y = 0; y < srcH; y++) {
        for (int x = 0; x < srcW; x++) {
          final bool dark = ((x ~/ 24) + (y ~/ 24)).isEven;
          canvas.setPixelRgb(
            x,
            y,
            dark ? 30 : 230,
            (y * 255 ~/ srcH) & 0xff,
            (x * 255 ~/ srcW) & 0xff,
          );
        }
      }
      final String pngPath = p.join(tempDir.path, 'sr_input.png');
      await File(pngPath).writeAsBytes(img.encodePng(canvas), flush: true);

      final List<OnnxModelManifest> allSr =
          OnnxModelStore.instance.manifestsOfKind('superResolution');
      final List<OnnxModelManifest> selected = <OnnxModelManifest>[];
      for (final String preferredId in const <String>[
        'span-hfa2k-x2',
        'plksr-nomoswebphoto-x4',
        'span-x4-nomosuni',
      ]) {
        final OnnxModelManifest? m = OnnxModelStore.instance.manifestOf(
          preferredId,
        );
        if (m != null &&
            OnnxModelStore.instance.isManifestDownloaded(m.id) &&
            !selected.any((OnnxModelManifest e) => e.scale == m.scale)) {
          selected.add(m);
        }
      }
      for (final OnnxModelManifest m in allSr) {
        if (selected.length >= 2) {
          break;
        }
        if (OnnxModelStore.instance.isManifestDownloaded(m.id) &&
            !selected.any((OnnxModelManifest e) => e.scale == m.scale)) {
          selected.add(m);
        }
      }

      if (selected.isEmpty) {
        // ignore: avoid_print
        print(
          '[SMOKE] No local SR model downloaded; running stub tileRunner '
          'verification for x2 and x4.',
        );
        for (final int scale in const <int>[2, 4]) {
          final int tileInput =
              OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(scale);
          final String outPath = p.join(tempDir.path, 'sr_stub_x$scale.webp');
          final OnnxSuperResolutionInferenceEngine stubEngine =
              OnnxSuperResolutionInferenceEngine(
            runtime: OnnxRuntime.instance,
            providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
            model: OnnxSuperResolutionModelInfo(
              modelPath: 'stub.onnx',
              fingerprint: 'stub-x$scale',
              scale: scale,
            ),
            tileRunnerOverride: (Float32List input, int size) async {
              expect(size, tileInput);
              final int outSide = size * scale;
              final Float32List out = Float32List(outSide * outSide * 3);
              out.fillRange(0, out.length, 0.5);
              return out;
            },
          );
          await stubEngine.upscale(
            inputPath: pngPath,
            outputPath: outPath,
            scale: scale,
          );
          final Uint8List outBytes = await File(outPath).readAsBytes();
          expect(isValidWebp(outBytes), isTrue);
          final img.Image? decoded = img.decodeWebP(outBytes);
          expect(decoded, isNotNull);
          expect(decoded!.width, srcW * scale);
          expect(decoded.height, srcH * scale);
        }
        return;
      }

      final List<ort.OrtProvider> avail =
          OnnxRuntime.instance.availableProviders;
      final bool hasCoreMl = avail.contains(ort.OrtProvider.CORE_ML);
      final List<ort.OrtProvider> providers = hasCoreMl
          ? <ort.OrtProvider>[ort.OrtProvider.CORE_ML, ort.OrtProvider.CPU]
          : <ort.OrtProvider>[ort.OrtProvider.CPU];
      final String cacheDir = p.join(tempDir.path, 'coreml-cache');

      for (final OnnxModelManifest manifest in selected) {
        final int scale = manifest.scale;
        final String? modelPath =
            OnnxModelStore.instance.filePath(manifest.id, 'model');
        expect(modelPath, isNotNull);
        final int tileInput =
            OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(scale);
        final InferenceSessionSafetyConfig safetyConfig =
            InferenceProviderPolicy.sessionConfig(
          backend: hasCoreMl ? 'coreml' : 'cpu',
          maxInputPixels: tileInput * tileInput,
          memoryBudgetBytes: 512 * 1024 * 1024,
          inputShape: <int>[1, 3, tileInput, tileInput],
          requireStaticShapes: hasCoreMl,
          coreMlCacheDir: hasCoreMl ? cacheDir : null,
        );
        final OnnxSuperResolutionInferenceEngine engine =
            OnnxSuperResolutionInferenceEngine(
          runtime: OnnxRuntime.instance,
          providerResolver: () => providers,
          model: OnnxSuperResolutionModelInfo(
            modelPath: modelPath!,
            fingerprint: manifest.fingerprint,
            scale: scale,
          ),
          safetyConfig: safetyConfig,
        );
        final String outPath = p.join(tempDir.path, 'sr_${manifest.id}.webp');
        int ticks = 0;
        final Timer uiProbe = Timer.periodic(
          const Duration(milliseconds: 20),
          (_) => ticks++,
        );
        final Stopwatch sw = Stopwatch()..start();
        try {
          await engine.upscale(
            inputPath: pngPath,
            outputPath: outPath,
            scale: scale,
          );
        } finally {
          sw.stop();
          uiProbe.cancel();
        }
        final Uint8List outBytes = await File(outPath).readAsBytes();
        expect(isValidWebp(outBytes), isTrue);
        final img.Image? decoded = img.decodeWebP(outBytes);
        expect(decoded, isNotNull);
        expect(decoded!.width, srcW * scale);
        expect(decoded.height, srcH * scale);
        expect(ticks, greaterThan(0));
        // ignore: avoid_print
        print(
          '[SMOKE] SR ${manifest.id} (x$scale, tile=$tileInput): '
          'elapsed=${sw.elapsedMilliseconds}ms '
          'size=${(outBytes.length / 1024).toStringAsFixed(1)}KB '
          'out=${decoded.width}x${decoded.height} uiTicks=$ticks',
        );
      }
    },
    timeout: const Timeout(Duration(seconds: 180)),
  );
}
