import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:image/image.dart' as image;

import '../../utils/oriented_rect.dart';
import '../engine/ctd_engine_adapter.dart';
import '../engine/engine_contract.dart';
import 'inference_exception.dart';
import 'inference_safety.dart';
import 'inference_task.dart';
import 'native_image_decoder.dart';
import 'onnx_model_store.dart';
import 'onnx_ocr_engine.dart' show OnnxProviderResolver;
import 'onnx_runtime.dart';

class PpocrDetOnnxModelInfo {
  const PpocrDetOnnxModelInfo({
    required this.modelPath,
    required this.fingerprint,
  });

  final String? modelPath;
  final String fingerprint;
}

/// Standalone DBNet detector using RapidOCR PP-OCRv6 det small (`[1, 3, H, W]`
/// dynamic input normalized to `[-1, 1]`, `[1, 1, H, W]` probability output) to
/// emit lightweight [PolygonMask] regions for inpainting.
class PpocrDetOnnxInferenceEngine {
  PpocrDetOnnxInferenceEngine({
    required this.runtime,
    required this.providerResolver,
    required this.modelResolver,
    this.safetyConfig,
  });

  static const int maxInputDimension = 1280;
  static const double detThreshold = 0.3;
  static const double boxThreshold = 0.5;
  static const double unclipRatio = 1.35;

  final OnnxRuntime runtime;
  final OnnxProviderResolver providerResolver;
  final PpocrDetOnnxModelInfo Function() modelResolver;
  final InferenceSessionSafetyConfig? safetyConfig;

  bool get isReady {
    try {
      final PpocrDetOnnxModelInfo model = modelResolver();
      return runtime.isAvailable &&
          providerResolver().isNotEmpty &&
          model.fingerprint.isNotEmpty &&
          model.modelPath != null &&
          File(model.modelPath!).existsSync();
    } catch (_) {
      return false;
    }
  }

  Future<CtdDetectionOutput> detect(
    String imagePath, {
    required InferenceCancellationToken cancellationToken,
    void Function(double progress)? onProgress,
  }) async {
    cancellationToken.throwIfCancelled();
    if (!isReady) {
      throw const InferenceNotReadyException(
        OnnxModelStore.ppocrDetDetectionManifestId,
      );
    }
    final File sourceFile = File(imagePath);
    if (!await sourceFile.exists() || await sourceFile.length() > 80 << 20) {
      throw StateError('PP-OCR det input is missing or exceeds 80 MiB');
    }
    final image.Image? decoded = await decodeImageFast(
      await sourceFile.readAsBytes(),
    );
    if (decoded == null) {
      throw StateError('unsupported PP-OCR det input image');
    }
    final image.Image source = image.bakeOrientation(decoded);
    cancellationToken.throwIfCancelled();
    onProgress?.call(0.08);

    final image.Image working = _resizeForDetection(source);
    final Float32List input = _normalizedNchw(
      working,
      working.width,
      working.height,
    );
    onProgress?.call(0.2);

    final PpocrDetOnnxModelInfo model = modelResolver();
    final List<ort.OrtProvider> providers = providerResolver();
    final ort.OrtSession? session = await runtime.session(
      model.modelPath!,
      modelFingerprint: model.fingerprint,
      providers: providers,
      safetyConfig:
          safetyConfig ??
          const InferenceSessionSafetyConfig(
            useArena: false,
            providerOptions: <String, Map<String, String>>{},
            sessionConfigEntries: <String, String>{
              'session.enable_cpu_mem_arena': '0',
            },
            requireStaticShapes: false,
            memoryBudgetBytes: 256 * 1024 * 1024,
            maxInputPixels: 4 * 1024 * 1024,
          ),
      intraOpNumThreads: 2,
      interOpNumThreads: 1,
    );
    if (session == null) {
      throw const InferenceNotReadyException(
        OnnxModelStore.ppocrDetDetectionManifestId,
      );
    }

    final ort.OrtValue inputTensor = await ort.OrtValue.fromList(
      input,
      <int>[1, 3, working.height, working.width],
    );
    Map<String, ort.OrtValue>? outputs;
    try {
      cancellationToken.throwIfCancelled();
      onProgress?.call(0.3);
      outputs = await runtime.run(session, <String, ort.OrtValue>{
        session.inputNames.first: inputTensor,
      });
      cancellationToken.throwIfCancelled();
      final ort.OrtValue? output = outputs[session.outputNames.first];
      if (output == null ||
          output.shape.length != 4 ||
          output.shape.any((int dimension) => dimension <= 0) ||
          output.shape[1] != 1) {
        throw StateError('unexpected PP-OCR det output shape: ${output?.shape}');
      }
      final int mapHeight = output.shape[2];
      final int mapWidth = output.shape[3];
      final int expectedLength = mapHeight * mapWidth;
      if (expectedLength > 64 * 1024 * 1024) {
        throw StateError('PP-OCR det output exceeds tensor budget');
      }
      final List<dynamic> values = await output.asFlattenedList();
      if (values.length != expectedLength) {
        throw StateError('unexpected PP-OCR det output length: ${values.length}');
      }
      final Float32List probabilities = Float32List(expectedLength);
      for (int index = 0; index < values.length; index++) {
        probabilities[index] = (values[index] as num).toDouble();
      }
      cancellationToken.throwIfCancelled();
      onProgress?.call(0.82);
      final List<PolygonMask> masks = ppocrPolygonsFromProbabilityMap(
        probabilities: probabilities,
        mapWidth: mapWidth,
        mapHeight: mapHeight,
        sourceWidth: source.width,
        sourceHeight: source.height,
        detThreshold: detThreshold,
        boxThreshold: boxThreshold,
        unclipRatio: unclipRatio,
      );
      onProgress?.call(1);
      return CtdDetectionOutput(polygonMasks: masks);
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue value in outputs.values) {
          await value.dispose();
        }
      }
      await inputTensor.dispose();
    }
  }

  image.Image _resizeForDetection(image.Image source) {
    final int safeMax = maxInputDimension.clamp(640, 2600);
    final double scale = math.min(
      1,
      safeMax / math.max(source.width, source.height),
    );
    int width = math.max(32, (source.width * scale / 32).round() * 32);
    int height = math.max(32, (source.height * scale / 32).round() * 32);
    width = math.min(width, 2624);
    height = math.min(height, 2624);
    final InferencePixelSize bounded = InferencePixelBudget(
      safetyConfig?.maxInputPixels ?? 4 * 1024 * 1024,
    ).fit(width, height, alignment: 32);
    return image.copyResize(
      source,
      width: bounded.width,
      height: bounded.height,
      interpolation: image.Interpolation.linear,
    );
  }

  Float32List _normalizedNchw(image.Image source, int width, int height) {
    final Float32List output = Float32List(width * height * 3);
    final int pixels = width * height;
    for (int y = 0; y < height; y++) {
      for (int x = 0; x < width; x++) {
        final image.Pixel pixel = source.getPixel(x, y);
        final int index = y * width + x;
        output[index] = pixel.rNormalized * 2 - 1;
        output[pixels + index] = pixel.gNormalized * 2 - 1;
        output[pixels * 2 + index] = pixel.bNormalized * 2 - 1;
      }
    }
    return output;
  }
}

