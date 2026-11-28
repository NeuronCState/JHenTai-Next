import 'dart:async';
import 'dart:io';

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/reader_image_prefetch_queue.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as path;

void main() {
  late Directory directory;
  late HttpServer server;
  late String url;
  late List<HttpRequest> requests;
  late StreamSubscription<HttpRequest> subscription;
  late StreamController<void> arrivals;
  void Function(HttpRequest)? responder;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('image-coalescing');
    extendedImageDiskCacheDirectory = directory.path;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://${server.address.host}:${server.port}/image.jpg';
    requests = <HttpRequest>[];
    arrivals = StreamController<void>.broadcast();
    responder = null;
    subscription = server.listen((HttpRequest request) {
      if (responder != null) {
        responder!(request);
        return;
      }
      requests.add(request);
      arrivals.add(null);
    });
  });

  tearDown(() async {
    await subscription.cancel();
    await server.close(force: true);
    await arrivals.close();
    extendedImageDiskCacheDirectory = null;
    await directory.delete(recursive: true);
  });

  Future<void> waitForRequests(int count) async {
    while (requests.length < count) {
      await arrivals.stream.first.timeout(const Duration(seconds: 5));
    }
  }

  Future<void> respond(int index, {int status = HttpStatus.ok}) async {
    requests[index].response.statusCode = status;
    requests[index].response.add(<int>[1, 2, 3, 4]);
    await requests[index].response.close();
  }

  ExtendedNetworkImageProvider provider({
    CancellationToken? token,
    Map<String, String>? headers,
    bool cache = true,
  }) => ExtendedNetworkImageProvider(
    url,
    cache: cache,
    cacheKey: normalizedImageCacheKey(url),
    cancelToken: token,
    headers: headers,
    printError: false,
    retries: 3,
  );

  test('visible reader joins in-flight prefetch and receives progress', () async {
    final Future<bool> prefetch = prefetchReaderImageToDisk(url);
    await waitForRequests(1);
    final StreamController<ImageChunkEvent> progress =
        StreamController<ImageChunkEvent>();
    final Future<List<ImageChunkEvent>> events = progress.stream.toList();
    final visible = provider().getNetworkImageData(chunkEvents: progress);
    // Several concurrent widgets (including different decode sizes) share bytes.
    final additional = List.generate(
      12,
      (_) => provider().getNetworkImageData(),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(requests, hasLength(1));
    expect(await directory.list().toList(), isEmpty);
    await respond(0);
    expect(await prefetch, isTrue);
    expect(await visible, <int>[1, 2, 3, 4]);
    expect(await Future.wait(additional), everyElement(<int>[1, 2, 3, 4]));
    expect((await events).last.cumulativeBytesLoaded, 4);
    expect(requests, hasLength(1));
    expect(await provider().getNetworkImageData(), <int>[1, 2, 3, 4]);
    expect(requests, hasLength(1));
    expect(
      (await directory.list().toList()).map((e) => path.basename(e.path)),
      <String>[normalizedImageCacheKey(url)],
    );
  });

  test('failed prefetch leaves the reader its own attempt', () async {
    final Future<bool> prefetch = prefetchReaderImageToDisk(url);
    await waitForRequests(1);
    final visible = provider().getNetworkImageData();
    await Future<void>.delayed(const Duration(milliseconds: 30));
    await respond(0, status: HttpStatus.forbidden);
    expect(await prefetch, isFalse);
    await waitForRequests(2);
    await respond(1);
    expect(await visible, <int>[1, 2, 3, 4]);
    expect(requests, hasLength(2));
  });

  test(
    'cancelled foreground request cannot cancel the prefetch owner',
    () async {
      final Future<bool> prefetch = prefetchReaderImageToDisk(url);
      await waitForRequests(1);
      final CancellationToken token = CancellationToken();
      final foreground = provider(token: token).getNetworkImageData();
      final failure = expectLater(foreground, throwsA(isA<StateError>()));
      await waitForRequests(2);
      token.cancel();
      await failure;
      await respond(0);
      expect(await prefetch, isTrue);
      await respond(1);
    },
  );

  test('different request headers do not share authorization', () async {
    final first =
        provider(
          headers: <String, String>{'X-User': 'a'},
        ).getNetworkImageData();
    await waitForRequests(1);
    final second =
        provider(
          headers: <String, String>{'X-User': 'b'},
        ).getNetworkImageData();
    await waitForRequests(2);
    await respond(0);
    await respond(1);
    expect(await first, <int>[1, 2, 3, 4]);
    expect(await second, <int>[1, 2, 3, 4]);
  });

  test('cache-disabled requests remain independent', () async {
    final first = provider(cache: false).getNetworkImageData();
    final second = provider(cache: false).getNetworkImageData();
    await waitForRequests(2);
    await respond(0);
    await respond(1);
    await Future.wait([first, second]);
    expect(await directory.list().toList(), isEmpty);
  });

  test(
    'benchmark coalesced compressed bytes against independent cache misses',
    () async {
      final List<int> payload = List<int>.filled(512 * 1024, 7);
      int transferred = 0;
      int requestCount = 0;
      responder = (HttpRequest request) async {
        requestCount++;
        await Future<void>.delayed(const Duration(milliseconds: 30));
        transferred += payload.length;
        request.response.add(payload);
        await request.response.close();
      };

      const int consumers = 16;
      final Stopwatch baselineTimer = Stopwatch()..start();
      final baseline = await Future.wait(
        List.generate(
          consumers,
          (_) => provider(cache: false).getNetworkImageData(),
        ),
      );
      baselineTimer.stop();
      expect(
        baseline.every((bytes) => bytes?.length == payload.length),
        isTrue,
      );
      expect(requestCount, consumers);
      expect(transferred, consumers * payload.length);
      final int baselineBytes = transferred;

      transferred = 0;
      requestCount = 0;
      final Stopwatch coalescedTimer = Stopwatch()..start();
      final coalesced = await Future.wait(
        List.generate(consumers, (_) => provider().getNetworkImageData()),
      );
      coalescedTimer.stop();
      expect(
        coalesced.every((bytes) => bytes?.length == payload.length),
        isTrue,
      );
      expect(requestCount, 1);
      expect(transferred, payload.length);
      // Timings characterize this local fixture, not real server/WAN latency.
      debugPrint(
        'Compressed-byte benchmark ($consumers consumers, ${payload.length} bytes): '
        'independent=$consumers requests/$baselineBytes bytes/${baselineTimer.elapsedMilliseconds}ms; '
        'coalesced=$requestCount request/$transferred bytes/${coalescedTimer.elapsedMilliseconds}ms',
      );
    },
  );
}
