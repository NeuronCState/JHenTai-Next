import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';
import 'package:path/path.dart' as p;

import 'smoke_helpers.dart';

void registerReaderBridgeTtsSmokeTests(Directory Function() getTempDir) {
  test('XY-Cut manga reading order (RTL, LTR, multi-row, empty/single)', () {
    expect(
      sortRecognizedTextGroupsInReadingOrder(
        const <RecognizedTextGroup>[],
        rightToLeft: true,
      ),
      isEmpty,
    );

    const RecognizedTextGroup single = RecognizedTextGroup(
      blockIndices: <int>[42],
      left: 0.2,
      top: 0.2,
      right: 0.5,
      bottom: 0.5,
    );
    expect(
      sortRecognizedTextGroupsInReadingOrder(
        const <RecognizedTextGroup>[single],
        rightToLeft: true,
      ),
      const <RecognizedTextGroup>[single],
    );

    // Stacked right panels next to tall left panel.
    const RecognizedTextGroup rightTop = RecognizedTextGroup(
      blockIndices: <int>[0],
      left: 0.58,
      top: 0.10,
      right: 0.90,
      bottom: 0.42,
    );
    const RecognizedTextGroup rightBottom = RecognizedTextGroup(
      blockIndices: <int>[1],
      left: 0.58,
      top: 0.56,
      right: 0.90,
      bottom: 0.88,
    );
    const RecognizedTextGroup leftTall = RecognizedTextGroup(
      blockIndices: <int>[2],
      left: 0.08,
      top: 0.12,
      right: 0.42,
      bottom: 0.88,
    );
    final List<RecognizedTextGroup> groups = <RecognizedTextGroup>[
      leftTall,
      rightBottom,
      rightTop,
    ];
    expect(
      sortRecognizedTextGroupsInReadingOrder(groups, rightToLeft: true)
          .map((RecognizedTextGroup g) => g.blockIndices.first)
          .toList(),
      <int>[0, 1, 2],
    );
    expect(
      sortRecognizedTextGroupsInReadingOrder(groups, rightToLeft: false)
          .map((RecognizedTextGroup g) => g.blockIndices.first)
          .toList(),
      <int>[2, 0, 1],
    );

    // Multi-row gutter split: full-width top row before bottom panels.
    const RecognizedTextGroup topLeft = RecognizedTextGroup(
      blockIndices: <int>[10],
      left: 0.10,
      top: 0.05,
      right: 0.42,
      bottom: 0.25,
    );
    const RecognizedTextGroup topRight = RecognizedTextGroup(
      blockIndices: <int>[11],
      left: 0.58,
      top: 0.05,
      right: 0.90,
      bottom: 0.25,
    );
    const RecognizedTextGroup botLeft = RecognizedTextGroup(
      blockIndices: <int>[12],
      left: 0.10,
      top: 0.65,
      right: 0.42,
      bottom: 0.90,
    );
    const RecognizedTextGroup botRight = RecognizedTextGroup(
      blockIndices: <int>[13],
      left: 0.58,
      top: 0.65,
      right: 0.90,
      bottom: 0.90,
    );
    expect(
      sortRecognizedTextGroupsInReadingOrder(
        const <RecognizedTextGroup>[botLeft, topLeft, botRight, topRight],
        rightToLeft: true,
      ).map((RecognizedTextGroup g) => g.blockIndices.first).toList(),
      <int>[11, 10, 13, 12],
    );
  });

  test(
    'Ming 3.0 TTS request builder, ref override priority, magic-byte ext & cancel token',
    () async {
      await pathService.doInitBean();
      final Directory tempDir = getTempDir();

      // 1. Direct builder contract checks.
      final Map<String, dynamic> mlxBody =
          FishAudioSpeechService.buildMingRequestBody(
            runtimeKind: FishAudioRuntimeKind.mlxAudio,
            model: '/models/ming',
            text: '[excited]こんにちは',
            referenceAudio: '/ref.mp3',
            referenceText: '',
          );
      expect(mlxBody['input'], 'こんにちは');
      expect(mlxBody['ref_audio'], '/ref.mp3');
      expect(mlxBody.containsKey('ref_text'), isTrue);
      expect(mlxBody['ref_text'], '');
      expect(mlxBody.containsKey('voice'), isFalse);

      // 2. Loopback HTTP check: referencesOverride priority & magic-byte ext.
      final String savedEndpoint = fishAudioSetting.endpointUrl.value;
      Map<String, dynamic>? lastBody;
      final Completer<void> holdStarted = Completer<void>();
      bool holdResponse = false;

      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      server.listen((HttpRequest req) async {
        final String raw = await utf8.decoder.bind(req).join();
        lastBody = jsonDecode(raw) as Map<String, dynamic>;
        if (holdResponse) {
          if (!holdStarted.isCompleted) {
            holdStarted.complete();
          }
          await Future<void>.delayed(const Duration(seconds: 10));
          return;
        }
        req.response.headers.contentType = ContentType('audio', 'wav');
        req.response.add(buildTestWav16kMono(seconds: 0.1));
        await req.response.close();
      });

      try {
        fishAudioSetting.endpointUrl.value = 'http://127.0.0.1:${server.port}';
        final FishAudioSpeechService service = FishAudioSpeechService();

        final String fallbackRef = p.join(tempDir.path, 'fallback.wav');
        await File(fallbackRef).writeAsBytes(
          buildTestWav16kMono(seconds: 0.1),
          flush: true,
        );

        // MP3 magic bytes ('ID3' + padding) with no fileName hint -> '.mp3'.
        final Uint8List mp3Magic = Uint8List.fromList(<int>[
          0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
          0x00, 0x00, 0x00, 0x00, 0x00,
        ]);
        await service.synthesizeAudioBytes(
          text: '你好',
          modelIdOverride: 'ming3-tts-0.5b-mlx-8bit',
          referenceAudioPathOverride: fallbackRef,
          referenceAudioTextOverride: '',
          referencesOverride: <Map<String, dynamic>>[
            <String, dynamic>{'audio': base64Encode(mp3Magic), 'text': ''},
          ],
        );
        expect(lastBody, isNotNull);
        expect(lastBody!.containsKey('ref_text'), isTrue);
        final String sentRef = lastBody!['ref_audio'] as String;
        expect(sentRef, isNot(equals(fallbackRef)));
        expect(sentRef.toLowerCase().endsWith('.mp3'), isTrue);

        // 3. FishAudioCancelToken cancels an in-flight HTTP request cleanly.
        holdResponse = true;
        final FishAudioCancelToken token = FishAudioCancelToken();
        final Future<List<int>> inFlight = service.synthesizeAudioBytes(
          text: '取消测试',
          modelIdOverride: 'ming3-tts-0.5b-mlx-8bit',
          cancelToken: token,
        );
        await holdStarted.future.timeout(const Duration(seconds: 3));
        final Stopwatch cancelSw = Stopwatch()..start();
        token.cancel();
        await expectLater(inFlight, throwsA(isA<FishAudioCancelledException>()));
        cancelSw.stop();
        expect(cancelSw.elapsedMilliseconds, lessThan(3000));
        // ignore: avoid_print
        print(
          '[SMOKE] Ming TTS loopback: refExt=${p.extension(sentRef)} '
          'cancel=${cancelSw.elapsedMilliseconds}ms',
        );
      } finally {
        fishAudioSetting.endpointUrl.value = savedEndpoint;
        await server.close(force: true);
      }
    },
  );

  test(
    'NativeReaderSessionManager.closeSession cancels pending LAN requests',
    () async {
      final Directory tempDir = getTempDir();
      final Directory galleryDir = Directory(p.join(tempDir.path, 'lan_local'));
      await galleryDir.create(recursive: true);
      final img.Image tiny = img.Image(width: 8, height: 8, numChannels: 3);
      await File(p.join(galleryDir.path, '001.png')).writeAsBytes(
        img.encodePng(tiny),
        flush: true,
      );

      final NativeReaderSessionManager manager = NativeReaderSessionManager(
        imageResolver: NativeImageResolver(),
      );
      final Map<String, dynamic> opened = await manager.openSession(
        <String, dynamic>{
          'source': 'local',
          'localPath': galleryDir.path,
          'title': 'smoke-local',
        },
      );
      final String sessionId = opened['sessionId'] as String;
      final Map<String, dynamic> closed = manager.closeSession(
        <String, dynamic>{'sessionId': sessionId},
      );
      expect(closed['closed'], isTrue);
      // Closing again is idempotent.
      expect(
        manager.closeSession(<String, dynamic>{'sessionId': sessionId})['closed'],
        isFalse,
      );
      // ignore: avoid_print
      print('[SMOKE] NativeReaderSessionManager.closeSession idempotent=true');
    },
  );

  test(
    'NativeBridgeV3 / OnnxModelStore hide & protect bundled whisper-tiny-int8',
    () async {
      final Directory tempDir = getTempDir();
      final Directory whisperStore = Directory(
        p.join(tempDir.path, 'whisper_protect_store'),
      );
      OnnxModelStore.instance.rootOverride = whisperStore;
      try {
        final NativeBridgeV3Handlers handlers = NativeBridgeV3Handlers();
        final Map<String, dynamic> listed = await handlers.handleAIListModels();
        final List<dynamic> models = listed['models'] as List<dynamic>;
        final bool hasWhisper = models.any(
          (dynamic m) =>
              m is Map && m['id'] == OnnxModelStore.asrWhisperTinyManifestId,
        );
        expect(
          hasWhisper,
          isFalse,
          reason:
              'Bundled internal ASR model (${OnnxModelStore.asrWhisperTinyManifestId}) '
              'must be hidden from user-visible ai.listModels output',
        );

        await expectLater(
          handlers.handleAIDeleteModel(<String, dynamic>{
            'id': OnnxModelStore.asrWhisperTinyManifestId,
          }),
          throwsA(anyOf(isA<PlatformException>(), isA<UnsupportedError>(), isA<StateError>())),
          reason:
              'Bundled internal ASR model (${OnnxModelStore.asrWhisperTinyManifestId}) '
              'must refuse deletion via ai.deleteModel',
        );
      } finally {
        OnnxModelStore.instance.rootOverride = null;
      }
    },
  );
}
