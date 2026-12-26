import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_socks_proxy/socks_proxy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:j_downloader/j_downloader.dart';
import 'package:jhentai/src/service/engine/aria2_downloader.dart';
import 'package:jhentai/src/service/engine/download/app_download_proxy.dart';
import 'package:jhentai/src/service/engine/download/dart_download_engine.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/engine/download/download_job.dart';
import 'package:jhentai/src/service/engine/download/selecting_download_engine.dart';

import 'support/download_test_server.dart';

const DownloadRetryPolicy _policy = DownloadRetryPolicy(
  maxAttempts: 4,
  stallTimeout: Duration(seconds: 1),
  baseDelay: Duration(milliseconds: 50),
  maxDelay: Duration(milliseconds: 200),
);

const int _size = 4 * 1024 * 1024;

Future<void> main() async {
  final String? binary = await Aria2Downloader.resolveBinaryPath();
  final List<int> payload = testPayload(_size);
  final String digest = sha256.convert(payload).toString();

  late Directory root;
  late DownloadTestServer server;
  late File target;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jh-download-');
    target = File('${root.path}/model.bin');
    server = await DownloadTestServer.start(payload);
  });

  tearDown(() async {
    await server.close();
    await root.delete(recursive: true);
  });

  DownloadRequest request({
    List<Uri>? uris,
    String? sha,
    bool noSha = false,
    int? size = _size,
    int connections = 4,
    int? speedLimit,
    Map<String, String> headers = const <String, String>{},
    DownloadProxy proxy = const DownloadProxy.direct(),
  }) => DownloadRequest(
    uris: uris ?? <Uri>[server.uri()],
    targetFile: target,
    sha256: noSha ? null : sha ?? digest,
    expectedSize: size,
    maxConnections: connections,
    minSegmentSize: 1 << 20,
    speedLimitBytesPerSecond: speedLimit,
    headers: headers,
    proxy: proxy,
  );

  Future<List<String>> files() async => <String>[
    await for (final FileSystemEntity entity in root.list())
      entity.uri.pathSegments.last,
  ]..sort();

  Future<void> until(bool Function() condition) async {
    final Stopwatch clock = Stopwatch()..start();
    while (!condition()) {
      if (clock.elapsed > const Duration(seconds: 15)) {
        fail('condition not reached');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  /// Starts a throttled download and returns once roughly a quarter arrived.
  Future<(DownloadHandle, List<DownloadProgress>)> partway(
    DownloadEngine engine, {
    bool noSha = false,
  }) async {
    server.delay = const Duration(milliseconds: 80);
    final DownloadHandle handle = engine.start(request(noSha: noSha));
    final List<DownloadProgress> seen = <DownloadProgress>[];
    handle.progress.listen(seen.add);
    await until(() => seen.any((p) => p.receivedBytes > _size ~/ 4));
    return (handle, seen);
  }

  void contract(String name, DownloadEngine Function() create) {
    group('$name engine', () {
      late DownloadEngine engine;

      setUp(() => engine = create());
      tearDown(() => engine.dispose());

      test('downloads in ranges, verifies and leaves only the file', () async {
        final DownloadHandle handle = engine.start(request());
        final List<DownloadProgress> seen = <DownloadProgress>[];
        final Future<void> done = handle.progress.forEach(seen.add);
        await handle.result;
        await done;
        expect(await target.readAsBytes(), payload);
        expect(await files(), <String>['model.bin']);
        expect(seen.last.status, DownloadStatus.completed);
        expect(seen.last.receivedBytes, _size);
        expect(server.transfers.length, greaterThan(1));
      });

      test('works with a server that ignores Range', () async {
        server.supportRange = false;
        await engine.start(request()).result;
        expect(await target.readAsBytes(), payload);
        expect(await files(), <String>['model.bin']);
      });

      test('works when the size is unknown in advance', () async {
        await engine.start(request(size: null)).result;
        expect(await target.readAsBytes(), payload);
      });

      test('recovers from dropped connections', () async {
        server.drops = 3;
        await engine.start(request()).result;
        expect(await target.readAsBytes(), payload);
        expect(server.drops, 0);
      });

      test('recovers from a stalled response', () async {
        server.stalls = 1;
        await engine.start(request(connections: 1)).result;
        expect(await target.readAsBytes(), payload);
        expect(server.transfers.length, greaterThan(1));
      });

      test('gives up on a server that always stalls', () async {
        // A socket that accepts and never answers.
        final ServerSocket silent = await ServerSocket.bind(
          InternetAddress.loopbackIPv4,
          0,
        );
        final List<Socket> sockets = <Socket>[];
        silent.listen(sockets.add);
        try {
          await expectLater(
            engine
                .start(
                  request(
                    uris: <Uri>[
                      Uri.parse('http://127.0.0.1:${silent.port}/x'),
                    ],
                  ),
                )
                .result,
            throwsA(isA<DownloadNetworkException>()),
          );
        } finally {
          for (final Socket socket in sockets) {
            socket.destroy();
          }
          await silent.close();
        }
      }, timeout: const Timeout(Duration(seconds: 40)));

      test('fails promptly on 404 and keeps the existing file', () async {
        await target.writeAsString('good old file');
        server.status = HttpStatus.notFound;
        final Stopwatch clock = Stopwatch()..start();
        await expectLater(
          engine.start(request()).result,
          throwsA(
            isA<DownloadHttpException>().having(
              (e) => e.statusCode,
              'statusCode',
              404,
            ),
          ),
        );
        expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
        // At most one request per segment: no retry loop.
        expect(server.requests.length, lessThanOrEqualTo(4));
        expect(await target.readAsString(), 'good old file');
      });

      test('retries a temporary 503', () async {
        server
          ..status = HttpStatus.serviceUnavailable
          ..statusCount = 2;
        await engine.start(request()).result;
        expect(await target.readAsBytes(), payload);
      });

      test('gives up on a persistent 503', () async {
        server.status = HttpStatus.serviceUnavailable;
        await expectLater(
          engine.start(request(connections: 1)).result,
          throwsA(
            isA<DownloadHttpException>().having(
              (e) => e.statusCode,
              'statusCode',
              503,
            ),
          ),
        );
        expect(server.requests.length, _policy.maxAttempts);
      });

      test('falls over to a mirror', () async {
        await engine
            .start(
              request(
                uris: <Uri>[server.uri('/missing'), server.uri()],
                connections: 1,
              ),
            )
            .result;
        expect(await target.readAsBytes(), payload);
      });

      test('a wrong checksum never replaces a good file', () async {
        await target.writeAsString('good old file');
        await expectLater(
          engine.start(request(sha: 'f' * 64)).result,
          throwsA(isA<DownloadChecksumException>()),
        );
        expect(await target.readAsString(), 'good old file');
        expect(await files(), <String>['model.bin']);
      });

      test('a wrong size never replaces a good file', () async {
        await target.writeAsString('good old file');
        await expectLater(
          engine.start(request(size: _size + 1)).result,
          throwsA(isA<DownloadChecksumException>()),
        );
        expect(await target.readAsString(), 'good old file');
        expect(await files(), <String>['model.bin']);
      });

      test('a successful download replaces the old file', () async {
        await target.writeAsString('old version');
        await engine.start(request()).result;
        expect(await target.readAsBytes(), payload);
      });

      test('pause keeps data and stops traffic; resume finishes', () async {
        final (DownloadHandle handle, List<DownloadProgress> seen) =
            await partway(engine);
        await handle.pause();
        expect(await engine.partialBytes(target), greaterThan(0));
        final int requests = server.requests.length;
        await Future<void>.delayed(const Duration(milliseconds: 500));
        expect(server.requests.length, requests);
        expect(seen.last.status, DownloadStatus.paused);
        server.delay = null;
        server.requests.clear();
        await handle.resume();
        await handle.result;
        expect(await target.readAsBytes(), payload);
        _expectResumed(server);
      });

      test('cancel removes all partial files', () async {
        final (DownloadHandle handle, _) = await partway(engine);
        await handle.cancel();
        await expectLater(
          handle.result,
          throwsA(isA<DownloadCancelledException>()),
        );
        expect(await files(), isEmpty);
      });

      test('cancel with keepPartial resumes in a new session', () async {
        final (DownloadHandle handle, _) = await partway(engine);
        await handle.cancel(keepPartial: true);
        final int kept = await engine.partialBytes(target);
        expect(kept, greaterThan(0));
        await engine.dispose();
        engine = create();
        server.delay = null;
        server.requests.clear();
        await engine.start(request()).result;
        expect(await target.readAsBytes(), payload);
        _expectResumed(server);
      });

      for (final bool noSha in <bool>[false, true]) {
        test('a changed ETag restarts (sha256: ${!noSha})', () async {
          final (DownloadHandle handle, _) = await partway(
            engine,
            noSha: noSha,
          );
          await handle.pause();
          final List<int> next = testPayload(_size, 2);
          server
            ..payload = next
            ..etag = '"v2"'
            ..delay = null;
          if (noSha) {
            await handle.resume();
            await handle.result;
          } else {
            await handle.cancel(keepPartial: true);
            await engine
                .start(request(sha: sha256.convert(next).toString()))
                .result;
          }
          expect(await target.readAsBytes(), next);
        });
      }

      test('honours the speed limit', () async {
        final Stopwatch clock = Stopwatch()..start();
        await engine.start(request(speedLimit: _size ~/ 2)).result;
        expect(clock.elapsed, greaterThan(const Duration(milliseconds: 1200)));
        expect(await target.readAsBytes(), payload);
      });

      test('sends headers and proxy credentials', () async {
        await engine
            .start(
              request(
                // Only reachable through the proxy, which is the fixture.
                uris: <Uri>[Uri.parse('http://files.invalid/file.bin')],
                proxy: DownloadProxy.http(
                  '127.0.0.1:${server.port}',
                  username: 'user',
                  password: 'proxy-pass',
                ),
                headers: const <String, String>{'Cookie': 'a=b'},
              ),
            )
            .result;
        expect(await target.readAsBytes(), payload);
        for (final RecordedRequest seen in server.requests) {
          expect(seen.headers['cookie'], 'a=b');
          expect(
            seen.headers['proxy-authorization'],
            'Basic ${base64Encode(utf8.encode('user:proxy-pass'))}',
          );
        }
      });
    });
  }

  contract('Dart', () => DartDownloadEngine(policy: _policy));

  if (binary == null) {
    test('aria2 engine contract', () {}, skip: 'no aria2c binary');
  } else {
    contract('aria2', () => Aria2DownloadEngine(policy: _policy));
  }

  // The app replaces dart:io's HttpClient with a SOCKS-capable fork.
  group('under the app HTTP overrides', () {
    late HttpOverrides? previous;
    setUp(() {
      previous = HttpOverrides.current;
      SocksProxy.initProxy(findProxy: (_) => 'DIRECT');
    });
    tearDown(() => HttpOverrides.global = previous);

    test('downloads, pauses, resumes and cancels', () async {
      final DartDownloadEngine engine = DartDownloadEngine(policy: _policy);
      server.drops = 1;
      final (DownloadHandle first, _) = await partway(engine);
      await first.pause();
      final int requests = server.requests.length;
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(server.requests.length, requests);
      server.requests.clear();
      server.delay = null;
      await first.resume();
      await first.result;
      expect(await target.readAsBytes(), payload);
      _expectResumed(server);
      await target.delete();
      final (DownloadHandle second, _) = await partway(engine);
      await second.cancel();
      expect(await files(), isEmpty);
    });
  });

  group('aria2 process', () {
    late Aria2DownloadEngine engine;

    setUp(() => engine = Aria2DownloadEngine(policy: _policy));
    tearDown(() => engine.dispose());

    test('one daemon serves all downloads and exits on dispose', () async {
      await engine.start(request()).result;
      final int first = engine.processId!;
      await target.delete();
      await engine.start(request()).result;
      expect(engine.processId, first);
      await engine.dispose();
      expect(await _alive(first), isFalse);
    });

    test('restarts after a crash and finishes the download', () async {
      final (DownloadHandle handle, _) = await partway(engine);
      final int crashed = engine.processId!;
      server.delay = const Duration(milliseconds: 300);
      // Long enough for aria2 to have saved its control file.
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      Process.killPid(crashed, ProcessSignal.sigkill);
      await handle.result;
      expect(await target.readAsBytes(), payload);
      expect(engine.processId, isNot(crashed));
    });

    test('retries when the RPC port is taken', () async {
      final ServerSocket taken = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final List<int> received = <int>[];
      taken.listen((Socket socket) => socket.listen(received.addAll));
      final ServerSocket probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int free = probe.port;
      await probe.close();
      final List<int> ports = <int>[taken.port, free];
      final Aria2DownloadEngine colliding = Aria2DownloadEngine(
        policy: _policy,
        portPicker: () => ports.removeAt(0),
      );
      try {
        await colliding.start(request()).result;
        expect(colliding.rpcPort, free);
        expect(received, isEmpty, reason: 'the secret went to a stranger');
      } finally {
        await colliding.dispose();
        await taken.close();
      }
    });

    test('listens on loopback only and shows no secrets to ps', () async {
      server.delay = const Duration(milliseconds: 80);
      final DownloadHandle handle = engine.start(
        request(
          headers: const <String, String>{'Cookie': 'cookie-secret-value'},
          proxy: DownloadProxy.http(
            '127.0.0.1:${server.port}',
            username: 'user',
            password: 'proxy-secret-value',
          ),
        ),
      );
      await until(() => server.transfers.isNotEmpty);
      final String arguments =
          (await Process.run('ps', <String>[
                'eww',
                '-o',
                'command=',
                '-p',
                '${engine.processId}',
              ])).stdout
              as String;
      expect(arguments, contains('--rpc-listen-all=false'));
      expect(arguments, contains('--stop-with-process=$pid'));
      expect(arguments, isNot(contains('rpc-secret')));
      expect(arguments, isNot(contains('secret-value')));
      final File config = File(
        RegExp(r'--conf-path=(\S+)').firstMatch(arguments)![1]!,
      );
      expect(await config.exists(), isFalse);
      expect(await config.parent.exists(), isFalse);
      final String sockets =
          (await Process.run('lsof', <String>[
                '-nP',
                '-a',
                '-p',
                '${engine.processId}',
                '-iTCP',
                '-sTCP:LISTEN',
              ])).stdout
              as String;
      expect(sockets, contains('127.0.0.1:${engine.rpcPort}'));
      expect(sockets, isNot(contains('*:')));
      await handle.cancel();
    }, skip: Platform.isWindows);
  }, skip: binary == null ? 'no aria2c binary' : null);

  group('selector', () {
    SelectingDownloadEngine selector({String? aria2Path}) =>
        SelectingDownloadEngine(
          native: Aria2DownloadEngine(
            policy: _policy,
            binaryResolver: () async => aria2Path ?? binary,
          ),
          fallback: DartDownloadEngine(policy: _policy),
        );

    test('falls back to Dart when aria2 cannot start', () async {
      final SelectingDownloadEngine engine = selector(
        aria2Path: '${root.path}/no-such-aria2c',
      );
      await engine.start(request()).result;
      expect(await target.readAsBytes(), payload);
      await engine.dispose();
    });

    test('switching engines never mixes partial formats', () async {
      final SelectingDownloadEngine auto = selector();
      final DartDownloadEngine dart = DartDownloadEngine(policy: _policy);
      final (DownloadHandle first, _) = await partway(dart);
      await first.cancel(keepPartial: true);
      // Existing Dart data keeps the selector on the Dart engine.
      server.delay = null;
      server.requests.clear();
      await auto.start(request()).result;
      expect(server.requests.where((r) => r.isProbe), isEmpty);
      expect(await target.readAsBytes(), payload);
      expect(await files(), <String>['model.bin']);
      await auto.dispose();
    });

    test('aria2 data is discarded when only Dart can continue', () async {
      if (binary == null) {
        return;
      }
      final SelectingDownloadEngine auto = selector();
      final (DownloadHandle first, _) = await partway(auto);
      await first.cancel(keepPartial: true);
      expect(await Aria2DownloadEngine.partialFileFor(target).exists(), isTrue);
      server.delay = null;
      final SelectingDownloadEngine dartOnly = selector(aria2Path: '');
      await DartDownloadEngine(policy: _policy).start(request()).result;
      expect(await target.readAsBytes(), payload);
      await auto.discardPartial(target);
      expect(await files(), <String>['model.bin']);
      await auto.dispose();
      await dartOnly.dispose();
    });

    test('leaves SOCKS to the Dart engine', () {
      expect(
        Aria2DownloadEngine().supports(
          request(proxy: const DownloadProxy.socks()),
        ),
        isFalse,
      );
    });
  });

  test('maps the app proxy configuration', () {
    expect(downloadProxyFromConfig(null).kind, DownloadProxyKind.direct);
    final DownloadProxy http = downloadProxyFromConfig(
      ProxyConfig(
        type: ProxyType.http,
        address: 'proxy:8080',
        username: 'u',
        password: 'p',
      ),
    );
    expect(http.kind, DownloadProxyKind.http);
    expect(http.address, 'proxy:8080');
    expect(http.toString(), isNot(contains('p@')));
    for (final ProxyType type in <ProxyType>[
      ProxyType.socks4,
      ProxyType.socks5,
    ]) {
      expect(
        downloadProxyFromConfig(ProxyConfig(type: type, address: 'a:1')).kind,
        DownloadProxyKind.socks,
      );
    }
    expect(
      appDownloadProxyFor(Uri.parse('http://127.0.0.1/x')).kind,
      DownloadProxyKind.direct,
    );
    expect(
      appDownloadProxyFor(
        Uri.parse('https://example.com/x'),
        bypassProxy: true,
      ).kind,
      DownloadProxyKind.direct,
    );
  });

  test('a full disk has its own error', () {
    final DownloadException error = mapFileError(
      FileSystemException(
        'write failed',
        'x',
        OSError('No space left', Platform.isWindows ? 112 : 28),
      ),
    );
    expect(error, isA<DownloadDiskFullException>());
  });

  group('app kill', () {
    for (final String name in <String>['dart', 'aria2']) {
      test(
        '$name download survives SIGKILL and resumes',
        () async {
          final String? flutterRoot = Platform.environment['FLUTTER_ROOT'];
          server.delay = const Duration(milliseconds: 300);
          final Process child = await Process.start(
            '$flutterRoot/bin/cache/dart-sdk/bin/dart',
            <String>[
              '--packages=.dart_tool/package_config.json',
              'test/support/download_child.dart',
              name,
              '${server.uri()}',
              target.path,
              '$_size',
              digest,
            ],
          );
          final StringBuffer errors = StringBuffer();
          child.stderr.transform(utf8.decoder).listen(errors.write);
          final Completer<int> daemon = Completer<int>();
          child.stdout
              .transform(utf8.decoder)
              .transform(const LineSplitter())
              .listen((String line) {
                final List<String> parts = line.split(' ');
                if (parts.first == 'PROGRESS' &&
                    int.parse(parts[1]) > _size ~/ 3 &&
                    !daemon.isCompleted) {
                  daemon.complete(int.parse(parts[2]));
                }
              });
          final int aria2Pid;
          try {
            aria2Pid = await daemon.future.timeout(const Duration(seconds: 40));
          } on TimeoutException {
            child.kill(ProcessSignal.sigkill);
            fail('child made no progress: $errors');
          }
          if (name == 'aria2') {
            expect(aria2Pid, greaterThan(0));
            final String arguments =
                (await Process.run('ps', <String>[
                      'ww',
                      '-o',
                      'command=',
                      '-p',
                      '$aria2Pid',
                    ])).stdout
                    as String;
            expect(arguments, contains('--stop-with-process=${child.pid}'));
            expect(arguments, isNot(contains('secret')));
          }
          // Let both engines persist their progress.
          await Future<void>.delayed(const Duration(milliseconds: 1200));
          child.kill(ProcessSignal.sigkill);
          await child.exitCode;
          if (name == 'aria2') {
            final Stopwatch clock = Stopwatch()..start();
            while (await _alive(aria2Pid)) {
              expect(clock.elapsed, lessThan(const Duration(seconds: 15)));
              await Future<void>.delayed(const Duration(milliseconds: 200));
            }
          }
          expect(await target.exists(), isFalse);

          server.delay = null;
          server.requests.clear();
          final DownloadEngine engine =
              name == 'aria2'
                  ? Aria2DownloadEngine(policy: _policy)
                  : DartDownloadEngine(policy: _policy);
          expect(await engine.partialBytes(target), greaterThan(0));
          await engine.start(request()).result;
          expect(await target.readAsBytes(), payload);
          // Less than the whole file was asked for again.
          _expectResumed(server);
          await engine.dispose();
        },
        skip: name == 'aria2' && binary == null ? 'no aria2c binary' : null,
        timeout: const Timeout(Duration(seconds: 90)),
      );
    }
  });
}

/// A fresh download only asks for 1 MiB aligned offsets (segment and piece
/// boundaries); continuing partial data asks from the middle of one. aria2
/// also sends one request without Range to learn about the file.
void _expectResumed(DownloadTestServer server) {
  expect(
    server.transfers.any((RecordedRequest r) => r.start % (1 << 20) != 0),
    isTrue,
    reason: '${server.transfers.map((r) => r.range).toList()}',
  );
}

Future<bool> _alive(int processId) async =>
    (await Process.run('ps', <String>['-p', '$processId'])).exitCode == 0;
