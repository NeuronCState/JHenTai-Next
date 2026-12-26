import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as image;

/// Byte-buffer helpers for tiled super-resolution. Nothing here touches ONNX.

/// The source page normalised once to 8-bit RGB plus an optional alpha plane.
class SuperResolutionPixels {
  SuperResolutionPixels._(this.width, this.height, this.rgb, this.alpha);

  factory SuperResolutionPixels.fromBuffers({
    required int width,
    required int height,
    required Uint8List rgb,
    Uint8List? alpha,
  }) => SuperResolutionPixels._(width, height, rgb, alpha);

  final int width;
  final int height;
  final Uint8List rgb;

  /// Null when every source pixel is opaque.
  final Uint8List? alpha;

  /// Handles any channel count, palette and bit depth. Grey images are
  /// replicated to R, G and B.
  factory SuperResolutionPixels.fromImage(image.Image source) {
    final int width = source.width;
    final int height = source.height;
    final int pixels = width * height;
    final Uint8List rgb = Uint8List(pixels * 3);
    final Uint8List alpha = Uint8List(pixels);
    int opaque = 255;
    final image.ImageData? data = source.data;
    if (data != null &&
        !source.hasPalette &&
        data.format == image.Format.uint8) {
      final Uint8List bytes = data.toUint8List();
      final int channels = data.numChannels;
      final bool hasAlpha = channels == 2 || channels == 4;
      final int green = channels < 3 ? 0 : 1;
      final int blue = channels < 3 ? 0 : 2;
      for (int y = 0; y < height; y++) {
        int from = y * data.rowStride;
        int to = y * width * 3;
        final int row = y * width;
        for (int x = 0; x < width; x++) {
          rgb[to] = bytes[from];
          rgb[to + 1] = bytes[from + green];
          rgb[to + 2] = bytes[from + blue];
          final int a = hasAlpha ? bytes[from + channels - 1] : 255;
          alpha[row + x] = a;
          opaque &= a;
          from += channels;
          to += 3;
        }
      }
    } else {
      // Palette and non-8-bit images are rare; read them through the codec's
      // accessors exactly once.
      final int channels = source.palette?.numChannels ?? source.numChannels;
      int to = 0;
      int index = 0;
      for (final image.Pixel pixel in source) {
        final num max = pixel.maxChannelValue;
        int to8(num value) => (value * 255 / max).round().clamp(0, 255);
        final int r = to8(pixel.r);
        rgb[to++] = r;
        rgb[to++] = channels < 3 ? r : to8(pixel.g);
        rgb[to++] = channels < 3 ? r : to8(pixel.b);
        final int a =
            channels == 2 || channels == 4 ? to8(pixel.a) : 255;
        alpha[index++] = a;
        opaque &= a;
      }
    }
    return SuperResolutionPixels._(
      width,
      height,
      rgb,
      opaque == 255 ? null : alpha,
    );
  }

  static final Float32List _unit = Float32List.fromList(<double>[
    for (int i = 0; i < 256; i++) i / 255,
  ]);

  /// Source byte offsets of each tile column, replicating the edge pixels.
  Int32List _columns(int originX, int tileSize) {
    final Int32List columns = Int32List(tileSize);
    for (int x = 0; x < tileSize; x++) {
      columns[x] = (originX + x).clamp(0, width - 1) * 3;
    }
    return columns;
  }

  /// Writes the edge-replicated square tile into [input] as planar 0..1 RGB.
  void fillTile(
    Float32List input, {
    required int originX,
    required int originY,
    required int tileSize,
  }) {
    final Int32List columns = _columns(originX, tileSize);
    final int plane = tileSize * tileSize;
    final Float32List unit = _unit;
    int index = 0;
    for (int y = 0; y < tileSize; y++) {
      final int row = (originY + y).clamp(0, height - 1) * width * 3;
      for (int x = 0; x < tileSize; x++) {
        final int from = row + columns[x];
        input[index] = unit[rgb[from]];
        input[plane + index] = unit[rgb[from + 1]];
        input[plane * 2 + index] = unit[rgb[from + 2]];
        index++;
      }
    }
  }

