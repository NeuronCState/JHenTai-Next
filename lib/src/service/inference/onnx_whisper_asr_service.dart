import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show MethodChannel, rootBundle;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/service/inference/audio_pcm_decoder.dart';
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/onnx_runtime.dart';
import 'package:jhentai/src/service/log.dart';

/// Tiny (~40 MB) cross-platform on-device ASR powered by Whisper-Tiny INT8 ONNX
/// (`onnx-community/whisper-tiny`). Used strictly for transcribing TTS reference
/// audio clips on Android, iOS, macOS, Windows, and Linux.
class OnnxWhisperAsrService {
  static const int sampleRate = 16000;
  static const int nFft = 400;
  static const int hopLength = 160;
  static const int nMels = 80;
  static const int nbFrames = 3000;
  static const int nSamples = nbFrames * hopLength; // 480000 (30s)
  static const int vocabSize = 51865;

  static const int _sotToken = 50258;
  static const int _eotToken = 50257;
  static const int _transcribeToken = 50359;
  static const int _noTimestampsToken = 50363;
  static const int _langStart = 50259;
  static const int _langEnd = 50357;

  static const Map<int, String> _commonLangCodes = <int, String>{
    50259: 'en',
    50260: 'zh',
    50261: 'de',
    50262: 'es',
    50263: 'ru',
    50264: 'ko',
    50265: 'fr',
    50266: 'ja',
    50267: 'pt',
    50278: 'it',
    50279: 'he',
    50289: 'vi',
  };

  final InferenceTaskQueue _queue = InferenceTaskQueue();
  Map<int, String>? _cachedIdToToken;
  String? _cachedVocabPath;

  static Float32List? _cachedHannWindow;
  static Float32List? _cachedMelFilters; // [nMels, nFft~/2 + 1]
  static Float64List? _cachedCosTable; // [201 * 400]
  static Float64List? _cachedSinTable; // [201 * 400]
  static Map<int, int>? _cachedUnicodeToByte;

  static Float32List _hannWindow() {
    final Float32List? cached = _cachedHannWindow;
    if (cached != null) {
      return cached;
    }
    final Float32List w = Float32List(nFft);
    const double twoPiOverN = 2.0 * math.pi / nFft;
    for (int i = 0; i < nFft; i++) {
      w[i] = 0.5 * (1.0 - math.cos(twoPiOverN * i));
    }
    _cachedHannWindow = w;
    return w;
  }

  static void _ensureDftTables() {
    if (_cachedCosTable != null && _cachedSinTable != null) {
      return;
    }
    const int nFreq = nFft ~/ 2 + 1; // 201
    final Float64List cosT = Float64List(nFreq * nFft);
    final Float64List sinT = Float64List(nFreq * nFft);
    const double twoPiOverN = 2.0 * math.pi / nFft;
    for (int k = 0; k < nFreq; k++) {
      final int row = k * nFft;
      for (int n = 0; n < nFft; n++) {
        final double angle = twoPiOverN * k * n;
        cosT[row + n] = math.cos(angle);
        sinT[row + n] = math.sin(angle);
      }
    }
    _cachedCosTable = cosT;
    _cachedSinTable = sinT;
  }

  /// Exact Slaney Mel scale (matching librosa / OpenAI Whisper).
  static double _hzToMelSlaney(double freq) {
    const double fMin = 0.0;
    const double fSp = 200.0 / 3.0;
    const double minLogHz = 1000.0;
    const double minLogMel = (minLogHz - fMin) / fSp;
    final double logStep = math.log(6.4) / 27.0;
    if (freq >= minLogHz) {
      return minLogMel + math.log(freq / minLogHz) / logStep;
    }
    return (freq - fMin) / fSp;
  }

  static double _melToHzSlaney(double mel) {
    const double fMin = 0.0;
    const double fSp = 200.0 / 3.0;
    const double minLogHz = 1000.0;
    const double minLogMel = (minLogHz - fMin) / fSp;
    final double logStep = math.log(6.4) / 27.0;
    if (mel >= minLogMel) {
      return minLogHz * math.exp(logStep * (mel - minLogMel));
    }
    return fMin + fSp * mel;
  }

