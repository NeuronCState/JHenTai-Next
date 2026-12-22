import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/fish_audio_adaptive_prosody.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';

void main() {
  group('FishAudioAdaptiveProsody', () {
    test('off toneMode leaves text untouched and preserves custom instruct', () async {
      final AdaptiveProsodyPlan plan = await FishAudioAdaptiveProsody.build(
        text: '真的吗！？',
        toneMode: FishAudioToneMode.off,
        emotionStyle: FishAudioEmotionStyle.dramatic,
        customInstruct: 'Soft whisper',
        baseTemperature: 0.7,
      );

      expect(plan.annotatedText, '真的吗！？');
      expect(plan.instruct, 'Soft whisper');
      expect(plan.effectiveTemperature, 0.7);
      expect(plan.usedLlm, isFalse);
    });

    test('off emotionStyle leaves text untouched', () async {
      final AdaptiveProsodyPlan plan = await FishAudioAdaptiveProsody.build(
        text: '哈哈，太好了！',
        toneMode: FishAudioToneMode.adaptive,
        emotionStyle: FishAudioEmotionStyle.off,
        baseTemperature: 0.65,
      );

      expect(plan.annotatedText, '哈哈，太好了！');
      expect(plan.instruct, isNull);
      expect(plan.effectiveTemperature, 0.65);
    });

    test('natural vs dramatic heuristic tags Chinese, Japanese, and English lines', () {
      const String sample =
          '真的吗！？\n'
          '等等……\n'
          '哈哈哈真有趣\n'
          '小声点别说话\n'
          '混蛋！闭嘴！\n'
          '呜呜对不起\n'
          'まさか！？\n'
          'ふふ\n'
          'はぁ疲れた\n'
          'What?!\n'
          'haha nice';

      final AdaptiveProsodyPlan natural =
          FishAudioAdaptiveProsody.buildHeuristic(
            text: sample,
            emotionStyle: FishAudioEmotionStyle.natural,
            customInstruct: 'Calm narrator',
            baseTemperature: 0.7,
          );
      expect(natural.annotatedText, contains('[shocked] 真的吗！？'));
      expect(natural.annotatedText, contains('[softly] 等等……'));
      expect(natural.annotatedText, contains('[chuckle] 哈哈哈真有趣'));
      expect(natural.annotatedText, contains('[whisper] 小声点别说话'));
      expect(natural.annotatedText, contains('[angry] 混蛋！闭嘴！'));
      expect(natural.annotatedText, contains('[sad] 呜呜对不起'));
      expect(natural.annotatedText, contains('[shocked] まさか！？'));
      expect(natural.annotatedText, contains('[chuckle] ふふ'));
      expect(natural.annotatedText, contains('[sigh] はぁ疲れた'));
      expect(natural.annotatedText, contains('[shocked] What?!'));
      expect(natural.annotatedText, contains('[chuckle] haha nice'));
      expect(natural.instruct, startsWith('Calm narrator. '));
      expect(natural.effectiveTemperature, closeTo(0.75, 1e-6));

      final AdaptiveProsodyPlan dramatic =
          FishAudioAdaptiveProsody.buildHeuristic(
            text: sample,
            emotionStyle: FishAudioEmotionStyle.dramatic,
            baseTemperature: 0.7,
          );
      expect(dramatic.annotatedText, contains('[pause] [softly] 等等……'));
      expect(dramatic.annotatedText, contains('[laughing] 哈哈哈真有趣'));
      expect(dramatic.annotatedText, contains('[angry] [screaming] 混蛋！闭嘴！'));
      expect(dramatic.effectiveTemperature, closeTo(0.82, 1e-6));
    });

    test('preserves lines that already contain inline S2-Pro tags', () {
      final AdaptiveProsodyPlan plan = FishAudioAdaptiveProsody.buildHeuristic(
        text: '[whisper in small voice] 真的吗！？',
        emotionStyle: FishAudioEmotionStyle.dramatic,
        baseTemperature: 0.7,
      );

      expect(plan.annotatedText, '[whisper in small voice] 真的吗！？');
    });

    test('clamps adaptive temperature boost within safe bounds', () {
      final AdaptiveProsodyPlan high = FishAudioAdaptiveProsody.buildHeuristic(
        text: '真的吗！？',
        emotionStyle: FishAudioEmotionStyle.dramatic,
        baseTemperature: 1.2,
      );
      expect(high.effectiveTemperature, 1.05);

      final AdaptiveProsodyPlan low = FishAudioAdaptiveProsody.buildHeuristic(
        text: '真的吗！？',
        emotionStyle: FishAudioEmotionStyle.natural,
        baseTemperature: 0.1,
      );
      expect(low.effectiveTemperature, 0.35);
    });

    test('Tier 2 LLM annotator succeeds, strips think tags, and falls back cleanly', () async {
      final AdaptiveProsodyPlan okPlan = await FishAudioAdaptiveProsody.build(
        text: '太热了',
        toneMode: FishAudioToneMode.adaptive,
        emotionStyle: FishAudioEmotionStyle.natural,
        baseTemperature: 0.7,
        llmAnnotator: (text, {required emotionStyle, required customInstruct}) async {
          return (
            annotatedText: '<think>hot</think>[sigh] $text',
            instruct: 'Tired warm delivery.',
          );
        },
      );
      expect(okPlan.usedLlm, isTrue);
      expect(okPlan.annotatedText, '[sigh] 太热了');
      expect(okPlan.instruct, 'Tired warm delivery.');

      final AdaptiveProsodyPlan badPlan = await FishAudioAdaptiveProsody.build(
        text: '真的吗！？',
        toneMode: FishAudioToneMode.adaptive,
        emotionStyle: FishAudioEmotionStyle.natural,
        baseTemperature: 0.7,
        llmAnnotator: (text, {required emotionStyle, required customInstruct}) async {
          return (
            annotatedText: '[excited] completely unrelated hallucination text',
            instruct: 'Bad.',
          );
        },
      );
      expect(badPlan.usedLlm, isFalse);
      expect(badPlan.annotatedText, contains('[shocked] 真的吗！？'));

      final AdaptiveProsodyPlan timeoutPlan =
          await FishAudioAdaptiveProsody.build(
            text: '真的吗！？',
            toneMode: FishAudioToneMode.adaptive,
            emotionStyle: FishAudioEmotionStyle.natural,
            baseTemperature: 0.7,
            llmTimeout: const Duration(milliseconds: 20),
            llmAnnotator: (
              text, {
              required emotionStyle,
              required customInstruct,
            }) async {
              await Future<void>.delayed(const Duration(milliseconds: 200));
              return (annotatedText: '[laughing] $text', instruct: 'Slow.');
            },
          );
      expect(timeoutPlan.usedLlm, isFalse);
      expect(timeoutPlan.annotatedText, contains('[shocked] 真的吗！？'));
    });
  });
}
