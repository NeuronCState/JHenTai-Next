import 'dart:async';

import '../setting/fish_audio_setting.dart';

/// Callback used by the optional Tier 2 host LLM director to annotate comic
/// dialogue with Fish Audio S2-Pro inline `[tag]` markers and a 1-sentence
/// English style instruction.
typedef FishAudioLlmProsodyAnnotator =
    Future<({String annotatedText, String? instruct})?> Function(
      String text, {
      required FishAudioEmotionStyle emotionStyle,
      required String customInstruct,
    });

class AdaptiveProsodyPlan {
  final String annotatedText;
  final String? instruct;
  final double effectiveTemperature;
  final bool usedLlm;

  const AdaptiveProsodyPlan({
    required this.annotatedText,
    required this.instruct,
    required this.effectiveTemperature,
    this.usedLlm = false,
  });
}

/// Builds adaptive tone / prosody plans for Fish Audio S2-Pro (and Drama 3).
///
/// S2-Pro natively supports free-form inline `[tag]` emotion/paralinguistic
/// markers (e.g. `[excited]`, `[shocked]`, `[whisper]`, `[laughing]`, `[sigh]`,
/// `[angry]`, `[sad]`, `[pause]`, `[softly]`, `[inhale]`, `[chuckle]`) and
/// system-level `Style instruction: <instruct>` via `mlx_audio.server`.
class FishAudioAdaptiveProsody {
  FishAudioAdaptiveProsody._();

