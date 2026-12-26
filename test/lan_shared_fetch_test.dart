import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/lan_shared_fetch.dart';

const Duration _grace = Duration(milliseconds: 40);

class _Transfer {
  _Transfer(this.onProgress, this.cancellation);

  final LanFetchProgress onProgress;
  final LanRequestCancellation cancellation;
  final Completer<String?> done = Completer<String?>();
}

void main() {
  late LanSharedFetches<String> fetches;
  late List<_Transfer> transfers;

  setUp(() {
    fetches = LanSharedFetches<String>(grace: _grace);
    transfers = <_Transfer>[];
  });

  Future<String?> request({
    LanRequestCancellation? cancellation,
    bool refresh = false,
  }) => LanRequestOptions(cancellation: cancellation, refresh: refresh).run(
    () => fetches.run('page', (LanFetchProgress onProgress) {
      final _Transfer transfer = _Transfer(
        onProgress,
        LanRequestOptions.current.cancellation!,
      );
      transfers.add(transfer);
      return transfer.done.future;
    }),
  );

  test('concurrent requests share one transfer', () async {
    final Future<List<String?>> all = Future.wait([request(), request()]);
    transfers.single.done.complete('image');
    expect(await all, ['image', 'image']);
    expect(fetches.activeCount, 0);
  });

  test('one caller leaving does not disturb the other', () async {
    final LanRequestCancellation leaving = LanRequestCancellation();
    final Future<String?> left = request(cancellation: leaving);
    final Future<String?> stayed = request();
    leaving.cancel();
    expect(await left, isNull);
    await Future<void>.delayed(_grace * 3);
    expect(transfers.single.cancellation.isCancelled, isFalse);
    transfers.single.done.complete('image');
    expect(await stayed, 'image');
  });

  test('a page that comes straight back joins the same transfer', () async {
    final LanRequestCancellation leaving = LanRequestCancellation();
    final Future<String?> left = request(cancellation: leaving);
    leaving.cancel();
    await left;
    final Future<String?> back = request();
    await Future<void>.delayed(_grace * 3);
    expect(transfers.single.cancellation.isCancelled, isFalse);
    transfers.single.done.complete('image');
    expect(await back, 'image');
  });

  test('an abandoned transfer stops unless it is half done', () async {
    for (final (int received, bool stops) in const [(40, true), (50, false)]) {
      transfers.clear();
      final LanRequestCancellation leaving = LanRequestCancellation();
      final Future<String?> left = request(cancellation: leaving);
      transfers.single.onProgress(received, 100);
      leaving.cancel();
      await left;
      await Future<void>.delayed(_grace * 3);
      expect(transfers.single.cancellation.isCancelled, stops);
      transfers.single.done.complete(null);
      await pumpEventQueue();
    }
  });

  test('a refresh transfers again', () async {
    final Future<String?> first = request();
    final Future<String?> second = request(refresh: true);
    expect(transfers, hasLength(2));
    transfers[0].done.complete('broken');
    transfers[1].done.complete('good');
    expect(await first, 'broken');
    expect(await second, 'good');
    expect(fetches.activeCount, 0);
  });

  test('a failure reaches the caller and frees the key', () async {
    final Future<String?> failed = request();
    transfers.single.done.completeError(StateError('disk full'));
    await expectLater(failed, throwsStateError);
    expect(fetches.activeCount, 0);
  });

  test('recent pages are bounded by size', () {
    final LanRecentBytes<int> recent = LanRecentBytes<int>(maxBytes: 10);
    recent.put('a', 1, Uint8List(4));
    recent.put('b', 2, Uint8List(4));
    recent.get('a');
    recent.put('c', 3, Uint8List(4));
    expect(recent.get('a')?.value, 1);
    expect(recent.get('b'), isNull);
    recent.put('big', 4, Uint8List(11));
    expect(recent.get('big'), isNull);
    expect(recent.get('c')?.value, 3);
  });
}