  static Float32List _melFilters() {
    final Float32List? cached = _cachedMelFilters;
    if (cached != null) {
      return cached;
    }
    const int nFreq = nFft ~/ 2 + 1; // 201
    final Float32List filters = Float32List(nMels * nFreq);
    final double melMin = _hzToMelSlaney(0.0);
    final double melMax = _hzToMelSlaney(sampleRate / 2.0);
    final List<double> fPts = List<double>.generate(
      nMels + 2,
      (int i) => _melToHzSlaney(melMin + (melMax - melMin) * i / (nMels + 1)),
    );
    final List<double> fftFreqs = List<double>.generate(
      nFreq,
      (int k) => (sampleRate / nFft) * k,
    );
    for (int m = 0; m < nMels; m++) {
      final double left = fPts[m];
      final double center = fPts[m + 1];
      final double right = fPts[m + 2];
      final double enorm = 2.0 / (right - left);
      final int row = m * nFreq;
      for (int k = 0; k < nFreq; k++) {
        final double f = fftFreqs[k];
        double val = 0.0;
        if (f >= left && f <= center && center > left) {
          val = (f - left) / (center - left);
        } else if (f > center && f <= right && right > center) {
          val = (right - f) / (right - center);
        }
        filters[row + k] = val * enorm;
      }
    }
    _cachedMelFilters = filters;
    return filters;
  }

  /// Computes OpenAI Whisper's `[80, 3000]` row-major log-Mel spectrogram.
  @visibleForTesting
  static Float32List computeLogMelSpectrogram(Float32List pcm16k) {
    final Float32List window = _hannWindow();
    final Float32List filters = _melFilters();
    _ensureDftTables();
    final Float64List cosT = _cachedCosTable!;
    final Float64List sinT = _cachedSinTable!;

    const int nFreq = nFft ~/ 2 + 1;
    const int halfFft = nFft ~/ 2;
    final int activeLen = math.min(pcm16k.length, nSamples);
    final Float32List padded = Float32List(activeLen + nFft);
    // Copy actual samples into [halfFft .. halfFft + activeLen)
    padded.setRange(halfFft, halfFft + activeLen, pcm16k, 0);
    // Reflect-pad left edge.
    for (int i = 0; i < halfFft; i++) {
      final int src = math.min(halfFft - i, activeLen - 1);
      padded[i] = src >= 0 ? pcm16k[src] : 0.0;
    }

    // Only compute STFT for non-silent leading frames; remaining frames use 0 power.
    final int activeFrames = math.min(
      nbFrames,
      math.max(1, (activeLen / hopLength).ceil() + 2),
    );
    final Float32List mel = Float32List(nMels * nbFrames);
    final Float64List windowed = Float64List(nFft);
    final Float64List power = Float64List(nFreq);
    double maxLogVal = -1e30;
    const double ln10Inv = 1.0 / 2.302585092994046;

    for (int t = 0; t < activeFrames; t++) {
      final int start = t * hopLength;
      double energy = 0.0;
      for (int n = 0; n < nFft; n++) {
        final int idx = start + n;
        final double s = idx < padded.length ? padded[idx] : 0.0;
        final double w = s * window[n];
        windowed[n] = w;
        energy += w * w;
      }
      if (energy == 0.0) {
        for (int m = 0; m < nMels; m++) {
          mel[m * nbFrames + t] = -10.0; // log10(1e-10)
        }
        if (-10.0 > maxLogVal) {
          maxLogVal = -10.0;
        }
        continue;
      }
      for (int k = 0; k < nFreq; k++) {
        final int row = k * nFft;
        double re = 0.0;
        double im = 0.0;
        for (int n = 0; n < nFft; n++) {
          final double w = windowed[n];
          re += w * cosT[row + n];
          im -= w * sinT[row + n];
        }
        power[k] = re * re + im * im;
      }
      for (int m = 0; m < nMels; m++) {
        final int row = m * nFreq;
        double sum = 0.0;
        for (int k = 0; k < nFreq; k++) {
          sum += filters[row + k] * power[k];
        }
        final double lv = math.log(sum < 1e-10 ? 1e-10 : sum) * ln10Inv;
        mel[m * nbFrames + t] = lv;
        if (lv > maxLogVal) {
          maxLogVal = lv;
        }
      }
    }

    // Fill trailing zero-padded frames with log10(1e-10).
    for (int t = activeFrames; t < nbFrames; t++) {
      for (int m = 0; m < nMels; m++) {
        mel[m * nbFrames + t] = -10.0;
      }
    }
    if (-10.0 > maxLogVal && activeFrames < nbFrames) {
      maxLogVal = -10.0;
    }

    final double floorVal = maxLogVal - 8.0;
    for (int i = 0; i < mel.length; i++) {
      double v = mel[i];
      if (v < floorVal) {
        v = floorVal;
      }
      mel[i] = (v + 4.0) * 0.25;
    }
    return mel;
  }

