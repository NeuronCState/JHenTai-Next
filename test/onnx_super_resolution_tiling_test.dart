import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/inference/onnx_super_resolution_engine.dart';
import 'package:jhentai/src/service/inference/onnx_super_resolution_raster.dart';

/// Identity "model": nearest-neighbour upsampling of the planar tile.
SuperResolutionTileRunner _nearest(int scale) => (
  Float32List input,
  int size,
) async {
  final int side = size * scale;
  final Float32List out = Float32List(side * side * 3);
  for (int c = 0; c < 3; c++) {
    for (int y = 0; y < side; y++) {
      for (int x = 0; x < side; x++) {
        out[c * side * side + y * side + x] =
            input[c * size * size + (y ~/ scale) * size + x ~/ scale];
      }
    }
  }
  return out;
};

image.Image _noise(int width, int height, {int channels = 3}) {
  final math.Random random = math.Random(width * 1000 + height);
  final image.Image result = image.Image(
    width: width,
    height: height,
    numChannels: channels,
  );
  for (final image.Pixel p in result) {
    p
      ..r = random.nextInt(256)
      ..g = random.nextInt(256)
      ..b = random.nextInt(256);
    if (channels == 4) p.a = random.nextInt(256);
  }
  return result;
}

/// Reference: exact area average of the nearest-neighbour upscale of [source],
/// computed per destination pixel with no knowledge of tiles or strips.
int _expected(
  image.Image source,
  int scale,
  int width,
  int height,
  int x,
  int y,
  int channel,
) {
  final int fullW = source.width * scale;
  final int fullH = source.height * scale;
  int sum = 0;
  for (int sy = y * fullH ~/ height; sy * height < (y + 1) * fullH; sy++) {
    final int wy =
        math.min((sy + 1) * height, (y + 1) * fullH) -
        math.max(sy * height, y * fullH);
    for (int sx = x * fullW ~/ width; sx * width < (x + 1) * fullW; sx++) {
      final int wx =
          math.min((sx + 1) * width, (x + 1) * fullW) -
          math.max(sx * width, x * fullW);
      final image.Pixel p = source.getPixel(sx ~/ scale, sy ~/ scale);
      sum += p[channel].toInt() * wx * wy;
    }
  }
  return (sum + fullW * fullH ~/ 2) ~/ (fullW * fullH);
}

Future<SuperResolutionRaster> _stitch(
  image.Image source, {
  int scale = 4,
  int maxPixels = 1 << 30,
}) => OnnxSuperResolutionInferenceEngine.stitchTiles(
  source: SuperResolutionPixels.fromImage(source),
  scale: scale,
  tileCore: 16,
  tileOverlap: 4,
  maxOutputPixels: maxPixels,
  runner: _nearest(scale),
);

int _at(SuperResolutionRaster raster, int x, int y, int channel) =>
    raster.scanlines[y * (1 + raster.width * 4) + 1 + x * 4 + channel];

void _expectMatches(
  image.Image source,
  SuperResolutionRaster raster,
  int scale,
) {
  for (int y = 0; y < raster.height; y++) {
    for (int x = 0; x < raster.width; x++) {
      for (int c = 0; c < 3; c++) {
        final int want = _expected(
          source,
          scale,
          raster.width,
          raster.height,
          x,
          y,
          c,
        );
        if (_at(raster, x, y, c) != want) {
          fail('pixel ($x,$y,$c): ${_at(raster, x, y, c)} != $want');
        }
      }
      expect(_at(raster, x, y, 3), 255);
    }
  }
}

