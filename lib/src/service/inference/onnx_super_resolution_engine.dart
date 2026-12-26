import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel, MissingPluginException;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:image/image.dart' as image;
import 'package:swipelab_webp/swipelab_webp.dart';

import 'inference_exception.dart';
import 'inference_task.dart';
import 'inference_safety.dart';
import 'native_image_decoder.dart';
import 'onnx_ocr_engine.dart' show OnnxProviderResolver;
import 'onnx_runtime.dart';
import 'onnx_super_resolution_raster.dart';
import 'super_resolution_inference_engine.dart';

/// Runs the model on one planar (CHW, RGB, 0..1) square tile of side
/// [tileSize] and returns the planar output of side `tileSize * scale`. The
/// input buffer is reused for the next tile once the returned future completes.
typedef SuperResolutionTileRunner =
    Future<Float32List> Function(Float32List input, int tileSize);

/// Immutable Real-ESRGAN model-file info, resolved on the UI isolate and passed
/// to the super-resolution worker isolate, which cannot touch [OnnxModelStore].
class OnnxSuperResolutionModelInfo {
  const OnnxSuperResolutionModelInfo({
    required this.modelPath,
    required this.fingerprint,
    this.scale = 4,
  });

  final String modelPath;
  final String fingerprint;
  final int scale;
}