  /// Standard GPT-2 / Whisper `bytes_to_unicode` inverse table.
  static Map<int, int> _unicodeToByte() {
    final Map<int, int>? cached = _cachedUnicodeToByte;
    if (cached != null) {
      return cached;
    }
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
    final Map<int, int> inverse = <int, int>{};
    for (int i = 0; i < 256; i++) {
      inverse[cs[i]] = bs[i];
    }
    _cachedUnicodeToByte = inverse;
    return inverse;
  }

  /// Decodes Whisper token IDs using GPT-2 byte-level BPE inverse mapping.
  @visibleForTesting
  static String decodeTokenIds(
    List<int> tokenIds,
    Map<int, String> idToToken,
  ) {
    final Map<int, int> unicodeToByte = _unicodeToByte();
    final List<int> bytes = <int>[];
    for (final int id in tokenIds) {
      if (id >= _eotToken) {
        continue;
      }
      final String? token = idToToken[id];
      if (token == null || token.isEmpty) {
        continue;
      }
      for (final int rune in token.runes) {
        final int? b = unicodeToByte[rune];
        if (b != null) {
          bytes.add(b);
        }
      }
    }
    return utf8.decode(bytes, allowMalformed: true).trim();
  }

  Future<Map<int, String>> _loadVocab(String vocabPath) async {
    if (_cachedVocabPath == vocabPath && _cachedIdToToken != null) {
      return _cachedIdToToken!;
    }
    final String raw = await File(vocabPath).readAsString();
    final Map<String, dynamic> decoded =
        jsonDecode(raw) as Map<String, dynamic>;
    final Map<int, String> idToToken = <int, String>{};
    for (final MapEntry<String, dynamic> entry in decoded.entries) {
      final Object? v = entry.value;
      if (v is num) {
        idToToken[v.toInt()] = entry.key;
      }
    }
    _cachedVocabPath = vocabPath;
    _cachedIdToToken = idToToken;
    return idToToken;
  }

  Future<void> _ensureModelReady() async {
    const String id = OnnxModelStore.asrWhisperTinyManifestId;
    if (OnnxModelStore.instance.isManifestDownloaded(id)) {
      return;
    }
    final bool extracted = await OnnxModelStore.instance.installBundledManifest(
      id,
      assetPrefix: 'assets/models/whisper-tiny-int8',
      loadAsset: rootBundle.load,
    );
    if (extracted) {
      return;
    }
    try {
      await OnnxModelStore.instance.downloadManifest(
        id,
        source: OnnxModelSource.modelScope,
      );
    } on Object catch (error) {
      log.warning(
        'Whisper-Tiny ModelScope download failed ($error), trying HuggingFace',
      );
      await OnnxModelStore.instance.downloadManifest(
        id,
        source: OnnxModelSource.huggingFace,
      );
    }
  }

