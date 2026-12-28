import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/widget/read_page_image_translation_overlay.dart';

void main() {
  test('reader overlay follows the contained image, not the full page slot', () {
    // A portrait manga page placed into a square reader slot leaves horizontal
    // gutters. OCR coordinates must be transformed into the centered portrait
    // image, never stretched across the whole square slot.
    final Rect visible = translationOverlayVisibleImageRect(
      sourceSize: const Size(1000, 2000),
      canvasSize: const Size(1000, 1000),
    );

    expect(visible, const Rect.fromLTWH(250, 0, 500, 1000));
  });

  test(
    'reader overlay keeps an exact match when page and slot share aspect',
    () {
      final Rect visible = translationOverlayVisibleImageRect(
        sourceSize: const Size(1056, 1396),
        canvasSize: const Size(528, 698),
      );

      expect(visible, const Rect.fromLTWH(0, 0, 528, 698));
    },
  );

  group('resolveNonOverlappingBubbleRects', () {
    test('leaves disjoint rects untouched', () {
      const a = Rect.fromLTWH(10, 10, 100, 50);
      const b = Rect.fromLTWH(200, 10, 100, 50);
      final out = resolveNonOverlappingBubbleRects(const [a, b]);
      expect(out, const [a, b]);
    });

    test('splits overlapping loose horizontal boxes at overlap midpoint', () {
      const a = Rect.fromLTWH(0, 0, 120, 60);
      const b = Rect.fromLTWH(100, 0, 120, 60);
      final out = resolveNonOverlappingBubbleRects(const [a, b]);
      expect(out[0].overlaps(out[1]), isFalse);
      expect(out[0].right, lessThan(out[1].left));
    });

    test('splits overlapping loose vertical boxes at overlap midpoint', () {
      const a = Rect.fromLTWH(0, 0, 160, 80);
      const b = Rect.fromLTWH(0, 60, 160, 80);
      final out = resolveNonOverlappingBubbleRects(const [a, b]);
      expect(out[0].overlaps(out[1]), isFalse);
      expect(out[0].bottom, lessThan(out[1].top));
    });

    test('preserves container-backed anchor and trims loose neighbor', () {
      const anchor = Rect.fromLTWH(0, 0, 120, 100);
      const loose = Rect.fromLTWH(90, 10, 140, 80);
      final out = resolveNonOverlappingBubbleRects(
        const [anchor, loose],
        anchored: const [true, false],
      );
      expect(out[0], anchor);
      expect(out[1].left, greaterThanOrEqualTo(anchor.right));
      expect(out[0].overlaps(out[1]), isFalse);
    });

    test('never collapses a rect completely when overlapped', () {
      const big = Rect.fromLTWH(0, 0, 200, 200);
      const small = Rect.fromLTWH(40, 40, 50, 50);
      final out = resolveNonOverlappingBubbleRects(const [big, small]);
      expect(out[0].width, greaterThanOrEqualTo(16));
      expect(out[0].height, greaterThanOrEqualTo(16));
      expect(out[1].width, greaterThanOrEqualTo(16));
      expect(out[1].height, greaterThanOrEqualTo(16));
    });
  });
}
