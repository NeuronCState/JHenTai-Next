import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/lan_page_thumbnail.dart';

void main() {
  test('pages are ordered outward from the current one', () {
    List<int> order(int center, int count, int radius) =>
        outwardPages(
          center: center,
          pageCount: count,
          radius: radius,
        ).toList();
    expect(order(5, 20, 3), [5, 6, 4, 7, 3, 8, 2]);
    expect(order(0, 3, 5), [0, 1, 2]);
    expect(order(2, 3, 5), [2, 1, 0]);
  });

  test('a jump redirects the queue without repeating pages', () async {
    final Map<int, Completer<List<int>?>> requests = {};
    final List<int> loaded = <int>[];
    final LanThumbnailFiller filler = LanThumbnailFiller(
      pageCount: 100,
      concurrency: 2,
      fetch:
          (int index) =>
              (requests[index] = Completer<List<int>?>()).future,
      onLoaded: (int index, Uint8List _) => loaded.add(index),
    );
    filler.focus(10);
    expect(requests.keys, [10, 11]);

    filler.focus(50);
    expect(requests.keys, [10, 11]);
    requests[10]!.complete([1]);
    requests[11]!.complete([1]);
    await pumpEventQueue();
    expect(requests.keys, [10, 11, 50, 51]);
    expect(loaded, [10, 11]);

    filler.dispose();
    requests[50]!.complete([1]);
    await pumpEventQueue();
    expect(loaded, [10, 11]);
    expect(requests, hasLength(4));
  });

  test('a host without previews is not asked for every page', () async {
    int asked = 0;
    final LanThumbnailFiller filler = LanThumbnailFiller(
      pageCount: 500,
      fetch: (_) async {
        asked++;
        return null;
      },
      onLoaded: (_, _) => fail('nothing was loaded'),
    );
    addTearDown(filler.dispose);
    filler.focus(100);
    await pumpEventQueue();
    expect(asked, lessThan(12));
  });

  test('the host cache drops the previews used longest ago', () {
    final LanPageThumbnailCache cache = LanPageThumbnailCache(maxBytes: 10);
    cache['a'] = Uint8List(4);
    cache['b'] = Uint8List(4);
    expect(cache['a'], isNotNull);
    cache['c'] = Uint8List(4);
    expect(cache['b'], isNull);
    expect(cache['a'], isNotNull);
    expect(cache.totalBytes, 8);
    cache['a'] = Uint8List(1);
    expect(cache.totalBytes, 5);
  });
}
