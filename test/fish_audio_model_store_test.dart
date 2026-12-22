import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:path/path.dart' as p;

Future<HttpServer> _startMockModelScopeServer({
  required Map<String, List<int>> files,
  bool failTree = false,
}) async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((HttpRequest request) async {
    final String path = request.uri.path;
    if (path.contains('/api/v1/models/') && path.endsWith('/repo/files')) {
      if (failTree) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final Map<String, dynamic> payload = <String, dynamic>{
        'Code': 200,
        'Data': <String, dynamic>{
          'Files': files.entries
              .map(
                (e) => <String, dynamic>{
                  'Type': 'blob',
                  'Path': e.key,
                  'Size': e.value.length,
                },
              )
              .toList(growable: false),
        },
      };
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(payload));
      await request.response.close();
      return;
    }

    final int marker = path.indexOf('/resolve/master/');
    if (marker >= 0) {
      final String relPath = path
          .substring(marker + '/resolve/master/'.length)
          .split('/')
          .map(Uri.decodeComponent)
          .join('/');
      final List<int>? bytes = files[relPath];
      if (bytes == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final String? rangeHeader = request.headers.value(
        HttpHeaders.rangeHeader,
      );
      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        final List<String> parts = rangeHeader.substring(6).split('-');
        final int start = int.parse(parts[0]);
        final int end =
            parts[1].isEmpty ? bytes.length - 1 : int.parse(parts[1]);
        final List<int> slice = bytes.sublist(start, end + 1);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${bytes.length}',
        );
        request.response.contentLength = slice.length;
        request.response.add(slice);
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
      return;
    }

    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  });
  return server;
}

