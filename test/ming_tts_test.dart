import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/fish_audio_host_probe.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:path/path.dart' as p;

const int _gib = 1024 * 1024 * 1024;

FishAudioEvaluationResult _evaluate(
  FishAudioHostOs os, {
  required int ramGib,
  bool appleSilicon = false,
}) => FishAudioModelCatalog.evaluateForHost(
  FishAudioHostEnvironment(
    os: os,
    storagePath: '/tmp/ming',
    isAppleSilicon: appleSilicon,
    totalRamBytes: ramGib * _gib,
    freeDiskBytes: 100 * _gib,
  ),
);

/// Hugging Face tree + resolve endpoints; everything else is 404.
Future<HttpServer> _startRepo(Map<String, List<int>> files) async {
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  server.listen((HttpRequest request) async {
    final String path = request.uri.path;
    final int marker = path.indexOf('/resolve/main/');
    if (path.startsWith('/api/models/') && path.endsWith('/tree/main')) {
      request.response.write(
        jsonEncode(<Map<String, dynamic>>[
          for (final MapEntry<String, List<int>> e in files.entries)
            <String, dynamic>{
              'type': 'file',
              'path': e.key,
              'size': e.value.length,
            },
        ]),
      );
    } else if (marker >= 0 &&
        files.containsKey(path.substring(marker + '/resolve/main/'.length))) {
      request.response.add(
        files[path.substring(marker + '/resolve/main/'.length)]!,
      );
    } else {
      request.response.statusCode = HttpStatus.notFound;
    }
    await request.response.close();
  });
  return server;
}

