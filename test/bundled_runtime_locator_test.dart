import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/bundled_runtime_locator.dart';
import 'package:jhentai/src/service/engine/voice_runtime_installer.dart';
import 'package:path/path.dart' as p;

void main() {
  group('bundled_runtime_locator', () {
    test('discovers bundled llama-server and audiocpp_server under exe runtime dir', () {
      final Directory temp = Directory.systemTemp.createTempSync('jh_rt_loc_');
      addTearDown(() => temp.deleteSync(recursive: true));

      final String fakeExe;
      final Directory runtimeRoot;
      if (Platform.isMacOS) {
        final Directory macosDir = Directory(
          p.join(temp.path, 'App.app', 'Contents', 'MacOS'),
        )..createSync(recursive: true);
        fakeExe = p.join(macosDir.path, 'JHenTai-Next');
        runtimeRoot = Directory(
          p.join(temp.path, 'App.app', 'Contents', 'Resources', 'runtime'),
        );
      } else {
        fakeExe = p.join(temp.path, Platform.isWindows ? 'app.exe' : 'app');
        runtimeRoot = Directory(p.join(temp.path, 'runtime'));
      }

      final String llamaName =
          Platform.isWindows ? 'llama-server.exe' : 'llama-server';
      final String audioName =
          Platform.isWindows ? 'audiocpp_server.exe' : 'audiocpp_server';
      final File llamaBin = File(p.join(runtimeRoot.path, 'llama', llamaName))
        ..createSync(recursive: true);
      final File audioBin = File(
        p.join(runtimeRoot.path, 'audiocpp', audioName),
      )..createSync(recursive: true);
      final Directory cudaDir = Directory(p.join(runtimeRoot.path, 'cuda'))
        ..createSync(recursive: true);

      expect(
        bundledLlamaServerPath(resolvedExecutablePath: fakeExe),
        llamaBin.path,
      );
      expect(
        bundledAudioCppServerPath(resolvedExecutablePath: fakeExe),
        audioBin.path,
      );

      final Map<String, String> env = bundledRuntimeLibraryEnvironment(
        llamaBin.parent.path,
        resolvedExecutablePath: fakeExe,
      );
      final String envKey =
          Platform.isWindows
              ? 'PATH'
              : Platform.isMacOS
              ? 'DYLD_LIBRARY_PATH'
              : 'LD_LIBRARY_PATH';
      expect(env[envKey], contains(llamaBin.parent.path));
      expect(env[envKey], contains(cudaDir.path));
    });
  });

  group('VoiceRuntimeInstaller.selectAudioCppDevice', () {
    final String sampleJson = jsonEncode(<String, dynamic>{
      'devices': <Map<String, dynamic>>[
        <String, dynamic>{'backend': 'vulkan', 'index': 0, 'type': 'integrated'},
        <String, dynamic>{'backend': 'cuda', 'index': 1, 'type': 'discrete'},
        <String, dynamic>{'backend': 'rocm', 'index': 2, 'type': 'discrete'},
        <String, dynamic>{'backend': 'metal', 'index': 0, 'type': 'integrated'},
      ],
    });

    test('prefers native backend matching preferredBackend', () {
      expect(
        VoiceRuntimeInstaller.selectAudioCppDevice(
          sampleJson,
          preferredBackend: 'cuda',
        ),
        (backend: 'cuda', device: 1),
      );
      expect(
        VoiceRuntimeInstaller.selectAudioCppDevice(
          sampleJson,
          preferredBackend: 'rocm',
        ),
        (backend: 'rocm', device: 2),
      );
      expect(
        VoiceRuntimeInstaller.selectAudioCppDevice(
          sampleJson,
          preferredBackend: 'metal',
        ),
        (backend: 'metal', device: 0),
      );
      expect(
        VoiceRuntimeInstaller.selectAudioCppDevice(
          sampleJson,
          preferredBackend: 'vulkan',
        ),
        (backend: 'vulkan', device: 0),
      );
    });

    test('returns null when only CPU devices exist', () {
      final String cpuOnly = jsonEncode(<String, dynamic>{
        'devices': <Map<String, dynamic>>[
          <String, dynamic>{'backend': 'cpu', 'index': 0, 'type': 'cpu'},
        ],
      });
      expect(
        VoiceRuntimeInstaller.selectAudioCppDevice(
          cpuOnly,
          preferredBackend: 'cuda',
        ),
        isNull,
      );
    });
  });
}
