import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/engine/voice_runtime_installer.dart';
import 'package:path/path.dart' as p;

const FishAudioRuntimeKind _kind = FishAudioRuntimeKind.mlxAudio;

/// Publishes [archive], except for hosts listed in [failingHosts].
class _FakeEngine implements DownloadEngine {
  _FakeEngine(this.archive);

  final File archive;
  final Set<String> failingHosts = <String>{};
  final List<String> requestedHosts = <String>[];

  @override
  DownloadHandle start(DownloadRequest request) {
    final String host = request.uris.single.host;
    requestedHosts.add(host);
    return _FakeHandle(
      failingHosts.contains(host)
          ? Future<File>.error(const DownloadNetworkException('offline'))
          : archive.copy(request.targetFile.path),
    );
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
  _FakeHandle(this.result) {
    result.ignore();
  }

  @override
  final Future<File> result;
  @override
  Stream<DownloadProgress> get progress => const Stream<DownloadProgress>.empty();
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> cancel({bool keepPartial = false}) async {}
}

void main() {
  group('installation', () {
    late Directory temp;
    late Directory root;

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('jh-voice-runtime-');
      root = Directory(p.join(temp.path, 'models'));
      await root.create();
    });
    tearDown(() => temp.delete(recursive: true));

    /// An archive whose "Python" is a shell script running [body].
    Future<(VoiceRuntimeInstaller, _FakeEngine)> create(String body) async {
      final File python = File(p.join(temp.path, 'src/python/bin/python3'));
      await python.create(recursive: true);
      await python.writeAsString('#!/bin/sh\n$body\n');
      await Process.run('chmod', <String>['+x', python.path]);
      final File archive = File(p.join(temp.path, 'python.tar.gz'));
      await Process.run('tar', <String>[
        '-czf',
        archive.path,
        '-C',
        p.join(temp.path, 'src'),
        'python',
      ]);
      final _FakeEngine engine = _FakeEngine(archive);
      final VoiceRuntimePackage package = VoiceRuntimePackage(
        kind: _kind,
        version: 'test',
        url: 'https://origin.test/python.tar.gz',
        mirrorUrl: 'https://mirror.test/python.tar.gz',
        sha256: '',
        sizeBytes: await archive.length(),
        executable: 'python/bin/python3',
        pythonRequirement: 'voice==1',
      );
      return (
        VoiceRuntimeInstaller(
          rootDirectory: () => root,
          engine: engine,
          packageFor: (FishAudioRuntimeKind kind) =>
              kind == _kind ? package : null,
        ),
        engine,
      );
    }

    test('sets up a runnable environment and falls back to the origin', () async {
      final (VoiceRuntimeInstaller installer, _FakeEngine engine) =
          await create(r'echo "$@" >> "$(dirname "$0")/calls"');
      engine.failingHosts.add('mirror.test');
      expect(await installer.executableFor(_kind), isNull);

      final List<double?> progress = <double?>[];
      await installer.install(_kind, onProgress: progress.add);

      expect(engine.requestedHosts, <String>['mirror.test', 'origin.test']);
      expect(progress.last, isNull);
      final String python = (await installer.executableFor(_kind))!;
      final List<String> calls =
          await File(p.join(p.dirname(python), 'calls')).readAsLines();
      expect(calls, hasLength(2));
      expect(calls.first, contains('pip>=26'));
      expect(calls.last, contains('--only-binary :all: voice==1'));
      expect((await Process.run(python, <String>[])).exitCode, 0);

      await installer.install(_kind);
      expect(engine.requestedHosts, hasLength(2));
    });

    test('a failed set-up leaves nothing that looks installed', () async {
      final (VoiceRuntimeInstaller installer, _) = await create(
        'echo no matching distribution >&2; exit 1',
      );
      await expectLater(
        installer.install(_kind),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            contains('no matching distribution'),
          ),
        ),
      );
      expect(await installer.executableFor(_kind), isNull);
      expect(
        root
            .listSync(recursive: true)
            .whereType<Directory>()
            .map((Directory d) => p.basename(d.path)),
        <String>['.runtime'],
      );
    });

    test('cancelling stops the set-up', () async {
      final (VoiceRuntimeInstaller installer, _) = await create(
        'exec sleep 30',
      );
      final Completer<void> settingUp = Completer<void>();
      final Future<void> outcome = expectLater(
        installer.install(
          _kind,
          onProgress: (double? fraction) {
            if (fraction == null && !settingUp.isCompleted) {
              settingUp.complete();
            }
          },
        ),
        throwsA(isA<VoiceRuntimeInstallCancelled>()),
      );
      await settingUp.future;
      installer.cancel();
      await outcome.timeout(const Duration(seconds: 10));
      expect(await installer.executableFor(_kind), isNull);
    });
  }, skip: Platform.isWindows);

  test('every desktop voice runtime of Ming has a package', () {
    for (final (FishAudioRuntimeKind kind, String os, String arch)
        in <(FishAudioRuntimeKind, String, String)>[
          (FishAudioRuntimeKind.mlxAudio, 'macos', 'arm64'),
          (FishAudioRuntimeKind.audioCpp, 'windows', 'x64'),
          (FishAudioRuntimeKind.audioCpp, 'linux', 'x64'),
        ]) {
      final VoiceRuntimePackage package =
          voiceRuntimePackageFor(
            kind: kind,
            operatingSystem: os,
            architecture: arch,
          )!;
      expect(package.sha256, hasLength(64));
      expect(Uri.parse(package.url).scheme, 'https');
    }
    expect(
      voiceRuntimePackageFor(
        kind: FishAudioRuntimeKind.mlxAudio,
        operatingSystem: 'macos',
        architecture: 'x64',
      ),
      isNull,
    );
  });

  test('prefers a dedicated Vulkan GPU and otherwise uses the CPU', () {
    String devices(List<Map<String, Object>> list) =>
        jsonEncode(<String, Object>{'schema_version': 1, 'devices': list});
    expect(
      VoiceRuntimeInstaller.selectVulkanDevice(
        devices(<Map<String, Object>>[
          <String, Object>{'backend': 'cpu', 'index': 0, 'type': 'cpu'},
          <String, Object>{'backend': 'vulkan', 'index': 0, 'type': 'igpu'},
          <String, Object>{'backend': 'vulkan', 'index': 1, 'type': 'gpu'},
        ]),
      ),
      1,
    );
    expect(
      VoiceRuntimeInstaller.selectVulkanDevice(
        devices(<Map<String, Object>>[
          <String, Object>{'backend': 'cpu', 'index': 0, 'type': 'cpu'},
        ]),
      ),
      isNull,
    );
    expect(VoiceRuntimeInstaller.selectVulkanDevice('no devices'), isNull);
  });
}