Future<HttpServer> _startMockHfServer({
  required Map<String, List<int>> files,
  bool failTree = false,
  String? redirectTreeTo,
  bool supportRange = true,
  void Function(HttpRequest request)? onRequest,
}) async {
  final HttpServer server = await HttpServer.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((HttpRequest request) async {
    onRequest?.call(request);
    final String path = request.uri.path;
    if (path.contains('/api/models/') && path.endsWith('/tree/main')) {
      if (redirectTreeTo != null) {
        request.response.statusCode = 308;
        request.response.headers.set(HttpHeaders.locationHeader, redirectTreeTo);
        await request.response.close();
        return;
      }
      if (failTree) {
        request.response.statusCode = HttpStatus.serviceUnavailable;
        await request.response.close();
        return;
      }
      final List<Map<String, dynamic>> listing = files.entries
          .map(
            (e) => <String, dynamic>{
              'type': 'file',
              'path': e.key,
              'size': e.value.length,
            },
          )
          .toList(growable: false);
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(listing));
      await request.response.close();
      return;
    }

    final int marker = path.indexOf('/resolve/main/');
    if (marker >= 0) {
      final String relPath = path
          .substring(marker + '/resolve/main/'.length)
          .split('/')
          .map(Uri.decodeComponent)
          .join('/');
      final List<int>? bytes = files[relPath];
      if (bytes == null) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }
      final String? rangeHeader = request.headers.value(
        HttpHeaders.rangeHeader,
      );
      if (supportRange && rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        final List<String> parts = rangeHeader.substring(6).split('-');
        final int start = int.parse(parts[0]);
        final int end =
            parts[1].isEmpty ? bytes.length - 1 : int.parse(parts[1]);
        final List<int> slice = bytes.sublist(start, end + 1);
        request.response.statusCode = HttpStatus.partialContent;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/${bytes.length}',
        );
        request.response.contentLength = slice.length;
        request.response.add(slice);
        await request.response.close();
        return;
      }
      request.response.statusCode = HttpStatus.ok;
      request.response.contentLength = bytes.length;
      request.response.add(bytes);
      await request.response.close();
      return;
    }

    request.response.statusCode = HttpStatus.notFound;
    await request.response.close();
  });
  return server;
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('fish_audio_store_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('ModelScope is tried first with bypassProxy=true and Range chunks', () async {
    final List<int> weights = List<int>.generate(1200, (i) => i % 251);
    final List<int> config = utf8.encode('{"model":"drama-3"}');
    final List<bool> bypassFlags = <bool>[];

    final HttpServer modelScope = await _startMockModelScopeServer(
      files: <String, List<int>>{
        'weights.bin': weights,
        'config.json': config,
      },
    );
    final HttpServer mirror = await _startMockHfServer(files: <String, List<int>>{});
    final HttpServer upstream = await _startMockHfServer(files: <String, List<int>>{});
    addTearDown(() async {
      await modelScope.close(force: true);
      await mirror.close(force: true);
      await upstream.close(force: true);
    });

    final FishAudioModelStore store = FishAudioModelStore(
      rootDirectory: tempDir,
      modelScopeBaseUrlOverride: 'http://127.0.0.1:${modelScope.port}',
      mirrorBaseUrlOverride: 'http://127.0.0.1:${mirror.port}',
      upstreamBaseUrlOverride: 'http://127.0.0.1:${upstream.port}',
      minChunkBytes: 300,
      safetyReserveBytes: 0,
      diskSpaceProbe: (_) async => 1024 * 1024 * 1024,
      clientFactory: ({required bool bypassProxy}) {
        bypassFlags.add(bypassProxy);
        return FishAudioModelStore.defaultHttpClientFactory(
          bypassProxy: bypassProxy,
        );
      },
    );

    await store.download(
      'fish-drama-3-mlx-4bit',
      preferDomesticMirror: true,
      bypassProxyForMirror: true,
      threads: 4,
      autoConfigure: true,
      endpointUrl: 'http://127.0.0.1:9090',
    );

    expect(bypassFlags, isNotEmpty);
    expect(bypassFlags.every((flag) => flag == true), isTrue);
    expect(
      await store.installState('fish-drama-3-mlx-4bit'),
      ModelInstallState.ready,
    );
    final File downloadedWeights = File(
      p.join(store.modelDirectory('fish-drama-3-mlx-4bit').path, 'weights.bin'),
    );
    expect(await downloadedWeights.readAsBytes(), weights);
  });

  test('falls back directly from ModelScope to HuggingFace with bypassProxy=false', () async {
    final List<int> config = utf8.encode('{"fallback":true}');
    final List<bool> bypassFlags = <bool>[];
    int mirrorHits = 0;

    final HttpServer modelScope = await _startMockModelScopeServer(
      files: <String, List<int>>{},
      failTree: true,
    );
    final HttpServer upstream = await _startMockHfServer(
      files: <String, List<int>>{'config.json': config},
    );
    final HttpServer mirror = await _startMockHfServer(
      files: <String, List<int>>{},
      redirectTreeTo: 'http://127.0.0.1:${upstream.port}/redirected',
      onRequest: (_) => mirrorHits++,
    );
    addTearDown(() async {
      await modelScope.close(force: true);
      await mirror.close(force: true);
      await upstream.close(force: true);
    });

    final FishAudioModelStore store = FishAudioModelStore(
      rootDirectory: tempDir,
      modelScopeBaseUrlOverride: 'http://127.0.0.1:${modelScope.port}',
      mirrorBaseUrlOverride: 'http://127.0.0.1:${mirror.port}',
      upstreamBaseUrlOverride: 'http://127.0.0.1:${upstream.port}',
      safetyReserveBytes: 0,
      diskSpaceProbe: (_) async => 1024 * 1024 * 1024,
      clientFactory: ({required bool bypassProxy}) {
        bypassFlags.add(bypassProxy);
        return FishAudioModelStore.defaultHttpClientFactory(
          bypassProxy: bypassProxy,
        );
      },
    );

    await store.download(
      'fish-s2-pro-bf16',
      preferDomesticMirror: true,
      bypassProxyForMirror: true,
      threads: 2,
    );

    // ModelScope (DIRECT) -> HuggingFace upstream (proxy enabled), skipping hf-mirror.
    expect(mirrorHits, 0);
    expect(bypassFlags.first, isTrue);
    expect(bypassFlags.last, isFalse);
    final Map<String, dynamic>? record = await store.readInstallRecord(
      'fish-s2-pro-bf16',
    );
    expect(record?['usedMirror'], isFalse);
    expect(record?['bypassedProxy'], isFalse);
  });

  test('falls back to single stream when server returns 200 ignoring Range', () async {
    final List<int> weights = List<int>.generate(900, (i) => (i * 7) % 256);
    final HttpServer modelScope = await _startMockModelScopeServer(
      files: <String, List<int>>{},
      failTree: true,
    );
    final HttpServer upstream = await _startMockHfServer(
      files: <String, List<int>>{'weights.bin': weights},
      supportRange: false,
    );
    addTearDown(() async {
      await modelScope.close(force: true);
      await upstream.close(force: true);
    });

    final FishAudioModelStore store = FishAudioModelStore(
      rootDirectory: tempDir,
      modelScopeBaseUrlOverride: 'http://127.0.0.1:${modelScope.port}',
      upstreamBaseUrlOverride: 'http://127.0.0.1:${upstream.port}',
      minChunkBytes: 250,
      safetyReserveBytes: 0,
      diskSpaceProbe: (_) async => 1024 * 1024 * 1024,
    );

    await store.download(
      'fish-drama-3-int4',
      preferDomesticMirror: true,
      threads: 3,
    );

    final File downloadedWeights = File(
      p.join(store.modelDirectory('fish-drama-3-int4').path, 'weights.bin'),
    );
    expect(await downloadedWeights.readAsBytes(), weights);
  });
}