  /// Transcribes [audioPath] into plain text using Whisper-Tiny INT8 ONNX.
  Future<({String text, String language, int elapsedMs})> transcribeFile(
    String audioPath, {
    bool autoDownload = true,
  }) => _queue.run(() async {
    if (!kEnableBundledAi) {
      if ((Platform.isMacOS || Platform.isIOS) && kEnableAppleSystemAi) {
        final Stopwatch sw = Stopwatch()..start();
        const MethodChannel channel = MethodChannel(
          'jhentai/native_audio_decoder',
        );
        final Map<dynamic, dynamic>? res = await channel
            .invokeMethod<Map<dynamic, dynamic>>(
              'transcribeSpeech',
              <String, dynamic>{'path': audioPath},
            )
            .timeout(const Duration(seconds: 35));
        sw.stop();
        final String text = res?['text']?.toString() ?? '';
        final String lang = res?['language']?.toString() ?? 'unknown';
        log.info(
          'Apple Speech on-device ASR done: lang=$lang chars=${text.length} '
          'elapsed=${sw.elapsedMilliseconds}ms',
        );
        return (text: text, language: lang, elapsedMs: sw.elapsedMilliseconds);
      }
      throw UnsupportedError('Lite edition does not bundle Whisper ASR');
    }
    final Stopwatch sw = Stopwatch()..start();
    const String id = OnnxModelStore.asrWhisperTinyManifestId;
    if (!OnnxModelStore.instance.isManifestDownloaded(id)) {
      if (!autoDownload) {
        throw StateError('尚未就绪 Whisper Tiny INT8 转写模型');
      }
      await _ensureModelReady();
    }
    final String? encoderPath = OnnxModelStore.instance.filePath(id, 'encoder');
    final String? decoderPath = OnnxModelStore.instance.filePath(id, 'decoder');
    final String? vocabPath = OnnxModelStore.instance.filePath(id, 'vocab');
    final String? fingerprint = OnnxModelStore.instance.fingerprintOf(id);
    if (encoderPath == null ||
        decoderPath == null ||
        vocabPath == null ||
        fingerprint == null) {
      throw StateError('Whisper Tiny INT8 模型文件不完整');
    }

    final Float32List pcm = await AudioPcmDecoder.decodeFileToPcm16k(audioPath);
    if (pcm.isEmpty) {
      return (text: '', language: 'unknown', elapsedMs: sw.elapsedMilliseconds);
    }

    final TransferableTypedData melTransfer = await compute(
      computeWhisperLogMelTransferable,
      TransferableTypedData.fromList(<TypedData>[pcm]),
    );
    final Float32List mel = melTransfer.materialize().asFloat32List();
    final Map<int, String> idToToken = await _loadVocab(vocabPath);

    final ort.OrtSession? encoderSession = await OnnxRuntime.instance.session(
      encoderPath,
      modelFingerprint: '$fingerprint#enc',
      providers: const <ort.OrtProvider>[ort.OrtProvider.CPU],
    );
    final ort.OrtSession? decoderSession = await OnnxRuntime.instance.session(
      decoderPath,
      modelFingerprint: '$fingerprint#dec',
      providers: const <ort.OrtProvider>[ort.OrtProvider.CPU],
    );
    if (encoderSession == null || decoderSession == null) {
      throw StateError('Whisper Tiny INT8 ONNX 会话初始化失败');
    }

    final ort.OrtValue melTensor = await ort.OrtValue.fromList(mel, <int>[
      1,
      nMels,
      nbFrames,
    ]);
    ort.OrtValue? hiddenState;
    try {
      final Map<String, ort.OrtValue> encOut = await OnnxRuntime.instance.run(
        encoderSession,
        <String, ort.OrtValue>{encoderSession.inputNames.first: melTensor},
      );
      hiddenState = encOut[encoderSession.outputNames.first];
      for (final MapEntry<String, ort.OrtValue> e in encOut.entries) {
        if (!identical(e.value, hiddenState)) {
          await e.value.dispose();
        }
      }
      if (hiddenState == null) {
        throw StateError('Whisper encoder produced no hidden states');
      }

      // Step 0: detect spoken language from the first logits vector.
      final int langId = await _detectLanguage(decoderSession, hiddenState);
      final String langCode = _commonLangCodes[langId] ?? 'auto';

      final List<int> tokens = <int>[
        _sotToken,
        langId,
        _transcribeToken,
        _noTimestampsToken,
      ];
      final List<int> generated = <int>[];
      const int maxNewTokens = 160;
      for (int step = 0; step < maxNewTokens; step++) {
        final int nextId = await _greedyStep(
          decoderSession,
          hiddenState,
          tokens,
          suppressBlank: step == 0,
        );
        if (nextId == _eotToken) {
          break;
        }
        tokens.add(nextId);
        generated.add(nextId);
        if (_isRepeating(generated)) {
          break;
        }
      }

      final String text = decodeTokenIds(generated, idToToken);
      sw.stop();
      log.info(
        'Whisper-Tiny ASR done: lang=$langCode tokens=${generated.length} '
        'chars=${text.length} elapsed=${sw.elapsedMilliseconds}ms',
      );
      return (text: text, language: langCode, elapsedMs: sw.elapsedMilliseconds);
    } finally {
      await melTensor.dispose();
      await hiddenState?.dispose();
    }
  });

