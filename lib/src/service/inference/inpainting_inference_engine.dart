import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:image/image.dart' as image;

import '../engine/engine_contract.dart';
import 'inference_exception.dart';
import 'inference_safety.dart';
import 'inference_task.dart';
import 'native_image_decoder.dart';
import 'onnx_ocr_engine.dart' show OnnxProviderResolver;
import 'onnx_runtime.dart';

abstract class InpaintingInferenceEngine {
  String get displayName;
  bool get isReady;

  Future<void> inpaint({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    InferenceCancellationToken? cancellationToken,
    void Function(double progress)? onProgress,
  });
}

class MiganOnnxModelInfo {
  const MiganOnnxModelInfo({
    required this.modelPath,
    required this.fingerprint,
  });

  final String? modelPath;
  final String fingerprint;
}

/// ONNX pipeline adapter for the verified ModelScope MI-GAN artifact.
///
/// The model accepts uint8 NCHW image/mask tensors and returns a uint8 NCHW
/// image. White in the input mask means known pixels and black means the
/// polygon area to repair, matching the upstream MI-GAN pipeline contract.
class MiganOnnxInpaintingInferenceEngine implements InpaintingInferenceEngine {
  MiganOnnxInpaintingInferenceEngine({
    required this.runtime,
    required this.providerResolver,
    required this.modelResolver,
    this.safetyConfig,
  });

  final OnnxRuntime runtime;
  final OnnxProviderResolver providerResolver;
  final MiganOnnxModelInfo Function() modelResolver;
  final InferenceSessionSafetyConfig? safetyConfig;

  static const String modelId = 'migan-pipeline-v2';
  static const int _maxInputBytes = 80 * 1024 * 1024;

  @override
  String get displayName => 'ONNX · MI-GAN Pipeline V2';

  MiganOnnxModelInfo get _model => modelResolver();

  @override
  bool get isReady {
    try {
      final MiganOnnxModelInfo model = _model;
      final String? path = model.modelPath;
      return runtime.isAvailable &&
          providerResolver().isNotEmpty &&
          model.fingerprint.isNotEmpty &&
          path != null &&
          File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> inpaint({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    InferenceCancellationToken? cancellationToken,
    void Function(double progress)? onProgress,
  }) async {
    final InferenceCancellationToken token =
        cancellationToken ?? InferenceCancellationToken();
    token.throwIfCancelled();
    if (polygonMasks.isEmpty ||
        polygonMasks.any((PolygonMask mask) => !mask.isValid)) {
      throw StateError('inpainting requires valid polygon masks');
    }
    if (!isReady) {
      throw const InferenceNotReadyException(modelId);
    }

    final MiganOnnxModelInfo model = _model;
    final String modelPath = model.modelPath!;
    final File inputFile = File(inputPath);
    if (!await inputFile.exists() ||
        await inputFile.length() > _maxInputBytes) {
      throw StateError('inpainting input is missing or exceeds 80 MiB');
    }

    final Uint8List encoded = await inputFile.readAsBytes();
    token.throwIfCancelled();
    final image.Image? decoded = await decodeImageFast(encoded);
    if (decoded == null) {
      throw StateError('unsupported inpainting image');
    }
    final image.Image source = image.bakeOrientation(decoded);
    final int maxPixels =
        Platform.isAndroid || Platform.isIOS
            ? 8 * 1024 * 1024
            : 24 * 1024 * 1024;
    if (source.width * source.height > maxPixels) {
      throw StateError(
        'inpainting image ${source.width}x${source.height} exceeds the '
        '$maxPixels pixel budget',
      );
    }
    final Uint8List mask = _rasterizePolygonMask(
      source.width,
      source.height,
      polygonMasks,
    );
    token.throwIfCancelled();
    onProgress?.call(0.12);

    final List<ort.OrtProvider> providers = providerResolver();
    final ort.OrtSession? session = await runtime.session(
      modelPath,
      modelFingerprint: model.fingerprint,
      providers: providers,
      safetyConfig: safetyConfig,
      intraOpNumThreads: 2,
      interOpNumThreads: 1,
    );
    if (session == null) {
      throw const InferenceNotReadyException(modelId);
    }
    token.throwIfCancelled();
    onProgress?.call(0.25);

    final int pixels = source.width * source.height;
    final Uint8List imageInput = _toNchw(source);
    final ort.OrtValue imageTensor = await ort.OrtValue.fromList(
      imageInput,
      <int>[1, 3, source.height, source.width],
    );
    final ort.OrtValue maskTensor = await ort.OrtValue.fromList(mask, <int>[
      1,
      1,
      source.height,
      source.width,
    ]);
    Map<String, ort.OrtValue>? outputs;
    try {
      token.throwIfCancelled();
      outputs = await runtime.run(session, <String, ort.OrtValue>{
        'image': imageTensor,
        'mask': maskTensor,
      });
      token.throwIfCancelled();
      onProgress?.call(0.82);
      final ort.OrtValue? result =
          outputs['result'] ??
          (outputs.length == 1 ? outputs.values.first : null);
      if (result == null ||
          result.shape.length != 4 ||
          result.shape[0] != 1 ||
          result.shape[1] != 3 ||
          result.shape[2] != source.height ||
          result.shape[3] != source.width) {
        throw StateError('unexpected MI-GAN output shape: ${result?.shape}');
      }
      final List<dynamic> values = await result.asFlattenedList();
      if (values.length != pixels * 3) {
        throw StateError('MI-GAN output data/shape mismatch');
      }
      final image.Image repaired = _restoreMaskedPixels(values, source, mask);
      final List<int> png = image.encodePng(repaired, level: 1);
      token.throwIfCancelled();
      await _writeAtomically(outputPath, png, token);
      onProgress?.call(1);
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue output in outputs.values) {
          await output.dispose();
        }
      }
      await imageTensor.dispose();
      await maskTensor.dispose();
    }
  }

