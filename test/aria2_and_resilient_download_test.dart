import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/aria2_downloader.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/engine/gguf_model_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';

class _SingleModelCatalog implements ModelCatalog {
  _SingleModelCatalog(this.model);
  final ModelDescriptor model;

  @override
  ModelDescriptor? find(String id) => id == model.id ? model : null;

  @override
  List<ModelDescriptor> get models => <ModelDescriptor>[model];
}

void main() {
  tearDown(() {
    Aria2Downloader.testBinaryOverride = null;
    Aria2Downloader.resetCache();
  });

  group('Aria2Downloader.parseProgressLine', () {
    test('parses MiB, GiB, KiB, and B progress lines', () {
      final p1 = Aria2Downloader.parseProgressLine(
        '[#a1b2c3 128MiB/1.5GiB(8%) CN:8 DL:12.4MiB ETA:1m50s]',
      );
      expect(p1, isNotNull);
      expect(p1!.receivedBytes, 128 * 1024 * 1024);
      expect(p1.totalBytes, (1.5 * 1024 * 1024 * 1024).round());
      expect(p1.speedBytesPerSecond, closeTo(12.4 * 1024 * 1024, 1.0));

      final p2 = Aria2Downloader.parseProgressLine(
        '[#ff0011 512KiB/2MiB(25%) CN:4 DL:256KiB]',
      );
      expect(p2, isNotNull);
      expect(p2!.receivedBytes, 512 * 1024);
      expect(p2.totalBytes, 2 * 1024 * 1024);
      expect(p2.speedBytesPerSecond, 256 * 1024);

      final p3 = Aria2Downloader.parseProgressLine(
        '[#000001 400B/1000B(40%) CN:1 DL:100B]',
      );
      expect(p3, isNotNull);
      expect(p3!.receivedBytes, 400);
      expect(p3.totalBytes, 1000);
      expect(p3.speedBytesPerSecond, 100);
    });

    test('returns null on unrelated log lines', () {
      expect(
        Aria2Downloader.parseProgressLine('12/21 10:05:00 [NOTICE] Download complete'),
        isNull,
      );
    });
  });

  test('FishAudioModelStore Dart fallback reconnects and resumes after abrupt drop', () async {
    Aria2Downloader.testBinaryOverride = '';
    final Directory tempRoot = await Directory.systemTemp.createTemp(
      'jh-fish-resume-',
    );
    final List<int> payload = List<int>.generate(1024, (int i) => i & 0xff);
    final Map<String, int> hitsByRange = <String, int>{};
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );

    server.listen((HttpRequest req) async {
      final String path = req.uri.path;
      if (path.contains('/api/v1/models/')) {
        req.response.headers.contentType = ContentType.json;
        req.response.write(
          jsonEncode(<String, dynamic>{
            'Data': <String, dynamic>{
              'Files': <Map<String, dynamic>>[
                <String, dynamic>{
                  'Path': 'model.bin',
                  'Size': payload.length,
                },
              ],
            },
          }),
        );
        await req.response.close();
        return;
      }

      final String rangeHeader =
          req.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-';
      final int attempt = (hitsByRange[rangeHeader] ?? 0) + 1;
      hitsByRange[rangeHeader] = attempt;

      final RegExpMatch? m = RegExp(
        r'bytes=(\d+)-(\d*)',
      ).firstMatch(rangeHeader);
      final int start = int.parse(m?.group(1) ?? '0');
      final int end =
          (m?.group(2)?.isNotEmpty == true)
              ? int.parse(m!.group(2)!)
              : payload.length - 1;
      final List<int> slice = payload.sublist(start, end + 1);

      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${payload.length}',
      );
      if (attempt == 1 && start == 0) {
        // Send only first half without contentLength so server closes cleanly short.
        final int half = slice.length ~/ 2;
        req.response.add(slice.sublist(0, half));
        await req.response.close();
        return;
      }
      req.response.headers.contentLength = slice.length;
      req.response.add(slice);
      await req.response.close();
    });

    try {
      final String baseUrl = 'http://127.0.0.1:${server.port}';
      final FishAudioModelStore store = FishAudioModelStore(
        rootDirectory: tempRoot,
        modelScopeBaseUrlOverride: baseUrl,
        mirrorBaseUrlOverride: baseUrl,
        upstreamBaseUrlOverride: baseUrl,
        minChunkBytes: 256,
        safetyReserveBytes: 0,
        diskSpaceProbe: (_) async => 1024 * 1024 * 1024,
      );

      await store.download(
        'fish-s2-pro-mlx-8bit',
        preferDomesticMirror: true,
        bypassProxyForMirror: true,
        threads: 2,
        autoConfigure: false,
      );

      final File installed = File(
        '${tempRoot.path}/fish-s2-pro-mlx-8bit/model.bin',
      );
      expect(await installed.readAsBytes(), payload);
      // Confirm resume request resumed right after the half-chunk drop.
      expect(hitsByRange.keys.any((String k) => k.startsWith('bytes=256-')), isTrue);
    } finally {
      await server.close(force: true);
      await tempRoot.delete(recursive: true);
    }
  });

  test('GgufModelStore reconnects and resumes after abrupt drop', () async {
    Aria2Downloader.testBinaryOverride = '';
    final Directory tempRoot = await Directory.systemTemp.createTemp(
      'jh-gguf-resume-',
    );
    final List<int> payload = List<int>.generate(2048, (int i) => (i * 3) & 0xff);
    final String digest = sha256.convert(payload).toString();
    int firstHitCount = 0;
    bool sawResumedRange = false;

    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    server.listen((HttpRequest req) async {
      final String rangeHeader =
          req.headers.value(HttpHeaders.rangeHeader) ?? 'bytes=0-';
      final RegExpMatch? m = RegExp(
        r'bytes=(\d+)-(\d*)',
      ).firstMatch(rangeHeader);
      final int start = int.parse(m?.group(1) ?? '0');
      final int end =
          (m?.group(2)?.isNotEmpty == true)
              ? int.parse(m!.group(2)!)
              : payload.length - 1;
      if (start > 0) {
        sawResumedRange = true;
      }
      final List<int> slice = payload.sublist(start, end + 1);
      req.response.statusCode = HttpStatus.partialContent;
      req.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-$end/${payload.length}',
      );
      if (start == 0 && firstHitCount == 0) {
        firstHitCount++;
        final int half = slice.length ~/ 2;
        req.response.add(slice.sublist(0, half));
        await req.response.close();
        return;
      }
      req.response.headers.contentLength = slice.length;
      req.response.add(slice);
      await req.response.close();
    });

    try {
      final String url = 'http://127.0.0.1:${server.port}/test.gguf';
      final ModelDescriptor descriptor = ModelDescriptor(
        id: 'test-gguf-resume',
        kind: 'translation',
        version: '1.0',
        displayName: 'Test GGUF',
        description: 'Resume test',
        licenseName: 'MIT',
        licenseUrl: 'https://example.test/license',
        sourceProjectUrl: 'https://example.test',
        engineIds: const <String>['llama-cpp'],
        quantization: 'Q4_K_M',
        artifacts: <ModelArtifactDescriptor>[
          ModelArtifactDescriptor(
            id: 'main',
            fileName: 'test.gguf',
            sha256: digest,
            sizeBytes: payload.length,
            sources: <ModelSourceDescriptor>[
              ModelSourceDescriptor(
                id: 'local',
                url: url,
              ),
            ],
          ),
        ],
      );
      final GgufModelStore store = GgufModelStore(
        catalog: _SingleModelCatalog(descriptor),
        rootDirectory: tempRoot,
        diskSpaceProbe: (_) async => 1024 * 1024 * 1024,
      );

      await store.download('test-gguf-resume');
      final File out = File('${tempRoot.path}/test-gguf-resume/test.gguf');
      expect(await out.readAsBytes(), payload);
      expect(sawResumedRange, isTrue);
    } finally {
      await server.close(force: true);
      await tempRoot.delete(recursive: true);
    }
  });
}
