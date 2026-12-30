import 'dart:math' as math;
import 'dart:typed_data';

import 'package:image/image.dart' as img;

// SMPTE ST 2084 (PQ) EOTF constants.
const double _pqM1 = 2610.0 / 16384.0;
const double _pqM2 = (2523.0 / 4096.0) * 128.0;
const double _pqC1 = 3424.0 / 4096.0;
const double _pqC2 = (2413.0 / 4096.0) * 32.0;
const double _pqC3 = (2392.0 / 4096.0) * 32.0;

const int _lutSize = 4096;
const int _lutMaxIndex = _lutSize - 1;

/// Exact SMPTE ST 2084 PQ EOTF converting normalized PQ signal (`0..1`) into
/// absolute linear luminance in nits (`0..10000`).
double pqToNits(double value) {
  final double v = value.clamp(0.0, 1.0);
  if (v <= 0.0) {
    return 0.0;
  }
  final double vp = math.pow(v, 1.0 / _pqM2).toDouble();
  final double num = math.max(0.0, vp - _pqC1);
  final double den = _pqC2 - _pqC3 * vp;
  if (den <= 1e-12) {
    return 10000.0;
  }
  return math.pow(num / den, 1.0 / _pqM1).toDouble() * 10000.0;
}

/// Exact IEC 61966-2-1 linear-to-sRGB OETF (`0..1` -> `0..1`).
double linearToSrgb(double linear) {
  final double c = linear.clamp(0.0, 1.0);
  return c <= 0.0031308
      ? 12.92 * c
      : 1.055 * math.pow(c, 1.0 / 2.4).toDouble() - 0.055;
}

final Float64List _pqToNitsLut = Float64List.fromList(
  List<double>.generate(_lutSize, (int i) => pqToNits(i / _lutMaxIndex)),
);

final Float64List _linearToSrgbLut = Float64List.fromList(
  List<double>.generate(_lutSize, (int i) => linearToSrgb(i / _lutMaxIndex)),
);

double _sampleLut(Float64List lut, double value) {
  final double pos = value.clamp(0.0, 1.0) * _lutMaxIndex;
  final int i0 = pos.floor();
  if (i0 >= _lutMaxIndex) {
    return lut[_lutMaxIndex];
  }
  final double frac = pos - i0;
  return lut[i0] + (lut[i0 + 1] - lut[i0]) * frac;
}

/// Decodes one HDRTVNet++ output pixel (ST 2084 PQ-encoded BT.2020 RGB in
/// `0..1`) into display-ready 8-bit sRGB (`0..255`) using the ITU-R
/// BT.2020 -> BT.709 gamut matrix and hue-preserving extended Reinhard
/// luminance tone mapping.
({int r, int g, int b}) decodeHdrtvnetPqBt2020Pixel(
  double pqR,
  double pqG,
  double pqB, {
  double refWhiteNits = 160.0,
  double peakNits = 1000.0,
}) {
  final double r2020 = _sampleLut(_pqToNitsLut, pqR);
  final double g2020 = _sampleLut(_pqToNitsLut, pqG);
  final double b2020 = _sampleLut(_pqToNitsLut, pqB);

  // ITU-R BT.2020 linear RGB -> BT.709 / sRGB linear RGB.
  double r = math.max(0.0, 1.6604910 * r2020 - 0.5876411 * g2020 - 0.0728499 * b2020);
  double g = math.max(0.0, -0.1245505 * r2020 + 1.1328999 * g2020 - 0.0083494 * b2020);
  double b = math.max(0.0, -0.0181508 * r2020 - 0.1005789 * g2020 + 1.1187297 * b2020);

  // Normalize to diffuse SDR white and apply hue-preserving extended Reinhard.
  final double invRef = 1.0 / refWhiteNits;
  r *= invRef;
  g *= invRef;
  b *= invRef;

  final double lum = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  if (lum <= 1e-6) {
    return (r: 0, g: 0, b: 0);
  }
  final double wp = peakNits * invRef;
  final double mappedLum = lum * (1.0 + lum / (wp * wp)) / (1.0 + lum);
  final double scale = mappedLum / lum;

  final int sr = (_sampleLut(_linearToSrgbLut, r * scale) * 255.0).round().clamp(0, 255);
  final int sg = (_sampleLut(_linearToSrgbLut, g * scale) * 255.0).round().clamp(0, 255);
  final int sb = (_sampleLut(_linearToSrgbLut, b * scale) * 255.0).round().clamp(0, 255);
  return (r: sr, g: sg, b: sb);
}

