import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart';

/// Each lane is a local proxy, so real clients and files are used.
void main() {
  late Directory directory;
  late List<HttpServer> proxies;
  late EHRequest request;
  late List<Future<void> Function(HttpRequest request)> answers;
  late List<int> asked;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('jh-route-race');
    asked = <int>[0, 0];
    proxies = <HttpServer>[
      for (int i = 0; i < 2; i++)
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    ];
    for (int i = 0; i < 2; i++) {
      proxies[i].listen((HttpRequest r) async {
        asked[i]++;
        try {
          await answers[i](r);
        } on Object {
          // The client left.
        }
      });
    }
    request = EHRequest.withDio(Dio());
    request.setLocalRoutes(
      reserves: <NetworkRoute>{NetworkRoute.configured},
      unreachable: <NetworkRoute>{},
      speeds: <NetworkRoute, double>{},
    );
    request.setProxyLanes(<ProxyLane, double?>{
      // The first lane looks faster, so it is asked first.
      for (int i = 0; i < 2; i++)
        ProxyLane(
          index: i,
          port: proxies[i].port,
          username: 'u',
          password: 'p',
        ): i == 0 ? 2e6 : 1e6,
    });
  });

  tearDown(() async {
    for (final HttpServer proxy in proxies) {
      await proxy.close(force: true);
    }
    await directory.delete(recursive: true);
  });

  Future<void> full(HttpRequest r) async {
    r.response
      ..contentLength = 5000
      ..add(List<int>.filled(5000, 7));
    await r.response.close();
  }

  Future<List<String>> download() async {
    await request.download<Response<dynamic>>(
      url: 'http://node.hath.network/image.webp',
      path: '${directory.path}/image',
      useAllRoutes: true,
      hedgeAfter: const Duration(milliseconds: 200),
    );
    // Cancelled attempts clean up after themselves.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    return <String>[
      for (final FileSystemEntity f in directory.listSync())
        f.uri.pathSegments.last,
    ];
  }

  test('a silent route is overtaken and leaves no file behind', () async {
    answers = <Future<void> Function(HttpRequest)>[
      (_) => Completer<void>().future,
      full,
    ];
    final Stopwatch watch = Stopwatch()..start();
    expect(await download(), <String>['image']);
    expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
    expect(File('${directory.path}/image').lengthSync(), 5000);
    expect(asked, <int>[1, 1]);
  });

  test('a prompt route is the only one asked', () async {
    answers = <Future<void> Function(HttpRequest)>[full, full];
    expect(await download(), <String>['image']);
    expect(asked, <int>[1, 0]);
  });

  test('a transfer that crawls is replaced', () async {
    answers = <Future<void> Function(HttpRequest)>[
      (HttpRequest r) async {
        r.response
          ..bufferOutput = false
          ..contentLength = 3000000
          ..add(List<int>.filled(1000, 1));
        await r.response.flush();
        await Completer<void>().future;
      },
      full,
    ];
    expect(await download(), <String>['image']);
    expect(File('${directory.path}/image').lengthSync(), 5000);
    expect(asked, <int>[1, 1]);
  });
}