  image.Image paddedTileImage({
    required int originX,
    required int originY,
    required int tileSize,
  }) {
    final Int32List columns = _columns(originX, tileSize);
    final Uint8List bytes = Uint8List(tileSize * tileSize * 4);
    final Uint8List? alpha = this.alpha;
    int to = 0;
    for (int y = 0; y < tileSize; y++) {
      final int sy = (originY + y).clamp(0, height - 1);
      for (int x = 0; x < tileSize; x++) {
        final int from = sy * width * 3 + columns[x];
        bytes[to++] = rgb[from];
        bytes[to++] = rgb[from + 1];
        bytes[to++] = rgb[from + 2];
        bytes[to++] = alpha == null ? 255 : alpha[sy * width + columns[x] ~/ 3];
      }
    }
    return image.Image.fromBytes(
      width: tileSize,
      height: tileSize,
      bytes: bytes.buffer,
      numChannels: 4,
    );
  }
}

/// Copies the central core of a planar model output into the interleaved RGB
/// [strip].
void copySuperResolutionCore(
  Float32List output, {
  required int outputSide,
  required int cropOffset,
  required Uint8List strip,
  required int stripWidth,
  required int destinationX,
  required int width,
  required int height,
}) {
  final int plane = outputSide * outputSide;
  for (int y = 0; y < height; y++) {
    int from = (cropOffset + y) * outputSide + cropOffset;
    int to = (y * stripWidth + destinationX) * 3;
    for (int x = 0; x < width; x++) {
      strip[to] = _toByte(output[from]);
      strip[to + 1] = _toByte(output[plane + from]);
      strip[to + 2] = _toByte(output[plane * 2 + from]);
      from++;
      to += 3;
    }
  }
}

int _toByte(double value) {
  final double scaled = value * 255.0;
  // NaN fails both comparisons and becomes 0.
  if (scaled >= 255) {
    return 255;
  }
  return scaled > 0 ? scaled.round() : 0;
}

/// `width x height` itself when it fits [maxPixels], otherwise the largest size
/// within the budget that keeps the aspect ratio (up to integer rounding).
({int width, int height}) outputSizeFor(int width, int height, int maxPixels) {
  if (width * height <= maxPixels) {
    return (width: width, height: height);
  }
  final double factor = math.sqrt(maxPixels / (width * height));
  int w = math.max(1, (width * factor).floor());
  final int h = math.max(1, math.min(maxPixels, (height * factor).floor()));
  w = math.min(w, maxPixels ~/ h);
  return (width: w, height: h);
}

class SuperResolutionRaster {
  const SuperResolutionRaster(
    this.width,
    this.height,
    this.scanlines, {
    this.includePngFilterByte = true,
  });

  final int width;
  final int height;

  /// When true, each RGBA row is prefixed with PNG filter type 0.
  /// When false, rows are tightly packed RGBA suitable for direct WebP encoding.
  final bool includePngFilterByte;

  /// RGBA rows, optionally prefixed with PNG filter type 0.
  final Uint8List scanlines;
}

/// Receives full-resolution RGB rows top to bottom and writes the RGBA canvas,
/// area-averaging when the canvas is smaller.
///
/// Coverage is integer arithmetic on a `sourceWidth * width` grid, so a source
/// pixel straddling two destination pixels is split exactly and partial rows
/// carry over between strips: the result does not depend on strip borders.
class SuperResolutionRasterWriter {
  SuperResolutionRasterWriter({
    required this.sourceWidth,
    required this.sourceHeight,
    required this.width,
    required this.height,
    this.includePngFilterByte = true,
  }) : assert(width <= sourceWidth && height <= sourceHeight),
       _rowPrefix = includePngFilterByte ? 1 : 0,
       _rowStride = (includePngFilterByte ? 1 : 0) + width * 4,
       scanlines = Uint8List(
         height * ((includePngFilterByte ? 1 : 0) + width * 4),
       ),
       _resample = width != sourceWidth || height != sourceHeight {
    if (_resample) {
      _rowSum = Int64List(width * 3);
      _columnSum = Int64List(width * 3);
    }
  }

