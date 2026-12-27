import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../path_service.dart';

/// Cross-platform audio decoder producing mono 16 kHz Float32 PCM (`[-1, 1]`)
/// for on-device Whisper-Tiny ONNX ASR.
///
/// Strategy:
/// - RIFF/WAVE files: decoded in pure Dart on all 5 platforms.
/// - macOS / iOS: `AVAudioFile` + `AVAudioConverter` via platform channel.
/// - Android: `MediaExtractor` + `MediaCodec` via platform channel.
/// - Linux / Windows (or fallback): `ffmpeg` CLI if available on `PATH`.
class AudioPcmDecoder {
  static const int targetSampleRate = 16000;
  static const int defaultMaxSamples = targetSampleRate * 30;
  static const MethodChannel _channel = MethodChannel(
    'jhentai/native_audio_decoder',
  );

  static Future<Float32List> decodeFileToPcm16k(
    String filePath, {
    int maxSamples = defaultMaxSamples,
  }) async {
    final File file = File(filePath);
    if (!await file.exists()) {
      throw StateError('参考音频文件不存在：$filePath');
    }

    // Pure-Dart fast path for standard RIFF/WAVE files (zero platform overhead).
    final Uint8List bytes = await file.readAsBytes();
    if (_looksLikeWav(bytes)) {
      try {
        return await Isolate.run(
          () => decodeWavBytesToPcm16k(bytes, maxSamples: maxSamples),
        );
      } on FormatException {
        // An encoding this decoder does not know, e.g. ADPCM: the platform
        // decoder or ffmpeg may.
      }
    }

    if (Platform.isMacOS || Platform.isIOS || Platform.isAndroid) {
      try {
        final Object? raw = await _channel.invokeMethod<Object?>(
          'decodePcm16k',
          <String, dynamic>{
            'path': filePath,
            'maxSeconds': maxSamples / targetSampleRate,
          },
        );
        if (raw is Float32List && raw.isNotEmpty) {
          return raw.length <= maxSamples
              ? raw
              : Float32List.sublistView(raw, 0, maxSamples);
        }
        if (raw is Uint8List && raw.lengthInBytes >= 4) {
          final Float32List view = raw.buffer.asFloat32List(
            raw.offsetInBytes,
            raw.lengthInBytes ~/ 4,
          );
          if (view.isNotEmpty) {
            return view.length <= maxSamples
                ? view
                : Float32List.sublistView(view, 0, maxSamples);
          }
        }
        if (raw is List && raw.isNotEmpty) {
          final int len = math.min(raw.length, maxSamples);
          final Float32List out = Float32List(len);
          for (int i = 0; i < len; i++) {
            out[i] = (raw[i] as num).toDouble();
          }
          return out;
        }
      } on MissingPluginException {
        // Fall through to ffmpeg fallback.
      } on PlatformException {
        // Fall through to ffmpeg fallback.
      }
    }

    // Linux / Windows / fallback: bundled ffmpeg first, then PATH.
    try {
      final String? ffmpegBin = await resolveFfmpegExecutable();
      if (ffmpegBin == null) {
        throw StateError('ffmpeg not found');
      }
      final int maxSeconds = (maxSamples / targetSampleRate).ceil();
      final ProcessResult res = await Process.run(
        ffmpegBin,
        <String>[
          '-v',
          'error',
          '-i',
          filePath,
          '-t',
          '$maxSeconds',
          '-ac',
          '1',
          '-ar',
          '$targetSampleRate',
          '-f',
          'f32le',
          'pipe:1',
        ],
        stdoutEncoding: null,
      );
      if (res.exitCode == 0 && res.stdout is List<int>) {
        final Uint8List outBytes = Uint8List.fromList(res.stdout as List<int>);
        final int count = math.min(outBytes.lengthInBytes ~/ 4, maxSamples);
        final Float32List pcm = Float32List(count);
        final ByteData bd = ByteData.sublistView(outBytes);
        for (int i = 0; i < count; i++) {
          pcm[i] = bd.getFloat32(i * 4, Endian.little);
        }
        if (pcm.isNotEmpty) {
          return pcm;
        }
      }
    } on ProcessException {
      // ffmpeg unavailable.
    } on StateError {
      // ffmpeg unavailable.
    }

    throw StateError('无法解码参考音频（请使用 WAV/MP3/M4A 格式，或在桌面端内置/安装 ffmpeg）');
  }

  /// Resolves a bundled `ffmpeg` executable before falling back to `PATH`.
  static Future<String?> resolveFfmpegExecutable({
    String? exeDirOverride,
    String? dataDirOverride,
  }) async {
    final String binName = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
    final String? envPath = Platform.environment['JHENTAI_FFMPEG_PATH']?.trim();
    if (envPath != null && envPath.isNotEmpty && await File(envPath).exists()) {
      return envPath;
    }
    final String exeDir = exeDirOverride ?? p.dirname(Platform.resolvedExecutable);
    final List<String> candidates = <String>[
      p.join(exeDir, 'bin', binName),
      p.join(exeDir, binName),
      p.join(
        exeDir,
        'data',
        'flutter_assets',
        'assets',
        'bin',
        Platform.operatingSystem,
        binName,
      ),
    ];
    if (dataDirOverride != null && dataDirOverride.isNotEmpty) {
      candidates.add(p.join(dataDirOverride, 'bin', binName));
    } else {
      try {
        candidates.add(p.join(pathService.jhDataDir.path, 'bin', binName));
      } on Object {
        // PathService may not be initialized in isolated tests.
      }
    }
    for (final String candidate in candidates) {
      if (await File(candidate).exists()) {
        return candidate;
      }
    }
    return binName;
  }