/// Tiled Real-ESRGAN anime x4 implementation.
///
/// Tiles overlap to provide convolution context, while only the central core is
/// copied to the destination. This prevents seams without retaining a whole
/// float output tensor for the page. Output is produced one row of tiles at a
/// time; when `source * scale` exceeds the platform pixel budget, each finished
/// strip is area-averaged into a smaller canvas of the same aspect ratio, so
/// the canvas never exceeds the budget.
///
/// All work is performed on the calling isolate; the super-resolution worker
/// isolate owns an [OnnxRuntime] instance and drives this engine off the UI
/// thread.
class OnnxSuperResolutionInferenceEngine
    implements SuperResolutionInferenceEngine {
  OnnxSuperResolutionInferenceEngine({
    required this.runtime,
    required this.providerResolver,
    required this.model,
    this.safetyConfig,
    this.onDiagnosticLog,
    @visibleForTesting this.tileRunnerOverride,
    @visibleForTesting this.maxOutputPixelsOverride,
  });

  final OnnxRuntime runtime;
  final OnnxProviderResolver providerResolver;
  final OnnxSuperResolutionModelInfo model;
  final InferenceSessionSafetyConfig? safetyConfig;
  final void Function(String message)? onDiagnosticLog;

  /// Replaces the native session so the file pipeline can be tested.
  final SuperResolutionTileRunner? tileRunnerOverride;
  final int? maxOutputPixelsOverride;

  int get _modelScale => model.scale;
  static bool get _isMobile => Platform.isIOS || Platform.isAndroid;
  static int get _tileOverlap => 16;

  /// Adaptive tile core size: desktop 4x uses smaller 288px core (320px input)
  /// so per-tile output tensor stays ~20 MB instead of ~57 MB, preventing CoreML
  /// memory spikes/crashes on large 4x models.
  static int tileCoreForScale(int scale) =>
      _isMobile ? 192 : (scale >= 4 ? 288 : 512);
  static int tileInputSizeForScale(int scale) =>
      tileCoreForScale(scale) + _tileOverlap * 2;
  static int get tileInputSize => tileInputSizeForScale(2);

  /// Float count of one tile's RGB output for a model with [scale].
  static int tileOutputElements(int scale) =>
      (tileInputSizeForScale(scale) * scale) *
      (tileInputSizeForScale(scale) * scale) *
      3;
  static const int _maxInputBytes = 150 * 1024 * 1024;
  static int get maxOutputPixels =>
      (_isMobile ? 16 : 100) * 1024 * 1024;

  @override
  String get displayName => 'ONNX · Super-Resolution x${model.scale}';

  @override
  bool get isReady =>
      tileRunnerOverride != null ||
      (runtime.isAvailable && providerResolver().isNotEmpty);

  @override
  Future<void> upscale({
    required String inputPath,
    required String outputPath,
    required int scale,
    String? modelIdOverride,
    int? maxOutputLongEdge,
    InferenceCancellationToken? cancellationToken,
    InferenceProgressCallback? onProgress,
  }) async {
    final Stopwatch totalSw = Stopwatch()..start();
    final InferenceCancellationToken token =
        cancellationToken ?? InferenceCancellationToken();
    token.throwIfCancelled();
    if (scale != _modelScale) {
      throw ArgumentError.value(
        scale,
        'scale',
        'this model supports x$_modelScale only',
      );
    }
    if (!isReady) {
      throw const InferenceNotReadyException('onnx-super-resolution');
    }
    final File sourceFile = File(inputPath);
    if (!await sourceFile.exists() ||
        await sourceFile.length() > _maxInputBytes) {
      throw StateError('super-resolution input is missing or exceeds 150 MiB');
    }
    ort.OrtSession? session;
    if (tileRunnerOverride == null) {
      session = await runtime.session(
        model.modelPath,
        modelFingerprint: model.fingerprint,
        providers: providerResolver(),
        safetyConfig: safetyConfig,
      );
      if (session == null) {
        // Surface the native creation error: the worker isolate used to swallow
        // it, which left "not ready" as the only clue for an EP failure.
        throw InferenceNotReadyException(
          'onnx-super-resolution',
          reason: runtime.sessionErrorFor(<String>[model.modelPath]),
        );
      }
    }
    // Session creation (slow on first load) and the decode below are long
    // awaits with no checkpoint; honour a cancel that lands during setup so we
    // do not read + decode + allocate the output canvas only to discard it.
    token.throwIfCancelled();

    final bool wantWebp = outputPath.toLowerCase().endsWith('.webp');
    final Stopwatch decodeSw = Stopwatch()..start();
    final ({SuperResolutionPixels pixels, int originalWidth, int originalHeight})
    decoded = await _decodeSource(
      sourceFile,
      scale: scale,
      maxOutputLongEdge: maxOutputLongEdge,
    );
    decodeSw.stop();
    final SuperResolutionPixels source = decoded.pixels;
    token.throwIfCancelled();

    final int tileCore = tileCoreForScale(_modelScale);
    final int tileSize = tileInputSizeForScale(_modelScale);
    final int tilesX = (source.width / tileCore).ceil();
    final int tilesY = (source.height / tileCore).ceil();
    final int totalTiles = tilesX * tilesY;
    final Stopwatch inferSw = Stopwatch()..start();
    final SuperResolutionRaster raster = await stitchTiles(
      source: source,
      scale: scale,
      tileCore: tileCore,
      tileOverlap: _tileOverlap,
      maxOutputPixels: maxOutputPixelsOverride ?? maxOutputPixels,
      includePngFilterByte: !wantWebp,
      runner:
          tileRunnerOverride ??
          (Float32List input, int size) =>
              _runTile(session!, input, size, token),
      token: token,
      onProgress: onProgress,
    );
    inferSw.stop();

    token.throwIfCancelled();
    final Stopwatch encodeSw = Stopwatch()..start();
    Uint8List? encoded;
    String formatLabel = 'png';
    if (wantWebp) {
      try {
        encoded = WebPEncoder.encodeRgba(
          rgba: raster.scanlines,
          width: raster.width,
          height: raster.height,
          quality: 80.0,
        );
        if (encoded != null && encoded.isNotEmpty) {
          formatLabel = 'webp80';
        }
      } on Object catch (error) {
        onDiagnosticLog?.call(
          'SR direct WebP encode failed ($error), falling back to PNG',
        );
      }
    }
    if (encoded == null || encoded.isEmpty) {
      final Uint8List pngScanlines =
          raster.includePngFilterByte
              ? raster.scanlines
              : _addPngFilterByte(
                raster.scanlines,
                raster.width,
                raster.height,
              );
      encoded = _encodeScanlines(
        raster.width,
        raster.height,
        pngScanlines,
        level: 3,
      );
      formatLabel = 'png';
    }
    encodeSw.stop();
    token.throwIfCancelled();
    final File destination = File(outputPath);
    await destination.parent.create(recursive: true);
    final File temporary = File('$outputPath.aicore.tmp');
    try {
      await temporary.writeAsBytes(encoded, flush: true);
      token.throwIfCancelled();
      if (await destination.exists()) {
        await destination.delete();
      }
      await temporary.rename(destination.path);
      totalSw.stop();
      onDiagnosticLog?.call(
        'SR timing ($formatLabel): '
        'in=${decoded.originalWidth}x${decoded.originalHeight} '
        'work=${source.width}x${source.height} '
        'out=${raster.width}x${raster.height} '
        'tiles=$totalTiles tile=${tileSize}px '
        'decode=${decodeSw.elapsedMilliseconds}ms '
        'infer=${inferSw.elapsedMilliseconds}ms '
        'encode=${encodeSw.elapsedMilliseconds}ms '
        'total=${totalSw.elapsedMilliseconds}ms '
        'bytes=${encoded.length}',
      );
      onProgress?.call(1);
    } finally {
      if (await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  static Uint8List _addPngFilterByte(
    Uint8List packedRgba,
    int width,
    int height,
  ) {
    final int rowBytes = width * 4;
    final Uint8List out = Uint8List(height * (1 + rowBytes));
    for (int y = 0; y < height; y++) {
      final int srcRow = y * rowBytes;
      final int dstRow = y * (1 + rowBytes);
      out[dstRow] = 0;
      out.setRange(dstRow + 1, dstRow + 1 + rowBytes, packedRgba, srcRow);
    }
    return out;
  }

  static const MethodChannel _nativeDecoderChannel = MethodChannel(
    'jhentai/native_image_decoder',
  );

  static Future<
    ({SuperResolutionPixels pixels, int originalWidth, int originalHeight})
  >
  _decodeSource(
    File file, {
    required int scale,
    int? maxOutputLongEdge,
  }) async {
    final int? maxInputLongEdge =
        (maxOutputLongEdge != null && maxOutputLongEdge > 0 && scale > 0)
            ? math.max(1, (maxOutputLongEdge / scale).round())
            : null;
    if (Platform.isMacOS || Platform.isIOS) {
      try {
        final Map<Object?, Object?>? nativeResult = await _nativeDecoderChannel
            .invokeMethod<Map<Object?, Object?>>(
              'decodeRgb',
              <String, dynamic>{
                'path': file.path,
                if (maxInputLongEdge != null) 'maxLongEdge': maxInputLongEdge,
              },
            );
        if (nativeResult != null) {
          final int? width = (nativeResult['width'] as num?)?.toInt();
          final int? height = (nativeResult['height'] as num?)?.toInt();
          final int? originalWidth =
              (nativeResult['originalWidth'] as num?)?.toInt();
          final int? originalHeight =
              (nativeResult['originalHeight'] as num?)?.toInt();
          final Object? rawRgb = nativeResult['rgb'];
          final Object? rawAlpha = nativeResult['alpha'];
          if (width != null &&
              width > 0 &&
              height != null &&
              height > 0 &&
              originalWidth != null &&
              originalWidth > 0 &&
              originalHeight != null &&
              originalHeight > 0 &&
              rawRgb is Uint8List &&
              rawRgb.length == width * height * 3 &&
              (rawAlpha == null ||
                  (rawAlpha is Uint8List &&
                      rawAlpha.length == width * height))) {
            return (
              pixels: SuperResolutionPixels.fromBuffers(
                width: width,
                height: height,
                rgb: rawRgb,
                alpha: rawAlpha is Uint8List ? rawAlpha : null,
              ),
              originalWidth: originalWidth,
              originalHeight: originalHeight,
            );
          }
        }
      } on MissingPluginException {
        // Headless test isolate or plugin not registered; fall back to Dart codec.
      } on Object {
        // Fall back to pure-Dart decoder for exotic/unsupported formats.
      }
    }
    final Uint8List encoded = await file.readAsBytes();
    final ({
      Uint8List rgb,
      Uint8List? alpha,
      int width,
      int height,
      int originalWidth,
      int originalHeight,
    })?
    skiaResult = await decodeRgbFast(encoded, maxLongEdge: maxInputLongEdge);
    if (skiaResult != null) {
      return (
        pixels: SuperResolutionPixels.fromBuffers(
          width: skiaResult.width,
          height: skiaResult.height,
          rgb: skiaResult.rgb,
          alpha: skiaResult.alpha,
        ),
        originalWidth: skiaResult.originalWidth,
        originalHeight: skiaResult.originalHeight,
      );
    }
    final image.Image? decoded = image.decodeImage(encoded);
    if (decoded == null) {
      throw StateError('unsupported super-resolution image');
    }
    image.Image baked = image.bakeOrientation(decoded);
    final int originalWidth = baked.width;
    final int originalHeight = baked.height;
    if (maxOutputLongEdge != null && maxOutputLongEdge > 0 && scale > 0) {
      final int longEdge = math.max(baked.width, baked.height);
      if (longEdge * scale > maxOutputLongEdge) {
        final int maxInputLongEdge = math.max(
          1,
          (maxOutputLongEdge / scale).round(),
        );
        if (longEdge > maxInputLongEdge) {
          final double ratio = maxInputLongEdge / longEdge;
          final int targetWidth = math.max(1, (baked.width * ratio).round());
          final int targetHeight = math.max(1, (baked.height * ratio).round());
          baked = image.copyResize(
            baked,
            width: targetWidth,
            height: targetHeight,
            interpolation: image.Interpolation.average,
          );
        }
      }
    }
    return (
      pixels: SuperResolutionPixels.fromImage(baked),
      originalWidth: originalWidth,
      originalHeight: originalHeight,
    );
  }

  /// Tiles [source] through [runner] and assembles the output one tile row at a
  /// time. The result is `source * scale` when that fits [maxOutputPixels],
  /// otherwise the exact area average of it at [outputSizeFor].
  static Future<SuperResolutionRaster> stitchTiles({
    required SuperResolutionPixels source,
    required int scale,
    required int tileCore,
    required int tileOverlap,
    required int maxOutputPixels,
    required SuperResolutionTileRunner runner,
    bool includePngFilterByte = true,
    InferenceCancellationToken? token,
    InferenceProgressCallback? onProgress,
  }) async {
    final int fullWidth = source.width * scale;
    final int fullHeight = source.height * scale;
    final ({int width, int height}) size = outputSizeFor(
      fullWidth,
      fullHeight,
      maxOutputPixels,
    );
    final SuperResolutionRasterWriter writer = SuperResolutionRasterWriter(
      sourceWidth: fullWidth,
      sourceHeight: fullHeight,
      width: size.width,
      height: size.height,
      includePngFilterByte: includePngFilterByte,
    );

    final int tileSize = tileCore + tileOverlap * 2;
    final int outTile = tileSize * scale;
    final Float32List input = Float32List(tileSize * tileSize * 3);
    final int maxStripRows = math.min(tileCore, source.height);
    final Uint8List strip = Uint8List(fullWidth * maxStripRows * scale * 3);
    final int tilesX = (source.width / tileCore).ceil();
    final int totalTiles = tilesX * (source.height / tileCore).ceil();
    int completedTiles = 0;
    for (int coreY = 0; coreY < source.height; coreY += tileCore) {
      final int stripRows = math.min(tileCore, source.height - coreY) * scale;
      for (int coreX = 0; coreX < source.width; coreX += tileCore) {
        token?.throwIfCancelled();
        // Pad every tile (including image borders) to a fixed square
        // (432x432 on desktop, 224x224 on mobile) using edge-pixel
        // replication so static-shape accelerators (CoreML / ANE, QNN) never
        // recompile or fall back to CPU on border tiles.
        source.fillTile(
          input,
          originX: coreX - tileOverlap,
          originY: coreY - tileOverlap,
          tileSize: tileSize,
        );
        final Float32List output = await runner(input, tileSize);
        if (output.length != outTile * outTile * 3) {
          throw StateError('super-resolution tile output size mismatch');
        }
        copySuperResolutionCore(
          output,
          outputSide: outTile,
          cropOffset: tileOverlap * scale,
          strip: strip,
          stripWidth: fullWidth,
          destinationX: coreX * scale,
          width: math.min(tileCore, source.width - coreX) * scale,
          height: stripRows,
        );
        completedTiles++;
        onProgress?.call(completedTiles / totalTiles * 0.92);
      }
      for (int y = 0; y < stripRows; y++) {
        writer.addRow(strip, y * fullWidth * 3);
      }
    }
    token?.throwIfCancelled();
    writer.applyAlpha(source);
    return SuperResolutionRaster(
      size.width,
      size.height,
      writer.scanlines,
      includePngFilterByte: includePngFilterByte,
    );
  }

  Future<Float32List> _runTile(
    ort.OrtSession session,
    Float32List input,
    int size,
    InferenceCancellationToken token,
  ) async {
    final ort.OrtValue inputTensor = await ort.OrtValue.fromList(input, <int>[
      1,
      3,
      size,
      size,
    ]);
    Map<String, ort.OrtValue>? outputs;
    try {
      token.throwIfCancelled();
      outputs = await runtime.run(session, <String, ort.OrtValue>{
        session.inputNames.first: inputTensor,
      });
      token.throwIfCancelled();
      final ort.OrtValue output = outputs[session.outputNames.first]!;
      final List<int> shape = output.shape;
      if (shape.length != 4 ||
          shape[0] != 1 ||
          shape[1] != 3 ||
          shape[2] != size * _modelScale ||
          shape[3] != size * _modelScale) {
        throw StateError('unexpected super-resolution output shape: $shape');
      }
      final int outPixels = _checkedMultiply(shape[2], shape[3]);
      final int elements = _checkedMultiply(outPixels, 3);
      // The shape assertion above already fixes the geometry, so this is an
      // exact count rather than a magic budget: a desktop x4 tile is 1728²×3
      // (≈ 8.96 M floats) and used to be rejected by an 8 Mi element limit.
      if (elements != tileOutputElements(_modelScale)) {
        throw StateError(
          'unexpected super-resolution output element count: $elements',
        );
      }
      final List<dynamic> rawValues = await output.asFlattenedList();
      if (rawValues.length != elements) {
        throw StateError('Real-ESRGAN output data/shape mismatch');
      }
      if (rawValues is Float32List) {
        return rawValues;
      }
      final Float32List values = Float32List(elements);
      for (int i = 0; i < elements; i++) {
        values[i] = (rawValues[i] as num).toDouble();
      }
      return values;
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue value in outputs.values) {
          await value.dispose();
        }
      }
      await inputTensor.dispose();
    }
  }

  static image.Image extractPaddedTile(
    image.Image source, {
    required int originX,
    required int originY,
    int? tileSize,
  }) {
    final int size = tileSize ?? tileInputSize;
    return SuperResolutionPixels.fromImage(
      source,
    ).paddedTileImage(originX: originX, originY: originY, tileSize: size);
  }

  /// Fast RGBA PNG encoder backed by `dart:io`'s native zlib implementation,
  /// avoiding pure-Dart deflate overhead in `image.encodePng`.
  static Uint8List encodeRgbaPngNative(image.Image img, {int level = 3}) {
    final int width = img.width;
    final int height = img.height;
    final int rowBytes = width * 4;
    final Uint8List rawScanlines = Uint8List(height * (1 + rowBytes));
    final image.ImageData? data = img.data;
    if (data != null &&
        data.format == image.Format.uint8 &&
        data.numChannels == 4) {
      final Uint8List src = data.toUint8List();
      final int srcStride = data.rowStride;
      for (int y = 0; y < height; y++) {
        final int dstRow = y * (1 + rowBytes);
        rawScanlines[dstRow] = 0; // filter type: None
        final int srcRow = y * srcStride;
        rawScanlines.setRange(dstRow + 1, dstRow + 1 + rowBytes, src, srcRow);
      }
    } else {
      for (int y = 0; y < height; y++) {
        int dst = y * (1 + rowBytes);
        rawScanlines[dst++] = 0;
        for (int x = 0; x < width; x++) {
          final image.Pixel p = img.getPixel(x, y);
          rawScanlines[dst++] = p.r.toInt();
          rawScanlines[dst++] = p.g.toInt();
          rawScanlines[dst++] = p.b.toInt();
          rawScanlines[dst++] = p.a.toInt();
        }
      }
    }
    return _encodeScanlines(width, height, rawScanlines, level: level);
  }

  /// [rawScanlines] holds RGBA rows, each prefixed with PNG filter type 0.
  static Uint8List _encodeScanlines(
    int width,
    int height,
    Uint8List rawScanlines, {
    required int level,
  }) {
    final List<int> compressed = ZLibEncoder(level: level).convert(rawScanlines);

    final Uint8List ihdr = Uint8List(13);
    final ByteData ihdrData = ByteData.sublistView(ihdr);
    ihdrData.setUint32(0, width);
    ihdrData.setUint32(4, height);
    ihdr[8] = 8; // bit depth
    ihdr[9] = 6; // color type: RGBA
    ihdr[10] = 0; // compression
    ihdr[11] = 0; // filter
    ihdr[12] = 0; // interlace

    final BytesBuilder out = BytesBuilder(copy: false);
    out.add(const <int>[137, 80, 78, 71, 13, 10, 26, 10]); // PNG signature
    _writePngChunk(out, const <int>[73, 72, 68, 82], ihdr); // IHDR
    _writePngChunk(out, const <int>[73, 68, 65, 84], compressed); // IDAT
    _writePngChunk(out, const <int>[73, 69, 78, 68], const <int>[]); // IEND
    return out.takeBytes();
  }

  static void _writePngChunk(
    BytesBuilder out,
    List<int> typeBytes,
    List<int> payload,
  ) {
    final ByteData lenBuf = ByteData(4)..setUint32(0, payload.length);
    out.add(lenBuf.buffer.asUint8List());
    out.add(typeBytes);
    if (payload.isNotEmpty) {
      out.add(payload);
    }
    final int crc = _crc32(typeBytes, payload);
    final ByteData crcBuf = ByteData(4)..setUint32(0, crc);
    out.add(crcBuf.buffer.asUint8List());
  }

  static final Uint32List _crcTable = _buildCrcTable();

  static Uint32List _buildCrcTable() {
    final Uint32List table = Uint32List(256);
    for (int n = 0; n < 256; n++) {
      int c = n;
      for (int k = 0; k < 8; k++) {
        c = (c & 1) != 0 ? (0xedb88320 ^ (c >>> 1)) : (c >>> 1);
      }
      table[n] = c;
    }
    return table;
  }

  static int _crc32(List<int> typeBytes, List<int> payload) {
    int c = 0xffffffff;
    for (final int b in typeBytes) {
      c = _crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    }
    for (final int b in payload) {
      c = _crcTable[(c ^ b) & 0xff] ^ (c >>> 8);
    }
    return (c ^ 0xffffffff) & 0xffffffff;
  }

  int _checkedMultiply(int left, int right) {
    if (left < 0 || right < 0 || (left != 0 && right > 0x7fffffff ~/ left)) {
      throw StateError('image dimensions overflow');
    }
    return left * right;
  }
}