void main() {
  group('recommendations', () {
    test('Apple Silicon 16GB lists Ming 8-bit first, not 4-bit', () {
      final FishAudioEvaluationResult result = _evaluate(
        FishAudioHostOs.macos,
        ramGib: 16,
        appleSilicon: true,
      );
      expect(result.recommended.first.model.id, 'ming3-tts-0.5b-mlx-8bit');
      final FishAudioModelRecommendation four = result.all.singleWhere(
        (r) => r.model.id == 'ming3-tts-0.5b-mlx-4bit',
      );
      expect(four.isCompatibleOs, isTrue);
      expect(four.isRecommended, isFalse);
    });

    test('Apple Silicon 32GB keeps Fish first', () {
      final FishAudioEvaluationResult result = _evaluate(
        FishAudioHostOs.macos,
        ramGib: 32,
        appleSilicon: true,
      );
      expect(
        result.recommended.first.model.generation,
        FishAudioGeneration.fishAudio3,
      );
      expect(result.recommended.last.model.id, 'ming3-tts-0.5b-mlx-8bit');
    });

    test('Windows and Linux without a GPU recommend Ming GGUF', () {
      for (final FishAudioHostOs os in <FishAudioHostOs>[
        FishAudioHostOs.windows,
        FishAudioHostOs.linux,
      ]) {
        expect(
          _evaluate(os, ramGib: 8).recommended.first.model.id,
          'ming3-tts-0.5b-gguf-q8',
        );
      }
    });

    test('Ming is never offered on mobile', () {
      expect(
        _evaluate(FishAudioHostOs.mobile, ramGib: 16).all.where(
          (r) =>
              r.model.generation == FishAudioGeneration.ming3 &&
              (r.isCompatibleOs || r.isRecommended),
        ),
        isEmpty,
      );
    });
  });

  group('download', () {
    late Directory root;

    setUp(() async {
      root = await Directory.systemTemp.createTemp('ming_store_');
    });
    tearDown(() => root.delete(recursive: true));

    Future<FishAudioModelStore> store(Map<String, List<int>> files) async {
      // ModelScope does not have the repository.
      final HttpServer missing = await _startRepo(<String, List<int>>{});
      final HttpServer upstream = await _startRepo(files);
      addTearDown(() => missing.close(force: true));
      addTearDown(() => upstream.close(force: true));
      return FishAudioModelStore(
        rootDirectory: root,
        modelScopeBaseUrlOverride: 'http://127.0.0.1:${missing.port}',
        upstreamBaseUrlOverride: 'http://127.0.0.1:${upstream.port}',
        safetyReserveBytes: 0,
        diskSpaceProbe: (_) async => _gib,
        hostProbe: FishAudioHostProbe(
          osOverride: FishAudioHostOs.linux,
          commandRunner:
              (String exe, List<String> args) async => ProcessResult(
                0,
                exe == 'nvidia-smi' ? 0 : 1,
                'NVIDIA Test, 8192\n',
                '',
              ),
          fileReader: (_) async => null,
        ),
      );
    }

    test('keeps one subfolder and strips its prefix', () async {
      const String id = 'ming3-tts-0.5b-mlx-4bit';
      final FishAudioModelStore target = await store(<String, List<int>>{
        'README.md': <int>[1],
        '4bit/config.json': <int>[4],
        '8bit/config.json': <int>[8],
      });
      await target.download(id);

      expect(await target.installState(id), ModelInstallState.ready);
      final Directory dir = target.modelDirectory(id);
      expect(await File(p.join(dir.path, 'config.json')).readAsBytes(), <int>[4]);
      expect(await Directory(p.join(dir.path, '8bit')).exists(), isFalse);
      expect(await File(p.join(dir.path, 'README.md')).exists(), isFalse);
    });

    test('takes only the listed GGUF and writes server.json', () async {
      const String id = 'ming3-tts-0.5b-gguf-q8';
      const String gguf = 'ming-3.0-tts-0.5b-q8_0.gguf';
      final FishAudioModelStore target = await store(<String, List<int>>{
        gguf: <int>[1, 2, 3],
        'ming-3.0-tts-0.5b-bf16.gguf': <int>[4],
      });
      await target.download(id, endpointUrl: 'http://127.0.0.1:9090');

      final String dir = target.modelDirectory(id).path;
      expect(
        await File(p.join(dir, 'ming-3.0-tts-0.5b-bf16.gguf')).exists(),
        isFalse,
      );
      final Map<String, dynamic> config =
          jsonDecode(await File(p.join(dir, 'server.json')).readAsString())
              as Map<String, dynamic>;
      expect(config['backend'], 'cuda');
      expect(config['port'], 9090);
      expect((config['models'] as List).single['path'], p.join(dir, gguf));
    });
  });

  group('request body', () {
    test('detects the language', () {
      expect(FishAudioSpeechService.detectSpeechLanguage('本当にそう'), 'ja');
      expect(FishAudioSpeechService.detectSpeechLanguage('안녕'), 'ko');
      expect(FishAudioSpeechService.detectSpeechLanguage('你好'), 'zh');
      expect(FishAudioSpeechService.detectSpeechLanguage('hello'), 'en');
    });

    test('mlx-audio body strips markup and picks a built-in voice', () {
      final Map<String, dynamic> body =
          FishAudioSpeechService.buildMingRequestBody(
            runtimeKind: FishAudioRuntimeKind.mlxAudio,
            model: '/models/ming',
            text: '[excited]你好',
          );
      expect(body['input'], '你好');
      expect(body['model'], '/models/ming');
      expect(body['voice'], '灵小柔');
      expect(body['temperature'], 0.0);
      expect(body['response_format'], 'wav');
      expect(body.containsKey('lang_code'), isFalse);
    });

    test('mlx-audio body always sends ref_text when cloning', () {
      final Map<String, dynamic> body =
          FishAudioSpeechService.buildMingRequestBody(
            runtimeKind: FishAudioRuntimeKind.mlxAudio,
            model: '/models/ming',
            text: '你好',
            referenceAudio: '/ref.mp3',
            referenceText: '',
          );
      expect(body['ref_audio'], '/ref.mp3');
      expect(body.containsKey('ref_text'), isTrue);
      expect(body['ref_text'], '');
      expect(body.containsKey('voice'), isFalse);
    });

    test('audio.cpp body clones from a reference', () {
      final Map<String, dynamic> body =
          FishAudioSpeechService.buildMingRequestBody(
            runtimeKind: FishAudioRuntimeKind.audioCpp,
            model: 'ignored',
            text: 'そうです',
            referenceAudio: '/ref.wav',
            referenceText: 'ref',
          );
      expect(body['model'], 'ming-tts');
      expect(body['language'], 'ja');
      expect(body['voice_ref'], '/ref.wav');
      expect(body['reference_text'], 'ref');
      expect(body.containsKey('options'), isFalse);
    });
  });
}