void main() {
  // Sizes: smaller than one tile, one exact tile, partial border tiles.
  for (final (int w, int h) in <(int, int)>[
    (5, 3),
    (1, 1),
    (16, 16),
    (37, 29),
    (48, 33),
  ]) {
    for (final int scale in <int>[2, 4]) {
      test('identity stitching is pixel exact ${w}x$h x$scale', () async {
        final image.Image source = _noise(w, h);
        final SuperResolutionRaster raster = await _stitch(
          source,
          scale: scale,
        );
        expect((raster.width, raster.height), (w * scale, h * scale));
        _expectMatches(source, raster, scale);
      });
    }

    test('downscaled stitching is the exact area average ${w}x$h', () async {
      final image.Image source = _noise(w, h);
      final int cap = math.max(4, w * h * 16 * 3 ~/ 7);
      final SuperResolutionRaster raster = await _stitch(
        source,
        maxPixels: cap,
      );
      expect(raster.width * raster.height, lessThanOrEqualTo(cap));
      expect(raster.width, lessThan(w * 4));
      _expectMatches(source, raster, 4);
    });
  }

  test('output smaller than the source is still an exact area average', () async {
    final image.Image source = _noise(41, 23);
    final SuperResolutionRaster raster = await _stitch(source, maxPixels: 200);
    expect(raster.width, lessThan(41));
    _expectMatches(source, raster, 4);
  });

  test('a mobile x4 page fits the 16 Mi pixel budget and keeps its ratio', () {
    const int cap = 16 * 1024 * 1024;
    final ({int width, int height}) size = outputSizeFor(5120, 7200, cap);
    expect(size.width * size.height, lessThanOrEqualTo(cap));
    expect(size.width * size.height, greaterThan(cap * 0.999));
    expect(size.width / size.height, closeTo(1280 / 1800, 0.001));
    expect(outputSizeFor(4096, 4096, cap), (width: 4096, height: 4096));
  });

  test('source alpha is resized onto the output', () async {
    final image.Image source = image.Image(width: 8, height: 8, numChannels: 4);
    for (final image.Pixel p in source) {
      p.setRgba(10, 20, 30, p.x < 4 ? 0 : 200);
    }
    for (final int cap in <int>[1 << 30, 400]) {
      final SuperResolutionRaster raster = await _stitch(
        source,
        maxPixels: cap,
      );
      final int bottom = raster.height - 1;
      expect(_at(raster, 0, 0, 3), 0);
      expect(_at(raster, 0, bottom, 3), 0);
      expect(_at(raster, raster.width - 1, 0, 3), 200);
      expect(_at(raster, raster.width - 1, bottom, 3), 200);
      expect(_at(raster, 0, 0, 0), 10);
    }
  });

  test('grey, grey-alpha, palette and 16-bit sources are normalised', () {
    final image.Image grey = image.Image(width: 2, height: 1, numChannels: 1)
      ..setPixelR(0, 0, 90)
      ..setPixelR(1, 0, 180);
    final SuperResolutionPixels g = SuperResolutionPixels.fromImage(
      image.decodePng(image.encodePng(grey))!,
    );
    expect(g.rgb, <int>[90, 90, 90, 180, 180, 180]);
    expect(g.alpha, isNull);

    final image.Image greyAlpha = image.Image(
      width: 1,
      height: 1,
      numChannels: 2,
    );
    greyAlpha.data!.toUint8List().setAll(0, <int>[70, 128]);
    final SuperResolutionPixels ga = SuperResolutionPixels.fromImage(greyAlpha);
    expect(ga.rgb, <int>[70, 70, 70]);
    expect(ga.alpha, isNotNull);

    final image.Image palette = image.Image(
      width: 1,
      height: 1,
      numChannels: 3,
      withPalette: true,
    );
    palette.palette!.setRgb(7, 1, 2, 3);
    palette.getPixel(0, 0).index = 7;
    expect(SuperResolutionPixels.fromImage(palette).rgb, <int>[1, 2, 3]);

    final image.Image deep = image.Image(
      width: 1,
      height: 1,
      format: image.Format.uint16,
      numChannels: 3,
    )..setPixelRgb(0, 0, 65535, 32896, 0);
    expect(SuperResolutionPixels.fromImage(deep).rgb, <int>[255, 128, 0]);
  });

  test('file pipeline writes a capped PNG that decodes', () async {
    final Directory temp = await Directory.systemTemp.createTemp('jh-sr');
    addTearDown(() => temp.delete(recursive: true));
    final String input = '${temp.path}/in.png';
    final String output = '${temp.path}/out.png';
    await File(input).writeAsBytes(image.encodePng(_noise(40, 60)));
    final OnnxSuperResolutionInferenceEngine engine =
        OnnxSuperResolutionInferenceEngine(
          runtime: OnnxRuntime(log: noopOnnxRuntimeLog),
          providerResolver: () => const <ort.OrtProvider>[],
          model: const OnnxSuperResolutionModelInfo(
            modelPath: 'unused',
            fingerprint: 'unused',
          ),
          tileRunnerOverride: _nearest(4),
          maxOutputPixelsOverride: 9600,
        );

    await engine.upscale(inputPath: input, outputPath: output, scale: 4);

    final image.Image result = image.decodePng(
      await File(output).readAsBytes(),
    )!;
    expect((result.width, result.height), (80, 120));
  });

  test('extractPaddedTile outputs fixed adaptive square (224 / 432) with edge replication', () {
    // Small image (50x70) — all 4 borders must clamp/replicate to edge pixels.
    final image.Image small = image.Image(width: 50, height: 70, numChannels: 4);
    for (int y = 0; y < small.height; y++) {
      for (int x = 0; x < small.width; x++) {
        small.setPixelRgba(x, y, x * 5, y * 3, 128, 255);
      }
    }

    final int expectedSize = OnnxSuperResolutionInferenceEngine.tileInputSize;
    expect(expectedSize == 544 || expectedSize == 224, isTrue);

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
