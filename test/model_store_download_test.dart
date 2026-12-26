import 'dart:async';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/engine/llama_runtime_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:path/path.dart' as p;

import 'support/download_test_server.dart';

/// Writes placeholder files and fails or hangs on demand.
class _FakeEngine implements DownloadEngine {
  final List<DownloadRequest> requests = <DownloadRequest>[];
  DownloadException? failure;
  bool hang = false;

  @override
  DownloadHandle start(DownloadRequest request) {
    requests.add(request);
    return _FakeHandle(this, request);
  }

  @override
  String get name => 'fake';

  @override
  Future<bool> isAvailable() async => true;

  @override
  bool supports(DownloadRequest request) => true;

  @override
  Future<int> partialBytes(File targetFile) async => 0;

  @override
  Future<void> discardPartial(File targetFile) async {}

  @override
  Future<void> dispose() async {}
}

class _FakeHandle implements DownloadHandle {
  _FakeHandle(this.engine, this.request) {
    _result.future.ignore();
    unawaited(_run());
  }

  final _FakeEngine engine;
  final DownloadRequest request;
  final Completer<File> _result = Completer<File>();
  bool? keptPartial;

  Future<void> _run() async {
    await File('${request.targetFile.path}.dart-part').writeAsString('part');
    if (engine.failure != null) {
      _result.completeError(engine.failure!);
    } else if (!engine.hang) {
      await request.targetFile.writeAsString('model');
      _result.complete(request.targetFile);
    }
  }

  @override
  Stream<DownloadProgress> get progress => const Stream<DownloadProgress>.empty();

  @override
  Future<File> get result => _result.future;

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> cancel({bool keepPartial = false}) async {
    keptPartial = keepPartial;
    if (!_result.isCompleted) {
      _result.completeError(const DownloadCancelledException());
    }
  }
}

void main() {
  late Directory root;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('jh-store-');
  });

  tearDown(() => root.delete(recursive: true));

  group('llama runtime store', () {
    final Archive archive =
        Archive()
          ..addFile(
            ArchiveFile(
              'llama-b9637/llama-server',
              256 * 1024,
              testPayload(256 * 1024),
            ),
          );
    final List<int> payload = GZipEncoder().encode(TarEncoder().encode(archive))!;

    Future<(DownloadTestServer, LlamaRuntimeStore)> fixture() async {
      final DownloadTestServer server = await DownloadTestServer.start(payload);
      addTearDown(server.close);
      return (
        server,
        LlamaRuntimeStore(
          rootDirectory: root,
          client: HttpClient(),
          artifact: LlamaRuntimeArtifact(
            id: 'test-runtime',
            url: server.uri('/runtime.tar.gz'),
            sha256: sha256.convert(payload).toString(),
            sizeBytes: payload.length,
            archiveType: 'tar.gz',
            executableRelativePath: p.join('llama-b9637', 'llama-server'),
          ),
        ),
      );
    }

    test('resumes a partial left by the previous downloader', () async {
      final (DownloadTestServer server, LlamaRuntimeStore store) =
          await fixture();
      final int half = payload.length ~/ 2;
      await File(
        p.join(root.path, 'test-runtime.tar.gz.part'),
      ).writeAsBytes(payload.sublist(0, half));
      final List<double> progress = <double>[];
      await store.download(onProgress: progress.add);
      expect(await store.installState(), ModelInstallState.ready);
      expect(server.requests.single.start, half);
      expect(progress.last, 1);
      expect(
        root.listSync().map((e) => p.basename(e.path)),
        <String>['test-runtime'],
      );
    });

    test('cancel keeps data for the next attempt; delete removes it', () async {
      final (DownloadTestServer server, LlamaRuntimeStore store) =
          await fixture();
      server.stalls = 1;
      final Future<void> first = store.download(
        onProgress: (double value) {
          if (value >= 0.4) {
            store.cancel();
          }
        },
      );
      await expectLater(first, throwsA(isA<LlamaRuntimeDownloadCancelled>()));
      final File part = File(
        p.join(root.path, 'test-runtime.tar.gz.dart-part'),
      );
      expect(await part.exists(), isTrue);
      await store.delete();
      expect(await part.exists(), isFalse);
    });

    test('reports HTTP failures as before', () async {
      final (DownloadTestServer server, LlamaRuntimeStore store) =
          await fixture();
      server.status = HttpStatus.notFound;
      await expectLater(store.download(), throwsA(isA<HttpException>()));
    });
  });

  group('ONNX model store', () {
    const String manifestId = OnnxModelStore.spanX4ManifestId;
    final OnnxModelStore store = OnnxModelStore.instance;
    late _FakeEngine engine;

    File staged(String suffix) => File(
      p.join(
        root.path,
        '.$manifestId.staging',
        '${store.manifestOf(manifestId)!.files.single.fileName}$suffix',
      ),
    );

    late Directory logs;
    setUpAll(() async {
      // The store logs; the app would point this at its own directory.
      logs = await Directory.systemTemp.createTemp('jh-store-logs-');
      log.logDirPath = logs.path;
    });
    tearDownAll(() => logs.delete(recursive: true));

    setUp(() {
      engine = _FakeEngine();
      store.engine = engine;
      store.rootOverride = root;
    });

    test('requests a verified file and publishes it', () async {
      await store.downloadManifest(manifestId);
      final OnnxModelFile file = store.manifestOf(manifestId)!.files.single;
      final DownloadRequest request = engine.requests.single;
      expect(request.sha256, file.sha256);
      expect(request.expectedSize, file.sizeBytes);
      expect(request.proxy.kind, DownloadProxyKind.direct);
      expect(
        await File(p.join(root.path, manifestId, file.fileName)).exists(),
        isTrue,
      );
      expect(await staged('').parent.exists(), isFalse);
    });

    test('reports progress of the whole manifest', () async {
      const String ocr = OnnxModelStore.ocrManifestId;
      final int total = store.manifestOf(ocr)!.totalBytes;
      final List<int> received = <int>[];
      await store.downloadManifest(
        ocr,
        onProgress: (_, int bytes, int all) {
          expect(all, total);
          received.add(bytes);
        },
      );
      expect(received, orderedEquals(<int>[...received]..sort()));
      expect(received.last, total);
    });

    test('hashes an installed model again only after it changed', () async {
      // The fake engine writes placeholders, so hashing them would fail.
      await store.downloadManifest(manifestId);
      expect(await store.validateManifest(manifestId), isTrue);
      await File(
        p.join(
          root.path,
          manifestId,
          store.manifestOf(manifestId)!.files.single.fileName,
        ),
      ).writeAsString('changed');
      expect(await store.validateManifest(manifestId), isFalse);
    });

    test('keeps staging after a network failure for resume', () async {
      final Directory old = await Directory(
        p.join(root.path, '.$manifestId.staging-123'),
      ).create();
      engine.failure = const DownloadNetworkException('offline');
      await expectLater(
        store.downloadManifest(manifestId),
        throwsA(isA<StateError>()),
      );
      expect(await staged('.dart-part').exists(), isTrue);
      expect(await old.exists(), isFalse);
    });

    test('cancel discards staging and still throws DioException', () async {
      engine.hang = true;
      final Future<void> download = store.downloadManifest(manifestId);
      final Future<void> outcome = expectLater(
        download,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      while (engine.requests.isEmpty) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      store.cancelDownload(manifestId);
      await outcome;
      expect(await staged('').parent.exists(), isFalse);
    });
  });
}