  Future<int> _detectLanguage(
    ort.OrtSession decoderSession,
    ort.OrtValue hiddenState,
  ) async {
    final ort.OrtValue idsTensor = await ort.OrtValue.fromList(
      Int64List.fromList(<int>[_sotToken]),
      <int>[1, 1],
    );
    Map<String, ort.OrtValue>? outputs;
    try {
      outputs = await OnnxRuntime.instance.run(
        decoderSession,
        <String, ort.OrtValue>{
          'input_ids': idsTensor,
          'encoder_hidden_states': hiddenState,
        },
      );
      final ort.OrtValue logits = outputs['logits'] ?? outputs.values.first;
      final List<dynamic> flat = await logits.asFlattenedList();
      int bestId = 50260; // fallback: zh
      double bestScore = -1e30;
      for (int id = _langStart; id <= _langEnd && id < flat.length; id++) {
        final double score = (flat[id] as num).toDouble();
        if (score > bestScore) {
          bestScore = score;
          bestId = id;
        }
      }
      return bestId;
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue v in outputs.values) {
          await v.dispose();
        }
      }
      await idsTensor.dispose();
    }
  }

  Future<int> _greedyStep(
    ort.OrtSession decoderSession,
    ort.OrtValue hiddenState,
    List<int> tokens, {
    required bool suppressBlank,
  }) async {
    final ort.OrtValue idsTensor = await ort.OrtValue.fromList(
      Int64List.fromList(tokens),
      <int>[1, tokens.length],
    );
    Map<String, ort.OrtValue>? outputs;
    try {
      outputs = await OnnxRuntime.instance.run(
        decoderSession,
        <String, ort.OrtValue>{
          'input_ids': idsTensor,
          'encoder_hidden_states': hiddenState,
        },
      );
      final ort.OrtValue logits = outputs['logits'] ?? outputs.values.first;
      final List<dynamic> flat = await logits.asFlattenedList();
      final int vocab =
          logits.shape.isNotEmpty ? logits.shape.last : vocabSize;
      final int baseOffset = (tokens.length - 1) * vocab;
      final int limit = math.min(_eotToken + 1, vocab);
      int bestId = _eotToken;
      double bestScore = -1e30;
      for (int id = 0; id < limit; id++) {
        if (suppressBlank && (id == 220 || id == _eotToken)) {
          continue;
        }
        final double score = (flat[baseOffset + id] as num).toDouble();
        if (score > bestScore) {
          bestScore = score;
          bestId = id;
        }
      }
      return bestId;
    } finally {
      if (outputs != null) {
        for (final ort.OrtValue v in outputs.values) {
          await v.dispose();
        }
      }
      await idsTensor.dispose();
    }
  }

  static bool _isRepeating(List<int> tokens) {
    final int n = tokens.length;
    if (n >= 6) {
      final int last = tokens[n - 1];
      bool allSame = true;
      for (int i = n - 6; i < n; i++) {
        if (tokens[i] != last) {
          allSame = false;
          break;
        }
      }
      if (allSame) {
        return true;
      }
    }
    if (n >= 12) {
      bool rep4 = true;
      for (int i = 0; i < 4; i++) {
        if (tokens[n - 4 + i] != tokens[n - 8 + i] ||
            tokens[n - 4 + i] != tokens[n - 12 + i]) {
          rep4 = false;
          break;
        }
      }
      if (rep4) {
        return true;
      }
    }
    return false;
  }
}

/// Top-level helper for [compute] so no instance state (`this` / Futures) is
/// captured in the isolate closure.
Float32List computeWhisperLogMel(Float32List pcm16k) =>
    OnnxWhisperAsrService.computeLogMelSpectrogram(pcm16k);

/// Zero-copy [TransferableTypedData] wrapper around [computeWhisperLogMel] to
/// avoid duplicating PCM and log-Mel buffers across the isolate boundary.
TransferableTypedData computeWhisperLogMelTransferable(
  TransferableTypedData pcmTransfer,
) {
  final ByteBuffer buffer = pcmTransfer.materialize();
  final Float32List mel = OnnxWhisperAsrService.computeLogMelSpectrogram(
    buffer.asFloat32List(),
  );
  return TransferableTypedData.fromList(<TypedData>[mel]);
}

OnnxWhisperAsrService onnxWhisperAsrService = OnnxWhisperAsrService();