/// Converts a single-channel DBNet probability map `[mapHeight, mapWidth]` into
/// clamped source-coordinate [PolygonMask] polygons for lightweight text
/// erasure.
List<PolygonMask> ppocrPolygonsFromProbabilityMap({
  required Float32List probabilities,
  required int mapWidth,
  required int mapHeight,
  required int sourceWidth,
  required int sourceHeight,
  double detThreshold = PpocrDetOnnxInferenceEngine.detThreshold,
  double boxThreshold = PpocrDetOnnxInferenceEngine.boxThreshold,
  double unclipRatio = PpocrDetOnnxInferenceEngine.unclipRatio,
  int minimumPixels = 6,
  int maximumMasks = 512,
}) {
  if (mapWidth <= 0 ||
      mapHeight <= 0 ||
      sourceWidth <= 0 ||
      sourceHeight <= 0 ||
      probabilities.length != mapWidth * mapHeight) {
    throw ArgumentError('invalid PP-OCR det probability map dimensions');
  }

  final Uint8List mask = Uint8List(probabilities.length);
  for (int y = 0; y < mapHeight; y++) {
    final int row = y * mapWidth;
    for (int x = 0; x < mapWidth; x++) {
      final int index = row + x;
      if (probabilities[index] <= detThreshold) {
        continue;
      }
      mask[index] = 1;
      if (x + 1 < mapWidth) {
        mask[index + 1] = 1;
      }
      if (y + 1 < mapHeight) {
        mask[index + mapWidth] = 1;
      }
      if (x + 1 < mapWidth && y + 1 < mapHeight) {
        mask[index + mapWidth + 1] = 1;
      }
    }
  }

  final Uint8List visited = Uint8List(mask.length);
  final Int32List queue = Int32List(mask.length);
  final List<PolygonMask> polygons = <PolygonMask>[];
  final double sx = sourceWidth / mapWidth;
  final double sy = sourceHeight / mapHeight;
  final double maxX = sourceWidth.toDouble();
  final double maxY = sourceHeight.toDouble();

  for (int seed = 0; seed < mask.length; seed++) {
    if (mask[seed] == 0 || visited[seed] != 0) {
      continue;
    }
    int head = 0;
    int tail = 0;
    queue[tail++] = seed;
    visited[seed] = 1;
    int count = 0;
    double scoreSum = 0;
    final List<OcrPoint> pixels = <OcrPoint>[];
    while (head < tail) {
      final int index = queue[head++];
      final int x = index % mapWidth;
      final int y = index ~/ mapWidth;
      pixels.add((x * sx, y * sy));
      scoreSum += probabilities[index];
      count++;
      for (int dy = -1; dy <= 1; dy++) {
        final int ny = y + dy;
        if (ny < 0 || ny >= mapHeight) {
          continue;
        }
        for (int dx = -1; dx <= 1; dx++) {
          if (dx == 0 && dy == 0) {
            continue;
          }
          final int nx = x + dx;
          if (nx < 0 || nx >= mapWidth) {
            continue;
          }
          final int next = ny * mapWidth + nx;
          if (mask[next] != 0 && visited[next] == 0) {
            visited[next] = 1;
            queue[tail++] = next;
          }
        }
      }
    }
    final double score = scoreSum / math.max(1, count);
    if (count < minimumPixels || score < boxThreshold) {
      continue;
    }

    final OrientedRect rect = unclipOrientedRect(
      minAreaRect(pixels),
      ratio: unclipRatio,
    );
    final (double _, double _, double width, double height) = rect.bbox;
    if (width < 4 || height < 4) {
      continue;
    }

    final List<EnginePoint> points = rect.corners
        .map(
          (OcrPoint pt) => EnginePoint(
            x: pt.$1.clamp(0.0, maxX).toDouble(),
            y: pt.$2.clamp(0.0, maxY).toDouble(),
          ),
        )
        .toList(growable: false);
    final PolygonMask polygon = PolygonMask(
      points: points,
      confidence: score.clamp(0.0, 1.0).toDouble(),
    );
    if (!polygon.isValid) {
      continue;
    }
    polygons.add(polygon);
    if (polygons.length >= maximumMasks) {
      break;
    }
  }

  return polygons;
}