  Uint8List _toNchw(image.Image source) {
    final int pixels = source.width * source.height;
    final Uint8List result = Uint8List(pixels * 3);
    for (int y = 0; y < source.height; y++) {
      for (int x = 0; x < source.width; x++) {
        final image.Pixel pixel = source.getPixel(x, y);
        final int index = y * source.width + x;
        result[index] = _clamp(pixel.r);
        result[pixels + index] = _clamp(pixel.g);
        result[pixels * 2 + index] = _clamp(pixel.b);
      }
    }
    return result;
  }

  image.Image _restoreMaskedPixels(
    List<dynamic> values,
    image.Image source,
    Uint8List mask,
  ) {
    final int width = source.width;
    final int plane = width * source.height;
    final image.Image result = source.convert(numChannels: 4);
    for (int index = 0; index < plane; index++) {
      if (mask[index] == 0) {
        final pixel = result.getPixel(index % width, index ~/ width);
        pixel
          ..r = _clamp(values[index])
          ..g = _clamp(values[plane + index])
          ..b = _clamp(values[plane * 2 + index]);
      }
    }
    return result;
  }

  Uint8List _rasterizePolygonMask(
    int width,
    int height,
    List<PolygonMask> polygons,
  ) {
    final result = rasterizeInpaintingMask(width, height, polygons);
    if (!result.contains(0)) {
      throw StateError('polygon masks do not cover any source pixels');
    }
    return result;
  }

