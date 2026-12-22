import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';

void main() {
  test('FishAudioSetting defaults are safe for empty config', () {
    final FishAudioSetting setting = FishAudioSetting();
    setting.applyBeanConfig('{}');

    expect(setting.enableVoiceFloatingBall.value, isFalse);
    expect(setting.autoSpeakOnPageTurn.value, isFalse);
    expect(setting.pageTurnDebounceMs.value, 300);
    expect(setting.prefetchNextPage.value, isTrue);
    expect(setting.interruptOnPageTurn.value, isTrue);
    expect(setting.speechSpeed.value, 1.0);
    expect(setting.speechVolume.value, 1.0);
    expect(setting.textSource.value, FishAudioTextSource.translatedFirst);
    expect(setting.skipOnomatopoeia.value, isTrue);
    expect(setting.enableAudioCache.value, isTrue);
    expect(setting.referenceAudioPath.value, isNull);
    expect(setting.referenceAudioText.value, '');
    expect(setting.enableMultiSpeaker.value, isTrue);
    expect(setting.emotionStyle.value, FishAudioEmotionStyle.natural);
    expect(setting.enableStreaming.value, isTrue);
    expect(setting.temperature.value, 0.7);
    expect(setting.topP.value, 0.8);
    expect(setting.repetitionPenalty.value, 1.1);
    expect(setting.seed.value, isNull);
  });

  test('FishAudioSetting round-trips and clamps numeric bounds', () {
    final FishAudioSetting setting = FishAudioSetting();
    setting.applyBeanConfig(
      jsonEncode(<String, dynamic>{
        'enableVoiceFloatingBall': true,
        'autoSpeakOnPageTurn': true,
        'pageTurnDebounceMs': 99999,
        'prefetchNextPage': false,
        'interruptOnPageTurn': false,
        'speechSpeed': 5.0,
        'speechVolume': -1.0,
        'textSource': 'vlmScript',
        'skipOnomatopoeia': false,
        'enableAudioCache': false,
        'referenceAudioPath': '/tmp/ref.wav',
        'referenceAudioText': 'hello world',
        'enableMultiSpeaker': false,
        'emotionStyle': 'dramatic',
        'enableStreaming': false,
        'temperature': 9.0,
        'topP': 0.0,
        'repetitionPenalty': 10.0,
        'seed': 42,
        'downloadThreads': 100,
      }),
    );

    final FishAudioSetting restored = FishAudioSetting();
    restored.applyBeanConfig(setting.toConfigString());

    expect(restored.enableVoiceFloatingBall.value, isTrue);
    expect(restored.autoSpeakOnPageTurn.value, isTrue);
    expect(restored.pageTurnDebounceMs.value, FishAudioSetting.maxDebounceMs);
    expect(restored.prefetchNextPage.value, isFalse);
    expect(restored.interruptOnPageTurn.value, isFalse);
    expect(restored.speechSpeed.value, FishAudioSetting.maxSpeed);
    expect(restored.speechVolume.value, FishAudioSetting.minVolume);
    expect(restored.textSource.value, FishAudioTextSource.vlmScript);
    expect(restored.skipOnomatopoeia.value, isFalse);
    expect(restored.enableAudioCache.value, isFalse);
    expect(restored.referenceAudioPath.value, '/tmp/ref.wav');
    expect(restored.referenceAudioText.value, 'hello world');
    expect(restored.enableMultiSpeaker.value, isFalse);
    expect(restored.emotionStyle.value, FishAudioEmotionStyle.dramatic);
    expect(restored.enableStreaming.value, isFalse);
    expect(restored.temperature.value, FishAudioSetting.maxTemperature);
    expect(restored.topP.value, FishAudioSetting.minTopP);
    expect(
      restored.repetitionPenalty.value,
      FishAudioSetting.maxRepetitionPenalty,
    );
    expect(restored.seed.value, 42);
    expect(restored.downloadThreads.value, FishAudioSetting.maxDownloadThreads);
  });

  test('unknown enum values migrate cleanly', () {
    final FishAudioSetting setting = FishAudioSetting();
    setting.applyBeanConfig(
      jsonEncode(<String, dynamic>{
        'textSource': 'futureSource',
        'emotionStyle': 'futureEmotion',
      }),
    );

    expect(setting.textSource.value, FishAudioTextSource.translatedFirst);
    expect(setting.emotionStyle.value, FishAudioEmotionStyle.natural);
  });
}