  final int sourceWidth;
  final int sourceHeight;
  final int width;
  final int height;
  final bool includePngFilterByte;
  final int _rowPrefix;
  final int _rowStride;
  final Uint8List scanlines;
  final bool _resample;
  late final Int64List _rowSum;
  late final Int64List _columnSum;
  int _sourceY = 0;
  int _y = 0;

  void addRow(Uint8List rgb, int offset) {
    if (!_resample) {
      int from = offset;
      int to = _sourceY++ * _rowStride + _rowPrefix;
      for (int x = 0; x < width; x++) {
        scanlines[to] = rgb[from];
        scanlines[to + 1] = rgb[from + 1];
        scanlines[to + 2] = rgb[from + 2];
        scanlines[to + 3] = 255;
        from += 3;
        to += 4;
      }
      return;
    }

    // Horizontal pass. A destination pixel is `sourceWidth` grid units wide, a
    // source pixel `width` units, so it touches at most two of them.
    final Int64List row = _rowSum;
    row.fillRange(0, row.length, 0);
    int from = offset;
    int to = 0;
    int remaining = sourceWidth;
    for (int x = 0; x < sourceWidth; x++) {
      final int r = rgb[from];
      final int g = rgb[from + 1];
      final int b = rgb[from + 2];
      from += 3;
      final int first = width < remaining ? width : remaining;
      row[to] += r * first;
      row[to + 1] += g * first;
      row[to + 2] += b * first;
      remaining -= first;
      if (remaining == 0) {
        to += 3;
        remaining = sourceWidth;
        final int rest = width - first;
        if (rest > 0) {
          row[to] += r * rest;
          row[to + 1] += g * rest;
          row[to + 2] += b * rest;
          remaining -= rest;
        }
      }
    }

    // Vertical pass.
    final int start = _sourceY++ * height;
    final int end = start + height;
    final int boundary = (_y + 1) * sourceHeight;
    final int first = math.min(end, boundary) - start;
    final Int64List column = _columnSum;
    for (int i = 0; i < column.length; i++) {
      column[i] += row[i] * first;
    }
    if (end < boundary) {
      return;
    }

    final int total = sourceWidth * sourceHeight;
    final int half = total ~/ 2;
    int out = _y * _rowStride + _rowPrefix;
    for (int i = 0; i < column.length; i += 3) {
      scanlines[out] = (column[i] + half) ~/ total;
      scanlines[out + 1] = (column[i + 1] + half) ~/ total;
      scanlines[out + 2] = (column[i + 2] + half) ~/ total;
      scanlines[out + 3] = 255;
      out += 4;
    }
    _y++;
    final int rest = height - first;
    for (int i = 0; i < column.length; i++) {
      column[i] = row[i] * rest;
    }
  }

  /// Bilinearly resizes the source alpha plane onto the canvas. Opaque sources
  /// keep the 255 already written by [addRow].
  void applyAlpha(SuperResolutionPixels source) {
    final Uint8List? alpha = source.alpha;
    if (alpha == null) {
      return;
    }
    final Int32List x0 = Int32List(width);
    final Int32List x1 = Int32List(width);
    final Float64List fx = Float64List(width);
    for (int x = 0; x < width; x++) {
      final double at = ((x + 0.5) * source.width / width - 0.5).clamp(
        0,
        source.width - 1,
      );
      x0[x] = at.floor();
      x1[x] = math.min(x0[x] + 1, source.width - 1);
      fx[x] = at - x0[x];
    }
    for (int y = 0; y < height; y++) {
      final double at = ((y + 0.5) * source.height / height - 0.5).clamp(
        0,
        source.height - 1,
      );
      final int y0 = at.floor();
      final double fy = at - y0;
      final int top = y0 * source.width;
      final int bottom = math.min(y0 + 1, source.height - 1) * source.width;
      int to = y * _rowStride + _rowPrefix + 3;
      for (int x = 0; x < width; x++) {
        final int left = x0[x];
        final int right = x1[x];
        final double a =
            alpha[top + left] +
            (alpha[top + right] - alpha[top + left]) * fx[x];
        final double b =
            alpha[bottom + left] +
            (alpha[bottom + right] - alpha[bottom + left]) * fx[x];
        scanlines[to] = (a + (b - a) * fy).round();
        to += 4;
      }
    }
  }
}