  static bool _looksLikeWav(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x41 &&
      bytes[10] == 0x56 &&
      bytes[11] == 0x45;

  /// Pure-Dart RIFF/WAVE decoder supporting PCM 8/16/24/32-bit and IEEE float32.
  static Float32List decodeWavBytesToPcm16k(
    Uint8List bytes, {
    int maxSamples = defaultMaxSamples,
  }) {
    if (!_looksLikeWav(bytes)) {
      throw const FormatException('Not a valid RIFF/WAVE buffer');
    }
    final ByteData data = ByteData.sublistView(bytes);
    int pos = 12;
    int? audioFormat;
    int channels = 1;
    int sampleRate = targetSampleRate;
    int bitsPerSample = 16;
    int dataOffset = -1;
    int dataLength = 0;

    while (pos + 8 <= bytes.length) {
      final String chunkId = String.fromCharCodes(bytes.sublist(pos, pos + 4));
      final int chunkSize = data.getUint32(pos + 4, Endian.little);
      final int payloadStart = pos + 8;
      if (payloadStart > bytes.length) {
        break;
      }
      final int safeSize = math.min(chunkSize, bytes.length - payloadStart);
      if (chunkId == 'fmt ' && safeSize >= 16) {
        audioFormat = data.getUint16(payloadStart, Endian.little);
        channels = math.max(1, data.getUint16(payloadStart + 2, Endian.little));
        sampleRate = math.max(
          1,
          data.getUint32(payloadStart + 4, Endian.little),
        );
        bitsPerSample = data.getUint16(payloadStart + 14, Endian.little);
        // WAVE_FORMAT_EXTENSIBLE, usual for 24-bit recordings: the real format
        // is the first field of the sub-format GUID.
        if (audioFormat == 0xFFFE && safeSize >= 26) {
          audioFormat = data.getUint16(payloadStart + 24, Endian.little);
        }
      } else if (chunkId == 'data') {
        dataOffset = payloadStart;
        dataLength = safeSize;
        break;
      }
      pos = payloadStart + chunkSize + (chunkSize.isOdd ? 1 : 0);
    }

    if (audioFormat == null || dataOffset < 0 || dataLength <= 0) {
      throw const FormatException('WAV missing fmt or data chunk');
    }
    final int bytesPerSample = bitsPerSample ~/ 8;
    if (bytesPerSample <= 0) {
      throw FormatException('Unsupported WAV bit depth: $bitsPerSample');
    }
    final int frameSize = bytesPerSample * channels;
    final int totalFrames = dataLength ~/ frameSize;
    if (totalFrames <= 0) {
      return Float32List(0);
    }
    final int maxSrcFrames = math.min(
      totalFrames,
      ((maxSamples * sampleRate) / targetSampleRate).ceil() + 2,
    );
    final Float32List mono = Float32List(maxSrcFrames);

    for (int f = 0; f < maxSrcFrames; f++) {
      final int frameStart = dataOffset + f * frameSize;
      double sum = 0;
      for (int c = 0; c < channels; c++) {
        final int offset = frameStart + c * bytesPerSample;
        if (audioFormat == 3 && bitsPerSample == 32) {
          sum += data.getFloat32(offset, Endian.little);
        } else if (audioFormat == 1 && bitsPerSample == 8) {
          sum += (bytes[offset] - 128) / 128.0;
        } else if (audioFormat == 1 && bitsPerSample == 16) {
          sum += data.getInt16(offset, Endian.little) / 32768.0;
        } else if (audioFormat == 1 && bitsPerSample == 24) {
          int v =
              bytes[offset] |
              (bytes[offset + 1] << 8) |
              (bytes[offset + 2] << 16);
          if ((v & 0x800000) != 0) {
            v |= 0xFF000000;
          }
          sum += v.toSigned(32) / 8388608.0;
        } else if (audioFormat == 1 && bitsPerSample == 32) {
          sum += data.getInt32(offset, Endian.little) / 2147483648.0;
        } else {
          throw FormatException(
            'Unsupported WAV format=$audioFormat bits=$bitsPerSample',
          );
        }
      }
      mono[f] = (sum / channels).clamp(-1.0, 1.0);
    }

    if (sampleRate == targetSampleRate) {
      return mono.length <= maxSamples
          ? mono
          : Float32List.sublistView(mono, 0, maxSamples);
    }
    final int outLen = math.min(
      maxSamples,
      math.max(1, (mono.length * targetSampleRate / sampleRate).floor()),
    );
    final Float32List out = Float32List(outLen);
    final double ratio = sampleRate / targetSampleRate;
    for (int i = 0; i < outLen; i++) {
      final double srcPos = i * ratio;
      final int idx = srcPos.floor();
      final double frac = srcPos - idx;
      final double s0 = mono[math.min(idx, mono.length - 1)];
      final double s1 = mono[math.min(idx + 1, mono.length - 1)];
      out[i] = s0 + (s1 - s0) * frac;
    }
    return out;
  }
}