/// Transfers the color/tone enhancement from a low-resolution pair
/// ([origSmall] -> [enhSmall]) onto the full-resolution [origFull] image using
/// bilinearly-sampled per-channel multiplicative gain `(enh + 8) / (orig + 8)`
/// so output keeps 100% of [origFull]'s native resolution and sharp edges
/// without black-line halos or extra ONNX memory.
img.Image applyHdrtvnetGainToFullRes({
  required img.Image origFull,
  required img.Image origSmall,
  required img.Image enhSmall,
}) {
  final int sw = origSmall.width;
  final int sh = origSmall.height;
  final int fw = origFull.width;
  final int fh = origFull.height;
  if (sw <= 0 || sh <= 0 || fw <= 0 || fh <= 0) {
    return origFull;
  }
  if (sw == fw && sh == fh) {
    return enhSmall;
  }

  final int sCount = sw * sh;
  final Float32List gainR = Float32List(sCount);
  final Float32List gainG = Float32List(sCount);
  final Float32List gainB = Float32List(sCount);
  for (int y = 0; y < sh; y++) {
    final int row = y * sw;
    for (int x = 0; x < sw; x++) {
      final img.Pixel o = origSmall.getPixel(x, y);
      final img.Pixel e = enhSmall.getPixel(x, y);
      final int idx = row + x;
      gainR[idx] = ((e.r + 8.0) / (o.r + 8.0)).clamp(0.4, 2.5);
      gainG[idx] = ((e.g + 8.0) / (o.g + 8.0)).clamp(0.4, 2.5);
      gainB[idx] = ((e.b + 8.0) / (o.b + 8.0)).clamp(0.4, 2.5);
    }
  }

  double sample(Float32List map, int x0, int y0, int x1, int y1, double fx, double fy) {
    final int r0 = y0 * sw;
    final int r1 = y1 * sw;
    final double v00 = map[r0 + x0];
    final double v10 = map[r0 + x1];
    final double v01 = map[r1 + x0];
    final double v11 = map[r1 + x1];
    final double top = v00 + (v10 - v00) * fx;
    final double bot = v01 + (v11 - v01) * fx;
    return top + (bot - top) * fy;
  }

  final img.Image out = img.Image(width: fw, height: fh);
  final double sxScale = fw > 1 ? (sw - 1) / (fw - 1) : 0.0;
  final double syScale = fh > 1 ? (sh - 1) / (fh - 1) : 0.0;
  for (int y = 0; y < fh; y++) {
    final double sy = y * syScale;
    final int y0 = sy.floor();
    final int y1 = math.min(y0 + 1, sh - 1);
    final double fy = sy - y0;
    for (int x = 0; x < fw; x++) {
      final double sx = x * sxScale;
      final int x0 = sx.floor();
      final int x1 = math.min(x0 + 1, sw - 1);
      final double fx = sx - x0;

      final img.Pixel p = origFull.getPixel(x, y);
      final double gR = sample(gainR, x0, y0, x1, y1, fx, fy);
      final double gG = sample(gainG, x0, y0, x1, y1, fx, fy);
      final double gB = sample(gainB, x0, y0, x1, y1, fx, fy);

      final int r = (p.r * gR).round().clamp(0, 255);
      final int g = (p.g * gG).round().clamp(0, 255);
      final int b = (p.b * gB).round().clamp(0, 255);
      out.setPixelRgb(x, y, r, g, b);
    }
  }
  return out;
}
