import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/inference/onnx_super_resolution_engine.dart';

void main() {
  test('extractPaddedTile outputs fixed adaptive square (224 / 432) with edge replication', () {
    // Small image (50x70) — all 4 borders must clamp/replicate to edge pixels.
    final image.Image small = image.Image(width: 50, height: 70, numChannels: 4);
    for (int y = 0; y < small.height; y++) {
      for (int x = 0; x < small.width; x++) {
        small.setPixelRgba(x, y, x * 5, y * 3, 128, 255);
      }
    }

    final int expectedSize = OnnxSuperResolutionInferenceEngine.tileInputSize;
    expect(expectedSize == 432 || expectedSize == 224, isTrue);

    final image.Image mobileTile =
        OnnxSuperResolutionInferenceEngine.extractPaddedTile(
          small,
          originX: -16,
          originY: -16,
          tileSize: 224,
        );
    expect(mobileTile.width, 224);
    expect(mobileTile.height, 224);
    expect(mobileTile.getPixel(0, 0).r, 0);
    expect(mobileTile.getPixel(0, 0).b, 128);
    expect(mobileTile.getPixel(26, 36).r, 50); // (10 + 16, 20 + 16)
    expect(mobileTile.getPixel(223, 223).r, 49 * 5);
    expect(mobileTile.getPixel(223, 223).g, 69 * 3);

    final image.Image desktopTile =
        OnnxSuperResolutionInferenceEngine.extractPaddedTile(
          small,
          originX: -24,
          originY: -24,
          tileSize: 432,
        );
    expect(desktopTile.width, 432);
    expect(desktopTile.height, 432);
    expect(desktopTile.getPixel(0, 0).b, 128);
    expect(desktopTile.getPixel(431, 431).r, 49 * 5);
    expect(desktopTile.getPixel(431, 431).g, 69 * 3);
  });

  test('engine supports x2 and x4 model scales and rejects mismatch', () async {
    final OnnxRuntime runtime = OnnxRuntime(log: noopOnnxRuntimeLog);
    final OnnxSuperResolutionInferenceEngine engineX2 =
        OnnxSuperResolutionInferenceEngine(
          runtime: runtime,
          providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
          model: const OnnxSuperResolutionModelInfo(
            modelPath: '/tmp/fake_x2.onnx',
            fingerprint: 'fake-x2',
            scale: 2,
          ),
        );
    expect(engineX2.displayName, 'ONNX · Super-Resolution x2');
    await expectLater(
      () => engineX2.upscale(
        inputPath: '/tmp/in.png',
        outputPath: '/tmp/out.png',
        scale: 4,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          contains('x2'),
        ),
      ),
    );

    final OnnxSuperResolutionInferenceEngine engineX4 =
        OnnxSuperResolutionInferenceEngine(
          runtime: runtime,
          providerResolver: () => const <ort.OrtProvider>[ort.OrtProvider.CPU],
          model: const OnnxSuperResolutionModelInfo(
            modelPath: '/tmp/fake_x4.onnx',
            fingerprint: 'fake-x4',
          ),
        );
    expect(engineX4.displayName, 'ONNX · Super-Resolution x4');
    await expectLater(
      () => engineX4.upscale(
        inputPath: '/tmp/in.png',
        outputPath: '/tmp/out.png',
        scale: 2,
      ),
      throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          contains('x4'),
        ),
      ),
    );
  });

  test('OnnxModelStore.superResolutionScaleFor resolves configured scale', () {
    expect(
      OnnxModelStore.instance.superResolutionScaleFor(
        OnnxModelStore.superResolutionManifestId,
      ),
      4,
    );
    expect(
      OnnxModelStore.instance.superResolutionScaleFor(
        OnnxModelStore.spanX4ManifestId,
      ),
      4,
    );
    expect(
      OnnxModelStore.instance.superResolutionScaleFor('unknown-id'),
      4,
    );
  });
}
