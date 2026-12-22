import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:image/image.dart' as image;

import 'inference_exception.dart';
import 'inference_task.dart';
import 'inference_safety.dart';
import 'onnx_ocr_engine.dart' show OnnxProviderResolver;
import 'onnx_runtime.dart';
import 'super_resolution_inference_engine.dart';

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
/// float output tensor for the page. The final RGBA canvas remains bounded by a
/// platform-specific pixel budget.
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
  });

  final OnnxRuntime runtime;
  final OnnxProviderResolver providerResolver;
  final OnnxSuperResolutionModelInfo model;
  final InferenceSessionSafetyConfig? safetyConfig;

  int get _modelScale => model.scale;
  static bool get _isMobile => Platform.isIOS || Platform.isAndroid;
  static int get _tileCore => _isMobile ? 192 : 384;
  static int get _tileOverlap => _isMobile ? 16 : 24;
  static int get tileInputSize => _tileCore + _tileOverlap * 2;

  /// Float count of one tile's RGB output for a model with [scale].
  static int tileOutputElements(int scale) =>
      (tileInputSize * scale) * (tileInputSize * scale) * 3;
  static const int _maxInputBytes = 150 * 1024 * 1024;

  @override
  String get displayName => 'ONNX · Super-Resolution x${model.scale}';

  @override
  bool get isReady => runtime.isAvailable && providerResolver().isNotEmpty;

  @override
  Future<void> upscale({
    required String inputPath,
    required String outputPath,
    required int scale,
    InferenceCancellationToken? cancellationToken,
    InferenceProgressCallback? onProgress,
  }) async {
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
    final ort.OrtSession? session = await runtime.session(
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
    // Session creation (slow on first load) and the decode below are long
    // awaits with no checkpoint; honour a cancel that lands during setup so we
    // do not read + decode + allocate the output canvas only to discard it.
    token.throwIfCancelled();

    final image.Image? decoded = image.decodeImage(
      await sourceFile.readAsBytes(),
    );
    if (decoded == null) {
      throw StateError('unsupported super-resolution image');
    }
    final image.Image source = image.bakeOrientation(decoded);
    token.throwIfCancelled();
    final int outWidth = _checkedMultiply(source.width, scale);
    final int outHeight = _checkedMultiply(source.height, scale);
    final int outputPixels = _checkedMultiply(outWidth, outHeight);
    final int maxOutputPixels =
        (Platform.isAndroid || Platform.isIOS)
            ? 16 * 1024 * 1024
            : 100 * 1024 * 1024;
    if (outputPixels > maxOutputPixels) {
      throw StateError(
        'super-resolution output ${outWidth}x$outHeight exceeds the platform memory budget',
      );
    }
    final image.Image output = image.Image(
      width: outWidth,
      height: outHeight,
      numChannels: 4,
    );
    // The full output canvas (up to ~400 MB on desktop / ~160 MB on mobile) is
    // now allocated; abort here if the user cancelled during setup rather than
    // running every tile for a result nobody will keep.
    token.throwIfCancelled();

    final int tilesX = (source.width / _tileCore).ceil();
    final int tilesY = (source.height / _tileCore).ceil();
    final int totalTiles = tilesX * tilesY;
    int completedTiles = 0;
    for (int coreY = 0; coreY < source.height; coreY += _tileCore) {
      for (int coreX = 0; coreX < source.width; coreX += _tileCore) {
        token.throwIfCancelled();
        final int coreWidth = math.min(_tileCore, source.width - coreX);
        final int coreHeight = math.min(_tileCore, source.height - coreY);
        final int originX = coreX - _tileOverlap;
        final int originY = coreY - _tileOverlap;
        // Pad every tile (including image borders) to a fixed square
        // (432x432 on desktop, 224x224 on mobile) using edge-pixel
        // replication so static-shape accelerators (CoreML / ANE, QNN) never
        // recompile or fall back to CPU on border tiles.
        final image.Image tile = extractPaddedTile(
          source,
          originX: originX,
          originY: originY,
          tileSize: tileInputSize,
        );
        final _TileOutput tileOutput = await _runTile(session, tile, token);
        final int cropOffsetX = _tileOverlap * scale;
        final int cropOffsetY = _tileOverlap * scale;
        _copyCore(
          tileOutput,
          output,
          sourceOffsetX: cropOffsetX,
          sourceOffsetY: cropOffsetY,
          destinationX: coreX * scale,
          destinationY: coreY * scale,
          width: coreWidth * scale,
          height: coreHeight * scale,
        );
        completedTiles++;
        onProgress?.call(completedTiles / totalTiles * 0.92);
      }
    }

    token.throwIfCancelled();
    final Uint8List png = encodeRgbaPngNative(output, level: 3);
    token.throwIfCancelled();
    final File destination = File(outputPath);
    await destination.parent.create(recursive: true);
    final File temporary = File('$outputPath.aicore.tmp');
    try {
      await temporary.writeAsBytes(png, flush: true);
      token.throwIfCancelled();
      if (await destination.exists()) {
        await destination.delete();
      }
      await temporary.rename(destination.path);
      onProgress?.call(1);
    } finally {
      if (await temporary.exists()) {
        await temporary.delete();
      }
    }
  }

  Future<_TileOutput> _runTile(
    ort.OrtSession session,
    image.Image tile,
    InferenceCancellationToken token,
  ) async {
    final int pixels = _checkedMultiply(tile.width, tile.height);
    final Float32List input = Float32List(_checkedMultiply(pixels, 3));
    for (int y = 0; y < tile.height; y++) {
      for (int x = 0; x < tile.width; x++) {
        final image.Pixel pixel = tile.getPixel(x, y);
        final int index = y * tile.width + x;
        input[index] = pixel.rNormalized.toDouble();
        input[pixels + index] = pixel.gNormalized.toDouble();
        input[pixels * 2 + index] = pixel.bNormalized.toDouble();
      }
    }
    final ort.OrtValue inputTensor = await ort.OrtValue.fromList(input, <int>[
      1,
      3,
      tile.height,
      tile.width,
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
          shape[2] != tileInputSize * _modelScale ||
          shape[3] != tileInputSize * _modelScale) {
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
      final Float32List values;
      if (rawValues is Float32List) {
        values = rawValues;
      } else {
        values = Float32List(elements);
        for (int i = 0; i < elements; i++) {
          values[i] = (rawValues[i] as num).toDouble();
        }
      }
      return _TileOutput(shape[3], shape[2], values);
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
    final image.Image tile = image.Image(
      width: size,
      height: size,
      numChannels: 4,
    );
    final int maxX = source.width - 1;
    final int maxY = source.height - 1;
    for (int ty = 0; ty < size; ty++) {
      final int sy = (originY + ty).clamp(0, maxY);
      for (int tx = 0; tx < size; tx++) {
        final int sx = (originX + tx).clamp(0, maxX);
        final image.Pixel pixel = source.getPixel(sx, sy);
        tile.setPixelRgba(tx, ty, pixel.r, pixel.g, pixel.b, pixel.a);
      }
    }
    return tile;
  }

  void _copyCore(
    _TileOutput source,
    image.Image destination, {
    required int sourceOffsetX,
    required int sourceOffsetY,
    required int destinationX,
    required int destinationY,
    required int width,
    required int height,
  }) {
    final int plane = source.width * source.height;
    final Float32List values = source.values;
    final image.ImageData? data = destination.data;
    if (data != null &&
        data.format == image.Format.uint8 &&
        data.numChannels == 4) {
      final Uint8List dstBytes = data.toUint8List();
      final int rowStride = data.rowStride;
      for (int y = 0; y < height; y++) {
        final int sourceRow = (sourceOffsetY + y) * source.width + sourceOffsetX;
        int dstOffset = (destinationY + y) * rowStride + destinationX * 4;
        for (int x = 0; x < width; x++) {
          final int si = sourceRow + x;
          dstBytes[dstOffset] = _clamp255(values[si] * 255.0);
          dstBytes[dstOffset + 1] = _clamp255(values[plane + si] * 255.0);
          dstBytes[dstOffset + 2] = _clamp255(values[plane * 2 + si] * 255.0);
          dstBytes[dstOffset + 3] = 255;
          dstOffset += 4;
        }
      }
      return;
    }
    for (int y = 0; y < height; y++) {
      final int sourceRow = (sourceOffsetY + y) * source.width;
      final int destinationRow = destinationY + y;
      for (int x = 0; x < width; x++) {
        final int sourceIndex = sourceRow + sourceOffsetX + x;
        destination.setPixelRgba(
          destinationX + x,
          destinationRow,
          _clamp255(values[sourceIndex] * 255.0),
          _clamp255(values[plane + sourceIndex] * 255.0),
          _clamp255(values[plane * 2 + sourceIndex] * 255.0),
          255,
        );
      }
    }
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

  int _clamp255(double value) => value.isNaN ? 0 : value.round().clamp(0, 255);
}

class _TileOutput {
  const _TileOutput(this.width, this.height, this.values);

  final int width;
  final int height;
  final Float32List values;
}