  static final RegExp _existingTagPattern = RegExp(r'\[[a-zA-Z][a-zA-Z0-9\s,_-]{1,40}\]');
  static final RegExp _thinkTagPattern = RegExp(
    r'<think>[\s\S]*?</think>|<thinking>[\s\S]*?</thinking>',
    caseSensitive: false,
  );
  static final RegExp _wordCharsPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);

  static final RegExp _shockPattern = RegExp(
    r'(！？|\?!|！！|!!|什么|不会吧|怎么可能|真的吗|まさか|なに|嘘だろ|信じられない|\bwhat\b|\bno way\b|\breally\?\!)',
    caseSensitive: false,
  );
  static final RegExp _whisperPattern = RegExp(
    r'(小声|悄悄|别说话|嘘|こっそり|内緒|シーッ|\bwhisper\b|\bshh+\b|\bquietly\b)',
    caseSensitive: false,
  );
  static final RegExp _laughPattern = RegExp(
    r'(哈哈|呵呵|嘿嘿|噗|嘻嘻|偷笑|ふふ|あはは|くすっ|笑|\bhaha\b|\bhehe\b|\blol\b)',
    caseSensitive: false,
  );
  static final RegExp _sighPattern = RegExp(
    r'(唉|哎|叹气|真累|好热|受不了|はぁ|ふぅ|疲れた|ため息|\bsigh\b|\bphew\b)',
    caseSensitive: false,
  );
  static final RegExp _angryPattern = RegExp(
    r'(混蛋|滚|闭嘴|可恶|去死|白痴|笨蛋|烦死|くそ|うるさい|黙れ|バカ|この野郎|\bshut up\b|\bidiot\b|\bdamn\b|\bbastard\b)',
    caseSensitive: false,
  );
  static final RegExp _sadPattern = RegExp(
    r'(呜|哭|对不起|难过|抱歉|伤心|好痛|别走|ごめん|悲しい|泣く|寂しい|\bsorry\b|\bplease don.t\b|\bcry\b)',
    caseSensitive: false,
  );
  static final RegExp _breathPattern = RegExp(
    r'(哈啊|唔|嗯[…\.]{1,}|啊哈|あっ|んっ|はっ|\baah\b|\bmm+\b|\buh+\b)',
    caseSensitive: false,
  );
  static final RegExp _hesitationPattern = RegExp(r'(……|\.{3,}|…)');
  static final RegExp _excitedPattern = RegExp(r'(！|!)');

  static Future<AdaptiveProsodyPlan> build({
    required String text,
    required FishAudioToneMode toneMode,
    required FishAudioEmotionStyle emotionStyle,
    String customInstruct = '',
    required double baseTemperature,
    bool isS2Pro = true,
    FishAudioLlmProsodyAnnotator? llmAnnotator,
    Duration llmTimeout = const Duration(seconds: 4),
  }) async {
    final String trimmedCustom = customInstruct.trim();
    if (toneMode == FishAudioToneMode.off ||
        emotionStyle == FishAudioEmotionStyle.off) {
      return AdaptiveProsodyPlan(
        annotatedText: text,
        instruct: trimmedCustom.isEmpty ? null : trimmedCustom,
        effectiveTemperature: baseTemperature,
      );
    }

    if (llmAnnotator != null) {
      try {
        final ({String annotatedText, String? instruct})? llmResult =
            await llmAnnotator(
              text,
              emotionStyle: emotionStyle,
              customInstruct: trimmedCustom,
            ).timeout(llmTimeout);
        if (llmResult != null &&
            _isValidLlmAnnotation(text, llmResult.annotatedText)) {
          final String cleanedAnnotated = llmResult.annotatedText
              .replaceAll(_thinkTagPattern, '')
              .trim();
          final String mergedInstruct = _mergeInstruct(
            llmResult.instruct?.trim().isNotEmpty == true
                ? llmResult.instruct!.trim()
                : _defaultInstruct(emotionStyle, isS2Pro: isS2Pro),
            trimmedCustom,
          );
          final double tempBoost =
              emotionStyle == FishAudioEmotionStyle.dramatic ? 0.12 : 0.05;
          return AdaptiveProsodyPlan(
            annotatedText: cleanedAnnotated,
            instruct: mergedInstruct,
            effectiveTemperature: _clampAdaptiveTemperature(
              baseTemperature + tempBoost,
            ),
            usedLlm: true,
          );
        }
      } on Object {
        // Silent fallback to zero-latency heuristic analysis.
      }
    }

    return buildHeuristic(
      text: text,
      emotionStyle: emotionStyle,
      customInstruct: trimmedCustom,
      baseTemperature: baseTemperature,
      isS2Pro: isS2Pro,
    );
  }

  static AdaptiveProsodyPlan buildHeuristic({
    required String text,
    required FishAudioEmotionStyle emotionStyle,
    String customInstruct = '',
    required double baseTemperature,
    bool isS2Pro = true,
  }) {
    final String trimmedCustom = customInstruct.trim();
    if (emotionStyle == FishAudioEmotionStyle.off) {
      return AdaptiveProsodyPlan(
        annotatedText: text,
        instruct: trimmedCustom.isEmpty ? null : trimmedCustom,
        effectiveTemperature: baseTemperature,
      );
    }

    final bool dramatic = emotionStyle == FishAudioEmotionStyle.dramatic;
    final List<String> lines = text.split('\n');
    final List<String> outLines = <String>[];
    bool anyExpressive = false;

    for (final String rawLine in lines) {
      final String line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      if (_existingTagPattern.hasMatch(line)) {
        anyExpressive = true;
        outLines.add(line);
        continue;
      }
      final List<String> tags = _detectTagsForLine(line, dramatic: dramatic);
      if (tags.isNotEmpty) {
        anyExpressive = true;
        outLines.add('${tags.join(' ')} $line');
      } else {
        outLines.add(line);
      }
    }

    final double boostedTemp =
        anyExpressive
            ? _clampAdaptiveTemperature(
              baseTemperature + (dramatic ? 0.12 : 0.05),
            )
            : baseTemperature;

    final String instruct = _mergeInstruct(
      _defaultInstruct(emotionStyle, isS2Pro: isS2Pro),
      trimmedCustom,
    );

    return AdaptiveProsodyPlan(
      annotatedText: outLines.isEmpty ? text : outLines.join('\n'),
      instruct: instruct,
      effectiveTemperature: boostedTemp,
    );
  }

  static List<String> _detectTagsForLine(
    String line, {
    required bool dramatic,
  }) {
    final List<String> tags = <String>[];
    void addTag(String tag) {
      if (!tags.contains(tag)) {
        tags.add(tag);
      }
    }

    if (_whisperPattern.hasMatch(line)) {
      addTag('[whisper]');
    } else if (_angryPattern.hasMatch(line)) {
      addTag('[angry]');
      if (dramatic && _excitedPattern.hasMatch(line)) {
        addTag('[screaming]');
      }
    } else if (_shockPattern.hasMatch(line)) {
      addTag('[shocked]');
    } else if (_laughPattern.hasMatch(line)) {
      addTag(dramatic ? '[laughing]' : '[chuckle]');
    } else if (_sighPattern.hasMatch(line)) {
      addTag('[sigh]');
    } else if (_sadPattern.hasMatch(line)) {
      addTag('[sad]');
    } else if (_breathPattern.hasMatch(line)) {
      addTag('[inhale]');
      if (dramatic) {
        addTag('[softly]');
      }
    } else if (dramatic && _excitedPattern.hasMatch(line)) {
      addTag('[excited]');
    }

    if (_hesitationPattern.hasMatch(line)) {
      if (tags.isEmpty) {
        if (dramatic) {
          addTag('[pause]');
          addTag('[softly]');
        } else {
          addTag('[softly]');
        }
      } else if (dramatic) {
        addTag('[pause]');
      }
    }

    if (!dramatic && tags.length > 1) {
      return <String>[tags.first];
    }
    return tags;
  }

  static String _defaultInstruct(
    FishAudioEmotionStyle style, {
    required bool isS2Pro,
  }) {
    if (style == FishAudioEmotionStyle.dramatic) {
      return isS2Pro
          ? 'Dramatic, vivid anime/manga voice acting with strong emotional shifts, natural breaths, and expressive pacing.'
          : 'Dramatic expressive manga dialogue performance with dynamic emotion and pacing.';
    }
    return isS2Pro
        ? 'Natural expressive manga dialogue delivery matching the emotion and pacing of each line.'
        : 'Natural conversational manga dialogue delivery matching each line.';
  }

  static String _mergeInstruct(String base, String custom) {
    if (custom.isEmpty) {
      return base;
    }
    return '$custom. $base';
  }

  static double _clampAdaptiveTemperature(double value) =>
      value.clamp(0.35, 1.05).toDouble();

  static bool _isValidLlmAnnotation(String original, String annotated) {
    if (annotated.trim().isEmpty) {
      return false;
    }
    final String stripped = annotated
        .replaceAll(_thinkTagPattern, '')
        .replaceAll(_existingTagPattern, '');
    final String origCore =
        _wordCharsPattern
            .allMatches(original)
            .map((RegExpMatch m) => m.group(0)!)
            .join()
            .toLowerCase();
    final String annCore =
        _wordCharsPattern
            .allMatches(stripped)
            .map((RegExpMatch m) => m.group(0)!)
            .join()
            .toLowerCase();
    if (origCore.isEmpty) {
      return false;
    }
    if (origCore == annCore) {
      return true;
    }
    final int minLen = (origCore.length * 0.85).floor();
    final int maxLen = (origCore.length * 1.15).ceil();
    if (annCore.length < minLen || annCore.length > maxLen) {
      return false;
    }
    // Check basic overlap ratio so hallucinated/corrupted rewrites fall back.
    int matched = 0;
    int cursor = 0;
    for (int i = 0; i < origCore.length && cursor < annCore.length; i++) {
      final int found = annCore.indexOf(origCore[i], cursor);
      if (found >= 0 && found - cursor <= 4) {
        matched++;
        cursor = found + 1;
      }
    }
    return matched >= (origCore.length * 0.8).floor();
  }
}
