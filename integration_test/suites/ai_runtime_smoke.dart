import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/inference/audio_pcm_decoder.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/inference/onnx_whisper_asr_service.dart';
import 'package:path/path.dart' as p;

import 'smoke_helpers.dart';

void registerAiRuntimeSmokeTests(Directory Function() getTempDir) {
  test('ONNX Runtime init & available providers', () async {
    final Stopwatch sw = Stopwatch()..start();
    final bool ok = await OnnxRuntime.instance.initialize();
    sw.stop();

    expect(ok, isTrue, reason: 'ONNX Runtime failed to initialize');
    expect(OnnxRuntime.instance.isAvailable, isTrue);
    expect(OnnxRuntime.instance.availableProviders, isNotEmpty);
    // ignore: avoid_print
    print(
      '[SMOKE] ONNX Runtime init: elapsed=${sw.elapsedMilliseconds}ms '
      'providers=${OnnxRuntime.instance.availableProviders}',
    );
  });

  test(
    'Whisper-Tiny INT8 on-demand download, SHA-256, isolate mel, real ASR & UI loop',
    () async {
      final Directory tempDir = getTempDir();
      final Directory whisperStore = Directory(
        p.join(tempDir.path, 'whisper_store_fresh'),
      );
      OnnxModelStore.instance.rootOverride = whisperStore;

      final String wavPath = p.join(tempDir.path, 'test_ref.wav');
      final Uint8List wavBytes = buildTestWav16kMono(seconds: 1.5);
      await File(wavPath).writeAsBytes(wavBytes, flush: true);

      // Verify real WAV decode and compute() isolate transfer for log-Mel.
      final Float32List pcm = await AudioPcmDecoder.decodeFileToPcm16k(wavPath);
      expect(pcm.length, 24000);
      final Float32List mel = await compute(computeWhisperLogMel, pcm);
      expect(
        mel.length,
        OnnxWhisperAsrService.nMels * OnnxWhisperAsrService.nbFrames,
      );

      int ticks = 0;
      final Timer uiLoopProbe = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => ticks++,
      );
      final Stopwatch sw = Stopwatch()..start();
      try {
        final result = await onnxWhisperAsrService.transcribeFile(
          wavPath,
          autoDownload: true,
        );
        sw.stop();
        expect(
          OnnxModelStore.instance.isManifestDownloaded(
            OnnxModelStore.asrWhisperTinyManifestId,
          ),
          isTrue,
        );
        expect(result.elapsedMs, greaterThan(0));
        expect(result.language, isNotEmpty);
        expect(
          ticks,
          greaterThan(0),
          reason: 'Root isolate event loop was blocked during Whisper ASR',
        );
        // ignore: avoid_print
        print(
          '[SMOKE] Whisper-Tiny INT8: lang=${result.language} '
          'elapsed=${result.elapsedMs}ms total=${sw.elapsedMilliseconds}ms '
          'uiTicks=$ticks text="${result.text}"',
        );
      } finally {
        uiLoopProbe.cancel();
        OnnxModelStore.instance.rootOverride = null;
      }
    },
    // Downloads ~42 MB first.
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test(
    'Whisper-Tiny INT8 graceful handling of empty & invalid audio',
    () async {
      final Directory tempDir = getTempDir();
      final Directory whisperStore = Directory(
        p.join(tempDir.path, 'whisper_store_fresh'),
      );
      OnnxModelStore.instance.rootOverride = whisperStore;
      try {
        // 1. Zero-length WAV (valid header, 0 samples) -> empty result.
        final String emptyWavPath = p.join(tempDir.path, 'empty.wav');
        await File(emptyWavPath).writeAsBytes(
          buildTestWav16kMono(seconds: 0),
          flush: true,
        );
        await expectLater(
          AudioPcmDecoder.decodeFileToPcm16k(emptyWavPath),
          throwsA(anyOf(isA<FormatException>(), isA<StateError>())),
        );

        // 2. Garbage bytes -> FormatException / StateError (never crashes).
        final String badPath = p.join(tempDir.path, 'corrupt.bin');
        await File(badPath).writeAsBytes(
          Uint8List.fromList(<int>[0, 1, 2, 3, 4, 5]),
          flush: true,
        );
        await expectLater(
          onnxWhisperAsrService.transcribeFile(badPath, autoDownload: false),
          throwsA(anyOf(isA<StateError>(), isA<FormatException>())),
        );

        // 3. Missing file -> StateError.
        final String missingPath = p.join(tempDir.path, 'does_not_exist.wav');
        await expectLater(
          onnxWhisperAsrService.transcribeFile(missingPath, autoDownload: false),
          throwsA(isA<StateError>()),
        );

        // ignore: avoid_print
        print('[SMOKE] Whisper-Tiny invalid/empty audio errors handled cleanly');
      } finally {
        OnnxModelStore.instance.rootOverride = null;
      }
    },
  );
}
