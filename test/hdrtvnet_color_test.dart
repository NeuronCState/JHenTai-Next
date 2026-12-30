import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/service/inference/hdrtvnet_color.dart';

void main() {
  group('HDRTVNet++ PQ/BT.2020 -> sRGB decoding', () {
    test('pqToNits matches SMPTE ST 2084 reference points', () {
      expect(pqToNits(0.0), 0.0);
      expect(pqToNits(0.508), closeTo(100.0, 2.0));
      expect(pqToNits(0.58), closeTo(202.0, 3.0));
      expect(pqToNits(0.75), closeTo(983.0, 10.0));
      expect(pqToNits(1.0), closeTo(10000.0, 1.0));
    });

    test('decodeHdrtvnetPqBt2020Pixel restores contrast and preserves neutral gray', () {
      final ({int r, int g, int b}) shadow = decodeHdrtvnetPqBt2020Pixel(0.15, 0.15, 0.15);
      expect(shadow.r, lessThan(20));
      expect(shadow.r, shadow.g);
      expect(shadow.g, shadow.b);

      final ({int r, int g, int b}) white = decodeHdrtvnetPqBt2020Pixel(0.58, 0.58, 0.58);
      expect(white.r, greaterThanOrEqualTo(200));
      expect(white.r, white.g);
      expect(white.g, white.b);

      final ({int r, int g, int b}) peak = decodeHdrtvnetPqBt2020Pixel(0.75, 0.75, 0.75);
      expect(peak.r, greaterThanOrEqualTo(254));
      expect(peak.r, peak.g);
      expect(peak.g, peak.b);
    });

    test('applyHdrtvnetGainToFullRes preserves full resolution and black pixels', () {
      final img.Image origFull = img.Image(width: 8, height: 6);
      final img.Image origSmall = img.Image(width: 4, height: 3);
      final img.Image enhSmall = img.Image(width: 4, height: 3);

      for (int y = 0; y < origFull.height; y++) {
        for (int x = 0; x < origFull.width; x++) {
          if (x < 2) {
            origFull.setPixelRgb(x, y, 0, 0, 0);
          } else {
            origFull.setPixelRgb(x, y, 100, 100, 100);
          }
        }
      }
      for (int y = 0; y < origSmall.height; y++) {
        for (int x = 0; x < origSmall.width; x++) {
          origSmall.setPixelRgb(x, y, 100, 100, 100);
          // 1.25x brightness boost with slight warm tint
          enhSmall.setPixelRgb(x, y, 127, 120, 110);
        }
      }

      final img.Image out = applyHdrtvnetGainToFullRes(
        origFull: origFull,
        origSmall: origSmall,
        enhSmall: enhSmall,
      );
      expect(out.width, origFull.width);
      expect(out.height, origFull.height);

      // Pure black stays pure black (no gray halo).
      final img.Pixel black = out.getPixel(0, 0);
      expect(black.r, 0);
      expect(black.g, 0);
      expect(black.b, 0);

      // Midtone inherits color/brightness boost smoothly.
      final img.Pixel mid = out.getPixel(6, 3);
      expect(mid.r, greaterThan(120));
      expect(mid.g, greaterThan(110));
      expect(mid.b, greaterThan(100));
    });
  });
}
