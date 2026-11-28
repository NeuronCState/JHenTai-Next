import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:extended_image_library/extended_image_library.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late HttpServer server;
  late String url;
  late int requests;
  late StreamSubscription<HttpRequest> subscription;
  late Future<void> Function(HttpRequest request) handler;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    url = 'http://${server.address.host}:${server.port}/image.jpg';
    requests = 0;
    subscription = server.listen((request) async {
      requests++;
      await handler(request);
    });
  });

  tearDown(() async {
    await subscription.cancel();
    await server.close(force: true);
  });

  ExtendedNetworkImageProvider provider({
    int retries = 1,
    Duration timeout = const Duration(seconds: 2),
    CancellationToken? token,
  }) => ExtendedNetworkImageProvider(
    url,
    cache: false,
    retries: retries,
    timeLimit: timeout,
    cancelToken: token,
    printError: false,
  );

  Future<void> bytes(HttpRequest request) async {
    request.response.add(<int>[1, 2, 3, 4]);
    await request.response.close();
  }

  Future<Object> loadFailure(ExtendedNetworkImageProvider image) {
    final Completer<Object> failure = Completer<Object>();
    // ignore: invalid_use_of_protected_member
    final ImageStreamCompleter stream = image.loadImage(image, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) {
      throw StateError('An HTTP failure must not reach image decoding');
    });
    late ImageStreamListener listener;
    listener = ImageStreamListener(
      (ImageInfo image, bool sync) {
        fail('Unexpected successful image');
      },
      onError: (Object error, StackTrace? stackTrace) {
        stream.removeListener(listener);
        failure.complete(error);
      },
    );
    stream.addListener(listener);
    return failure.future;
  }

  test('temporary 503 retries a whole GET and recovers', () async {
    handler = (request) async {
      if (requests == 1) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      } else {
        await bytes(request);
      }
    };
    expect(await provider().getNetworkImageData(), <int>[1, 2, 3, 4]);
    expect(requests, 2);
  });

  test(
    'exhausted transient retries keep the configured budget without a second round',
    () async {
      handler = (request) async {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
      };
      final Object error = await loadFailure(provider(retries: 1));
      expect(
        error,
        isA<ExtendedImageNetworkException>().having(
          (e) => e.statusCode,
          'status',
          503,
        ),
      );
      expect(requests, 2);
    },
  );

  test(
    'broken response body retries instead of returning a partial image',
    () async {
      handler = (request) async {
        if (requests == 1) {
          final Socket socket = await request.response.detachSocket(
            writeHeaders: false,
          );
          socket.add(
            utf8.encode(
              'HTTP/1.1 200 OK\r\nContent-Length: 8\r\nConnection: close\r\n\r\n',
            ),
          );
          socket.add(<int>[1, 2]);
          await socket.flush();
          await socket.close();
        } else {
          await bytes(request);
        }
      };
      expect(await provider().getNetworkImageData(), <int>[1, 2, 3, 4]);
      expect(requests, 2);
    },
  );

  test('idle body timeout aborts and recovers on a bounded retry', () async {
    handler = (request) async {
      if (requests == 1) {
        request.response.bufferOutput = false;
        request.response.add(<int>[1]);
        await request.response.flush();
      } else {
        await bytes(request);
      }
    };
    expect(
      await provider(
        timeout: const Duration(milliseconds: 80),
      ).getNetworkImageData(),
      <int>[1, 2, 3, 4],
    );
    expect(requests, 2);
  });

  test(
    'response-header deadline terminates rather than waiting forever',
    () async {
      handler = (_) async {};
      final Stopwatch clock = Stopwatch()..start();
      expect(
        await provider(
          retries: 0,
          timeout: const Duration(milliseconds: 80),
        ).getNetworkImageData(),
        isNull,
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 1)));
      expect(requests, 1);
    },
  );

  test('403 is preserved for URL refresh without same-URL retries', () async {
    handler = (request) async {
      request.response.statusCode = HttpStatus.forbidden;
      await request.response.close();
    };
    final Object error = await loadFailure(provider(retries: 3));
    expect(
      error,
      isA<ExtendedImageNetworkException>()
          .having((e) => e.statusCode, 'status', 403)
          .having((e) => e.requiresUrlRefresh, 'refresh', true),
    );
    expect(requests, 1);
  });

  test(
    '429 carries Retry-After and blocks immediate manual requests',
    () async {
      handler = (request) async {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(HttpHeaders.retryAfterHeader, '1');
        await request.response.close();
      };
      final Object error = await loadFailure(provider(retries: 3));
      expect(
        error,
        isA<ExtendedImageNetworkException>().having(
          (e) => e.retryAfter,
          'cooldown',
          const Duration(seconds: 1),
        ),
      );
      expect(await provider().getNetworkImageData(), isNull);
      expect(requests, 1);
      await Future<void>.delayed(const Duration(milliseconds: 1050));
      handler = bytes;
      expect(await provider().getNetworkImageData(), <int>[1, 2, 3, 4]);
      expect(requests, 2);
    },
  );

  test(
    'malformed Retry-After retains 429 and uses the fallback cooldown',
    () async {
      handler = (request) async {
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(
          HttpHeaders.retryAfterHeader,
          'not-a-date',
        );
        await request.response.close();
      };
      final Object error = await loadFailure(provider(retries: 3));
      expect(
        error,
        isA<ExtendedImageNetworkException>()
            .having((e) => e.statusCode, 'status', 429)
            .having(
              (e) => e.retryAfter,
              'fallback pause',
              const Duration(seconds: 5),
            ),
      );
      expect(requests, 1);
    },
  );

  test(
    'HTTP-date Retry-After survives as a cooldown and 509 is terminal',
    () async {
      handler = (request) async {
        request.response.statusCode = 509;
        request.response.headers.set(
          HttpHeaders.retryAfterHeader,
          HttpDate.format(DateTime.now().add(const Duration(seconds: 30))),
        );
        await request.response.close();
      };
      final Object error = await loadFailure(provider(retries: 3));
      expect(
        error,
        isA<ExtendedImageNetworkException>()
            .having((e) => e.statusCode, 'status', 509)
            .having((e) => e.isTransient, 'retryable', false)
            .having(
              (e) => e.retryAfter!.inSeconds,
              'cooldown',
              greaterThan(28),
            ),
      );
      final Object blocked = await loadFailure(provider());
      expect(
        blocked,
        isA<ExtendedImageNetworkException>().having(
          (e) => e.statusCode,
          'status',
          509,
        ),
      );
      expect(requests, 1);
    },
  );

  test(
    'concurrent rate limits never shorten an existing origin deadline',
    () async {
      final Completer<void> secondResponse = Completer<void>();
      handler = (request) async {
        final int ordinal = requests;
        if (ordinal == 2) {
          await secondResponse.future;
        }
        request.response.statusCode = HttpStatus.tooManyRequests;
        request.response.headers.set(
          HttpHeaders.retryAfterHeader,
          ordinal == 1 ? '30' : '1',
        );
        await request.response.close();
      };
      final first = loadFailure(provider());
      final second = loadFailure(provider());
      await Future.any(<Future<Object>>[first, second]);
      secondResponse.complete();
      await Future.wait(<Future<Object>>[first, second]);
      final Object blocked = await loadFailure(provider());
      expect(
        blocked,
        isA<ExtendedImageNetworkException>().having(
          (e) => e.retryAfter!.inSeconds,
          'longest cooldown',
          greaterThan(28),
        ),
      );
      expect(requests, 2);
    },
  );

  test('cancelling a body transfer stops retries', () async {
    final Completer<void> started = Completer<void>();
    handler = (request) async {
      request.response.bufferOutput = false;
      request.response.add(<int>[1]);
      await request.response.flush();
      started.complete();
    };
    final CancellationToken token = CancellationToken();
    final Future<Uint8List?> result =
        provider(token: token).getNetworkImageData();
    final Future<void> failure = expectLater(
      result,
      throwsA(isA<StateError>()),
    );
    await started.future;
    token.cancel();
    await failure;
    expect(requests, 1);
  });

  test('gzip content decoding still works', () async {
    handler = (request) async {
      request.response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      request.response.add(gzip.encode(<int>[1, 2, 3, 4]));
      await request.response.close();
    };
    expect(await provider().getNetworkImageData(), <int>[1, 2, 3, 4]);
  });
}
