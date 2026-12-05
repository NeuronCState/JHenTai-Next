import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/pages/read/layout/base/list_layout_logic_mixin.dart';
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

ItemPosition page(int index, double start, double end) =>
    ItemPosition(index: index, itemLeadingEdge: start, itemTrailingEdge: end);

void main() {
  test(
    'fully visible final page takes priority when the previous page shares the viewport',
    () {
      expect(
        continuousListReadIndex(
          [page(6, -0.2, 0.6), page(7, 0.6, 1)],
          8,
          atEnd: false,
        ),
        7,
      );
    },
  );

  test('final page can take up more than one screen', () {
    final positions = [page(6, -0.8, 0.05), page(7, 0.05, 1.4)];
    expect(continuousListReadIndex(positions, 8, atEnd: false), 6);
    expect(continuousListReadIndex(positions, 8, atEnd: true), 7);
  });

  test(
    'keeps the first visible page mid-gallery and ignores an empty viewport',
    () {
      expect(
        continuousListReadIndex(
          [page(2, 0, 0.5), page(3, 0.5, 1)],
          8,
          atEnd: false,
        ),
        2,
      );
      expect(continuousListReadIndex([], 8, atEnd: false), isNull);
    },
  );
}
