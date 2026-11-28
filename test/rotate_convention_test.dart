import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as image;
import 'package:jhentai/src/utils/oriented_rect.dart';

void main() {
  test('restores a rotated OCR box near the bottom of a tall page margin', () {
    final image.Image margin = image.Image(
      width: 11,
      height: 80,
      numChannels: 3,
    );
    for (int x = 3; x <= 5; x++) {
      for (int y = 60; y <= 66; y++) {
        margin.setPixelRgb(x, y, 255, 255, 255);
      }
    }

    final rotated = image.copyRotate(margin, angle: 90);
    final detected = minAreaRect([
      for (final pixel in rotated)
        if (pixel.r > 128) (pixel.x.toDouble(), pixel.y.toDouble()),
    ]);
    final (left, top, width, height) =
        restoreClockwiseRotatedCropRect(
          detected,
          cropHeight: margin.height,
          cropLeft: 100,
        ).bbox;

    expect(left, closeTo(103, 1e-6));
    expect(top, closeTo(60, 1e-6));
    expect(width, closeTo(2, 1e-6));
    expect(height, closeTo(6, 1e-6));
  });
}