  Future<void> _writeAtomically(
    String outputPath,
    List<int> bytes,
    InferenceCancellationToken token,
  ) async {
    final File destination = File(outputPath);
    await destination.parent.create(recursive: true);
    final temporary = await destination.parent.createTemp('.migan-');
    try {
      final staged = File('${temporary.path}/page.png');
      await staged.writeAsBytes(bytes, flush: true);
      token.throwIfCancelled();
      await staged.rename(destination.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  int _clamp(Object value) =>
      (value is num ? value.toDouble() : 0).round().clamp(0, 255);
}

/// ONNX adapter for Big-LaMa INT8 (`Feng94/video-subtitle-removal-int8` ->
/// `agit-sqrtmid.onnx`, opset 18).
///
/// Tensor contract:
/// - `image`: float32 NCHW `[1, 3, H, W]` RGB normalized to `0..1`
/// - `mask`:  float32 NCHW `[1, 1, H, W]` where `1` = repair, `0` = keep
/// - `output`: float32 NCHW `[1, 3, H, W]` RGB in `0..255`
class BigLamaInt8OnnxInpaintingInferenceEngine
    implements InpaintingInferenceEngine {
  BigLamaInt8OnnxInpaintingInferenceEngine({
    required this.runtime,
    required this.providerResolver,
    required this.modelResolver,
    this.safetyConfig,
  });

  final OnnxRuntime runtime;
  final OnnxProviderResolver providerResolver;
  final MiganOnnxModelInfo Function() modelResolver;
  final InferenceSessionSafetyConfig? safetyConfig;

  static const String modelId = 'biglama-int8';
  static const int _maxInputBytes = 80 * 1024 * 1024;
  static const int _maxWorkingEdge = 1024;

  @override
  String get displayName => 'ONNX · Big-LaMa INT8';

  MiganOnnxModelInfo get _model => modelResolver();

  @override
  bool get isReady {
    try {
      final MiganOnnxModelInfo model = _model;
      final String? path = model.modelPath;
      return runtime.isAvailable &&
          providerResolver().isNotEmpty &&
          model.fingerprint.isNotEmpty &&
          path != null &&
          File(path).existsSync();
    } catch (_) {
      return false;
    }
  }

  @override
  Future<void> inpaint({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    InferenceCancellationToken? cancellationToken,
    void Function(double progress)? onProgress,
  }) async {
    final InferenceCancellationToken token =
        cancellationToken ?? InferenceCancellationToken();
    token.throwIfCancelled();
    if (polygonMasks.isEmpty ||
        polygonMasks.any((PolygonMask mask) => !mask.isValid)) {
      throw StateError('inpainting requires valid polygon masks');
    }
    if (!isReady) {
      throw const InferenceNotReadyException(modelId);
    }

    final MiganOnnxModelInfo model = _model;
    final String modelPath = model.modelPath!;
    final File inputFile = File(inputPath);
    if (!await inputFile.exists() ||
        await inputFile.length() > _maxInputBytes) {
      throw StateError('inpainting input is missing or exceeds 80 MiB');
    }

    final Uint8List encoded = await inputFile.readAsBytes();
    token.throwIfCancelled();
    final image.Image? decoded = await decodeImageFast(encoded);
    if (decoded == null) {
      throw StateError('unsupported inpainting image');
    }
    final image.Image source = image.bakeOrientation(decoded);
    final int maxPixels =
        Platform.isAndroid || Platform.isIOS
            ? 8 * 1024 * 1024
            : 24 * 1024 * 1024;
    if (source.width * source.height > maxPixels) {
      throw StateError(
        'inpainting image ${source.width}x${source.height} exceeds the '
        '$maxPixels pixel budget',
      );
    }
    final Uint8List originalMask = rasterizeInpaintingMask(
      source.width,
      source.height,
      polygonMasks,
    );
    if (!originalMask.contains(0)) {
      throw StateError('polygon masks do not cover any source pixels');
    }
    token.throwIfCancelled();
    onProgress?.call(0.12);

    // Downscale proportionally if the longest edge exceeds _maxWorkingEdge so
    // Big-LaMa stays fast and within accelerator memory budgets.
    final int maxEdge = math.max(source.width, source.height);
    final bool scaled = maxEdge > _maxWorkingEdge;
    final double scale = scaled ? _maxWorkingEdge / maxEdge : 1.0;
    final int workW =
        scaled ? math.max(1, (source.width * scale).round()) : source.width;
    final int workH =
        scaled ? math.max(1, (source.height * scale).round()) : source.height;
    final image.Image workImg =
        scaled
            ? image.copyResize(
              source,
              width: workW,
              height: workH,
              interpolation: image.Interpolation.linear,
            )
            : source;

    // Pad up to multiples of 8 (required by LaMa encoder/decoder stride).
    final int padW = ((workW + 7) ~/ 8) * 8;
    final int padH = ((workH + 7) ~/ 8) * 8;
    final int plane = padW * padH;

    final Float32List imageInput = Float32List(plane * 3);
    final Float32List maskInput = Float32List(plane);
    for (int y = 0; y < padH; y++) {
      final int sy = y < workH ? y : workH - 1;
      for (int x = 0; x < padW; x++) {
        final int sx = x < workW ? x : workW - 1;
        final image.Pixel pixel = workImg.getPixel(sx, sy);
        final int dst = y * padW + x;
        imageInput[dst] = pixel.r / 255.0;
        imageInput[plane + dst] = pixel.g / 255.0;
        imageInput[plane * 2 + dst] = pixel.b / 255.0;
        if (y < workH && x < workW) {
          final int origX =
              scaled
                  ? ((x / workW) * source.width).floor().clamp(
                    0,
                    source.width - 1,
                  )
                  : x;
          final int origY =
              scaled
                  ? ((y / workH) * source.height).floor().clamp(
                    0,
                    source.height - 1,
                  )
                  : y;
          // In agit-sqrtmid.onnx: 1.0 = repair, 0.0 = keep.
          maskInput[dst] =
              originalMask[origY * source.width + origX] == 0 ? 1.0 : 0.0;
        }
      }
    }

    final List<ort.OrtProvider> providers = providerResolver();
    final ort.OrtSession? session = await runtime.session(
      modelPath,
      modelFingerprint: model.fingerprint,
      providers: providers,
      safetyConfig: safetyConfig,
      intraOpNumThreads: 2,
      interOpNumThreads: 1,
    );
    if (session == null) {
      throw const InferenceNotReadyException(modelId);
    }
    token.throwIfCancelled();
    onProgress?.call(0.25);

    final ort.OrtValue imageTensor = await ort.OrtValue.fromList(
      imageInput,
      <int>[1, 3, padH, padW],
    );
    final ort.OrtValue maskTensor = await ort.OrtValue.fromList(
      maskInput,
      <int>[1, 1, padH, padW],
    );
    Map<String, ort.OrtValue>? outputs;
    try {
      token.throwIfCancelled();
      outputs = await runtime.run(session, <String, ort.OrtValue>{
        'image': imageTensor,
        'mask': maskTensor,
      });
      token.throwIfCancelled();
      onProgress?.call(0.82);
      final ort.OrtValue? result =
          outputs['output'] ??
          (outputs.length == 1 ? outputs.values.first : null);
      if (result == null ||
          result.shape.length != 4 ||
          result.shape[0] != 1 ||
          result.shape[1] != 3 ||
          result.shape[2] != padH ||
          result.shape[3] != padW) {
        throw StateError(
          'unexpected Big-LaMa output shape: ${result?.shape}',
        );
      }
      final List<dynamic> values = await result.asFlattenedList();
      if (values.length != plane * 3) {
        throw StateError('Big-LaMa output data/shape mismatch');
      }

      final image.Image cropped = image.Image(width: workW, height: workH);
      for (int y = 0; y < workH; y++) {
        for (int x = 0; x < workW; x++) {
          final int idx = y * padW + x;
          cropped.setPixelRgb(
            x,
            y,
            _clamp(values[idx]),
            _clamp(values[plane + idx]),
            _clamp(values[plane * 2 + idx]),
          );
        }
      }
      final image.Image fullRepaired =
          scaled
              ? image.copyResize(
                cropped,
                width: source.width,
                height: source.height,
                interpolation: image.Interpolation.linear,
              )
              : cropped;

      // Composite only masked pixels onto original lossless source image.
      final image.Image composited = source.convert(numChannels: 4);
      final int total = source.width * source.height;
      for (int i = 0; i < total; i++) {
        if (originalMask[i] == 0) {
          final int x = i % source.width;
          final int y = i ~/ source.width;
          final image.Pixel rp = fullRepaired.getPixel(x, y);
          composited.getPixel(x, y)
            ..r = rp.r
            ..g = rp.g
            ..b = rp.b;
        }
      }
      final List<int> png = image.encodePng(composited, level: 1);
      token.throwIfCancelled();
      await _writeAtomically(outputPath, png, token);
      onProgress?.call(1);
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue output in outputs.values) {
          await output.dispose();
        }
      }
      await imageTensor.dispose();
      await maskTensor.dispose();
    }
  }

  Future<void> _writeAtomically(
    String outputPath,
    List<int> bytes,
    InferenceCancellationToken token,
  ) async {
    final File destination = File(outputPath);
    await destination.parent.create(recursive: true);
    final temporary = await destination.parent.createTemp('.biglama-');
    try {
      final staged = File('${temporary.path}/page.png');
      await staged.writeAsBytes(bytes, flush: true);
      token.throwIfCancelled();
      await staged.rename(destination.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  int _clamp(Object value) =>
      (value is num ? value.toDouble() : 0).round().clamp(0, 255);
}

/// Scan-converts polygon interiors with the same even-odd, pixel-center rule
/// as point-in-polygon rasterization. Overlapping masks are combined by union.
Uint8List rasterizeInpaintingMask(
  int width,
  int height,
  List<PolygonMask> polygons,
) {
  final result = Uint8List(width * height)..fillRange(0, width * height, 255);
  final intersections = <double>[];
  for (final polygon in polygons) {
    final top = math.max(0, (polygon.top - 0.5).ceil());
    final bottom = math.min(height, (polygon.bottom - 0.5).ceil());
    final points = polygon.points;
    for (int row = top; row < bottom; row++) {
      final y = row + 0.5;
      intersections.clear();
      for (
        int index = 0, previous = points.length - 1;
        index < points.length;
        previous = index++
      ) {
        final current = points[index];
        final prior = points[previous];
        if ((current.y > y) != (prior.y > y)) {
          intersections.add(
            (prior.x - current.x) * (y - current.y) / (prior.y - current.y) +
                current.x,
          );
        }
      }
      intersections.sort();
      for (int i = 0; i + 1 < intersections.length; i += 2) {
        final start = (intersections[i] - 0.5).ceil().clamp(0, width);
        final end = (intersections[i + 1] - 0.5).ceil().clamp(0, width);
        result.fillRange(row * width + start, row * width + end, 0);
      }
    }
  }
  return result;
}
