import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/inference/audio_pcm_decoder.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_whisper_asr_service.dart';

Uint8List _buildPcm16Wav({
  required int sampleRate,
  required int channels,
  required int numFrames,
  double frequencyHz = 440.0,
}) {
  final int dataBytes = numFrames * channels * 2;
  final ByteData bd = ByteData(44 + dataBytes);
  final List<int> riff = ascii.encode('RIFF');
  final List<int> wave = ascii.encode('WAVE');
  final List<int> fmt = ascii.encode('fmt ');
  final List<int> data = ascii.encode('data');
  for (int i = 0; i < 4; i++) {
    bd.setUint8(i, riff[i]);
    bd.setUint8(8 + i, wave[i]);
    bd.setUint8(12 + i, fmt[i]);
    bd.setUint8(36 + i, data[i]);
  }
  bd.setUint32(4, 36 + dataBytes, Endian.little);
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little); // PCM
  bd.setUint16(22, channels, Endian.little);
  bd.setUint32(24, sampleRate, Endian.little);
  bd.setUint32(28, sampleRate * channels * 2, Endian.little);
  bd.setUint16(32, channels * 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  bd.setUint32(40, dataBytes, Endian.little);
  int offset = 44;
  for (int f = 0; f < numFrames; f++) {
    final double s = math.sin(2 * math.pi * frequencyHz * f / sampleRate) * 0.5;
    final int sample = (s * 32767).round().clamp(-32768, 32767);
    for (int c = 0; c < channels; c++) {
      bd.setInt16(offset, sample, Endian.little);
      offset += 2;
    }
  }
  return bd.buffer.asUint8List();
}

/// Encodes a UTF-8 string into OpenAI GPT-2 / Whisper byte-BPE token characters.
String _bytesToGpt2Token(String text) {
  final List<int> bs = <int>[
    for (int i = 33; i <= 126; i++) i,
    for (int i = 161; i <= 172; i++) i,
    for (int i = 174; i <= 255; i++) i,
  ];
  final Set<int> bsSet = bs.toSet();
  final List<int> cs = List<int>.from(bs);
  int n = 0;
  for (int b = 0; b < 256; b++) {
    if (!bsSet.contains(b)) {
      bs.add(b);
      cs.add(256 + n);
      n++;
    }
  }
  final Map<int, int> byteToRune = <int, int>{
    for (int i = 0; i < 256; i++) bs[i]: cs[i],
  };
  final List<int> utf8Bytes = utf8.encode(text);
  return String.fromCharCodes(utf8Bytes.map((int b) => byteToRune[b]!));
}

void main() {
  group('OnnxModelStore Whisper-Tiny manifest', () {
    test('contains whisper-tiny-int8 with 3 verified files and dual mirrors', () {
      final OnnxModelManifest manifest = OnnxModelStore.manifests.singleWhere(
        (OnnxModelManifest m) => m.id == OnnxModelStore.asrWhisperTinyManifestId,
      );
      expect(manifest.kind, 'asr');
      expect(manifest.files.length, 3);
      for (final OnnxModelFile file in manifest.files) {
        expect(file.sizeBytes, greaterThan(0));
        expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(file.sha256), isTrue);
        expect(file.urls[OnnxModelSource.modelScope], isNotEmpty);
        expect(file.urls[OnnxModelSource.huggingFace], isNotEmpty);
      }
      final int totalBytes = manifest.files.fold<int>(
        0,
        (int sum, OnnxModelFile f) => sum + f.sizeBytes,
      );
      expect(totalBytes, lessThan(45 * 1024 * 1024));
    });
  });

  group('AudioPcmDecoder', () {
    test('decodes mono 16 kHz PCM16 WAV accurately', () {
      final Uint8List wav = _buildPcm16Wav(
        sampleRate: 16000,
        channels: 1,
        numFrames: 1600,
      );
      final Float32List pcm = AudioPcmDecoder.decodeWavBytesToPcm16k(wav);
      expect(pcm.length, 1600);
      expect(pcm.every((double v) => v.isFinite && v >= -1.0 && v <= 1.0), isTrue);
      final double maxAbs = pcm.fold<double>(
        0.0,
        (double m, double v) => v.abs() > m ? v.abs() : m,
      );
      expect(maxAbs, closeTo(0.5, 0.02));
    });

    test('decodes WAVE_FORMAT_EXTENSIBLE recordings', () {
      final Uint8List plain = _buildPcm16Wav(
        sampleRate: 16000,
        channels: 1,
        numFrames: 1600,
      );
      // The same samples behind a 40 byte extensible fmt chunk.
      final Uint8List wav = Uint8List(plain.length + 24);
      wav.setRange(0, 36, plain);
      wav.setRange(60, wav.length, plain, 36);
      ByteData.sublistView(wav)
        ..setUint32(4, wav.length - 8, Endian.little)
        ..setUint32(16, 40, Endian.little)
        ..setUint16(20, 0xFFFE, Endian.little)
        ..setUint16(36, 22, Endian.little)
        ..setUint16(44, 1, Endian.little);
      expect(
        AudioPcmDecoder.decodeWavBytesToPcm16k(wav),
        AudioPcmDecoder.decodeWavBytesToPcm16k(plain),
      );
    });

    test('downmixes stereo and resamples 44.1 kHz WAV to 16 kHz', () {
      final Uint8List wav = _buildPcm16Wav(
        sampleRate: 44100,
        channels: 2,
        numFrames: 4410, // 0.1s
      );
      final Float32List pcm = AudioPcmDecoder.decodeWavBytesToPcm16k(wav);
      expect(pcm.length, inInclusiveRange(1590, 1605));
    });
  });

  group('OnnxWhisperAsrService', () {
    test('computeLogMelSpectrogram outputs [80, 3000] normalized values', () {
      final Float32List pcm = Float32List(1600);
      for (int i = 0; i < pcm.length; i++) {
        pcm[i] = math.sin(2 * math.pi * 440.0 * i / 16000.0) * 0.5;
      }
      final Float32List mel = OnnxWhisperAsrService.computeLogMelSpectrogram(pcm);
      expect(mel.length, 80 * 3000);
      for (final double v in mel) {
        expect(v.isFinite, isTrue);
      }
      final double maxVal = mel.reduce(math.max);
      final double minVal = mel.reduce(math.min);
      expect(maxVal, greaterThan(minVal));
      expect(maxVal - minVal, lessThanOrEqualTo(2.01)); // 8.0 / 4.0 dynamic range
    });

    test('computeWhisperLogMel runs safely inside a background isolate', () async {
      final Float32List pcm = Float32List(1600);
      for (int i = 0; i < pcm.length; i++) {
        pcm[i] = math.sin(2 * math.pi * 440.0 * i / 16000.0) * 0.5;
      }
      final Float32List mel = await compute(computeWhisperLogMel, pcm);
      expect(mel.length, 80 * 3000);
      expect(mel.first.isFinite, isTrue);
    });

    test('decodeTokenIds decodes EN, ZH, JA and skips special tokens', () {
      final Map<int, String> vocab = <int, String>{
        10: _bytesToGpt2Token('Hello '),
        11: _bytesToGpt2Token('你好世界 '),
        12: _bytesToGpt2Token('こんにちは'),
        50257: '<|endoftext|>',
        50258: '<|startoftranscript|>',
        50260: '<|zh|>',
      };
      final String decoded = OnnxWhisperAsrService.decodeTokenIds(
        const <int>[50258, 50260, 10, 11, 12, 50257],
        vocab,
      );
      expect(decoded, 'Hello 你好世界 こんにちは');
    });
  });
}
