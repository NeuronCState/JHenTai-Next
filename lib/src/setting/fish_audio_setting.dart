import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:path/path.dart' as p;

import '../service/jh_service.dart';
import '../service/log.dart';
import '../service/path_service.dart';

/// Text source fed to Fish Audio 3 / 2 for reading a comic page aloud.
enum FishAudioTextSource {
  /// Prefer translated text when available, falling back to OCR source text.
  translatedFirst,

  /// Always read the original OCR text (e.g. Japanese / English manga).
  ocrOriginal,

  /// Use VLM-generated script with speaker tags and stage directions (Drama 3).
  vlmScript,
}

/// Director-instruction / emotion style preset (expressiveness intensity).
enum FishAudioEmotionStyle { off, natural, dramatic }

/// Adaptive tone / prosody mode for Fish Audio S2-Pro & Drama 3.
enum FishAudioToneMode { off, adaptive }

/// Persistent settings for Fish Audio 3 (Drama 3) & 2 (S2-Pro) voice inference.
FishAudioSetting fishAudioSetting = FishAudioSetting();

class FishAudioSetting
    with JHLifeCircleBeanWithConfigStorage
    implements JHLifeCircleBean {
  static const String defaultEndpointUrl = 'http://127.0.0.1:8080';
  static const int minDownloadThreads = 1;
  static const int maxDownloadThreads = 16;
  static const int defaultDownloadThreads = 6;

  static const int minDebounceMs = 0;
  static const int maxDebounceMs = 3000;
  static const int defaultDebounceMs = 300;

  static const double minSpeed = 0.5;
  static const double maxSpeed = 2.0;
  static const double defaultSpeed = 1.0;

  static const double minVolume = 0.0;
  static const double maxVolume = 1.0;
  static const double defaultVolume = 1.0;

  static const double minTemperature = 0.0;
  static const double maxTemperature = 2.0;
  static const double defaultTemperature = 0.7;

  static const double minTopP = 0.1;
  static const double maxTopP = 1.0;
  static const double defaultTopP = 0.8;

  static const double minRepetitionPenalty = 0.8;
  static const double maxRepetitionPenalty = 2.0;
  static const double defaultRepetitionPenalty = 1.1;

  // Model & download configuration
  final RxBool enabled = false.obs;
  final RxnString selectedModelId = RxnString();
  final RxString endpointUrl = defaultEndpointUrl.obs;
  final RxBool preferDomesticMirror = true.obs;
  final RxBool bypassProxyForMirror = true.obs;
  final RxInt downloadThreads = defaultDownloadThreads.obs;
  final RxBool autoConfigureOnDownload = true.obs;

  // Reader floating ball & playback behavior
  final RxBool enableVoiceFloatingBall = false.obs;
  final RxBool autoSpeakOnPageTurn = false.obs;
  final RxInt pageTurnDebounceMs = defaultDebounceMs.obs;
  final RxBool prefetchNextPage = true.obs;
  final RxBool interruptOnPageTurn = true.obs;
  final RxDouble speechSpeed = defaultSpeed.obs;
  final RxDouble speechVolume = defaultVolume.obs;

  // Text source & audio cache
  final Rx<FishAudioTextSource> textSource =
      FishAudioTextSource.translatedFirst.obs;
  final RxBool skipOnomatopoeia = true.obs;
  final RxBool enableAudioCache = true.obs;

  // Voice cloning & Drama 3 performance
  final RxnString referenceAudioPath = RxnString();
  final RxBool referenceAudioMissing = false.obs;
  final RxString referenceAudioText = ''.obs;
  final RxBool enableMultiSpeaker = true.obs;
  final Rx<FishAudioEmotionStyle> emotionStyle =
      FishAudioEmotionStyle.natural.obs;
  final Rx<FishAudioToneMode> toneMode = FishAudioToneMode.adaptive.obs;
  final RxString customToneInstruct = ''.obs;
  final RxBool enableStreaming = true.obs;

  // Advanced sampling parameters
  final RxDouble temperature = defaultTemperature.obs;
  final RxDouble topP = defaultTopP.obs;
  final RxDouble repetitionPenalty = defaultRepetitionPenalty.obs;
  final RxnInt seed = RxnInt();

  @override
  ConfigEnum get configEnum => ConfigEnum.fishAudioSetting;

  static int clampThreads(int value) =>
      value.clamp(minDownloadThreads, maxDownloadThreads);

  static int clampDebounceMs(int value) =>
      value.clamp(minDebounceMs, maxDebounceMs);

  static double clampSpeed(double value) => value.clamp(minSpeed, maxSpeed);

  static double clampVolume(double value) => value.clamp(minVolume, maxVolume);

  static double clampTemperature(double value) =>
      value.clamp(minTemperature, maxTemperature);

  static double clampTopP(double value) => value.clamp(minTopP, maxTopP);

  static double clampRepetitionPenalty(double value) =>
      value.clamp(minRepetitionPenalty, maxRepetitionPenalty);

  @override
  void applyBeanConfig(String configString) {
    final Map<String, dynamic> config =
        jsonDecode(configString) as Map<String, dynamic>;
    enabled.value = config['enabled'] as bool? ?? false;
    final Object? rawModelId = config['selectedModelId'];
    selectedModelId.value =
        rawModelId is String && rawModelId.isNotEmpty ? rawModelId : null;
    final Object? rawEndpoint = config['endpointUrl'];
    endpointUrl.value =
        rawEndpoint is String && rawEndpoint.trim().isNotEmpty
            ? rawEndpoint.trim()
            : defaultEndpointUrl;
    preferDomesticMirror.value = config['preferDomesticMirror'] as bool? ?? true;
    bypassProxyForMirror.value = config['bypassProxyForMirror'] as bool? ?? true;
    final int rawThreads =
        (config['downloadThreads'] as num?)?.toInt() ?? defaultDownloadThreads;
    downloadThreads.value = clampThreads(rawThreads);
    autoConfigureOnDownload.value =
        config['autoConfigureOnDownload'] as bool? ?? true;

    enableVoiceFloatingBall.value =
        config['enableVoiceFloatingBall'] as bool? ?? false;
    autoSpeakOnPageTurn.value = config['autoSpeakOnPageTurn'] as bool? ?? false;
    final int rawDebounce =
        (config['pageTurnDebounceMs'] as num?)?.toInt() ?? defaultDebounceMs;
    pageTurnDebounceMs.value = clampDebounceMs(rawDebounce);
    prefetchNextPage.value = config['prefetchNextPage'] as bool? ?? true;
    interruptOnPageTurn.value = config['interruptOnPageTurn'] as bool? ?? true;
    final double rawSpeed =
        (config['speechSpeed'] as num?)?.toDouble() ?? defaultSpeed;
    speechSpeed.value = clampSpeed(rawSpeed);
    final double rawVolume =
        (config['speechVolume'] as num?)?.toDouble() ?? defaultVolume;
    speechVolume.value = clampVolume(rawVolume);

    final Object? rawTextSource = config['textSource'];
    textSource.value = FishAudioTextSource.values.firstWhere(
      (FishAudioTextSource v) => v.name == rawTextSource,
      orElse: () => FishAudioTextSource.translatedFirst,
    );
    skipOnomatopoeia.value = config['skipOnomatopoeia'] as bool? ?? true;
    enableAudioCache.value = config['enableAudioCache'] as bool? ?? true;

    final Object? rawRefPath = config['referenceAudioPath'];
    referenceAudioPath.value =
        rawRefPath is String && rawRefPath.trim().isNotEmpty
            ? rawRefPath.trim()
            : null;
    referenceAudioText.value = config['referenceAudioText']?.toString() ?? '';
    enableMultiSpeaker.value = config['enableMultiSpeaker'] as bool? ?? true;
    final Object? rawEmotion = config['emotionStyle'];
    emotionStyle.value = FishAudioEmotionStyle.values.firstWhere(
      (FishAudioEmotionStyle v) => v.name == rawEmotion,
      orElse: () => FishAudioEmotionStyle.natural,
    );
    final Object? rawToneMode = config['toneMode'];
    toneMode.value = FishAudioToneMode.values.firstWhere(
      (FishAudioToneMode v) => v.name == rawToneMode,
      orElse: () => FishAudioToneMode.adaptive,
    );
    customToneInstruct.value = config['customToneInstruct']?.toString() ?? '';
    enableStreaming.value = config['enableStreaming'] as bool? ?? true;

    final double rawTemp =
        (config['temperature'] as num?)?.toDouble() ?? defaultTemperature;
    temperature.value = clampTemperature(rawTemp);
    final double rawTopP =
        (config['topP'] as num?)?.toDouble() ?? defaultTopP;
    topP.value = clampTopP(rawTopP);
    final double rawRep =
        (config['repetitionPenalty'] as num?)?.toDouble() ??
        defaultRepetitionPenalty;
    repetitionPenalty.value = clampRepetitionPenalty(rawRep);
    seed.value = (config['seed'] as num?)?.toInt();
  }

  @override
  String toConfigString() => jsonEncode(<String, dynamic>{
    'enabled': enabled.value,
    'selectedModelId': selectedModelId.value,
    'endpointUrl': endpointUrl.value,
    'preferDomesticMirror': preferDomesticMirror.value,
    'bypassProxyForMirror': bypassProxyForMirror.value,
    'downloadThreads': downloadThreads.value,
    'autoConfigureOnDownload': autoConfigureOnDownload.value,
    'enableVoiceFloatingBall': enableVoiceFloatingBall.value,
    'autoSpeakOnPageTurn': autoSpeakOnPageTurn.value,
    'pageTurnDebounceMs': pageTurnDebounceMs.value,
    'prefetchNextPage': prefetchNextPage.value,
    'interruptOnPageTurn': interruptOnPageTurn.value,
    'speechSpeed': speechSpeed.value,
    'speechVolume': speechVolume.value,
    'textSource': textSource.value.name,
    'skipOnomatopoeia': skipOnomatopoeia.value,
    'enableAudioCache': enableAudioCache.value,
    'referenceAudioPath': referenceAudioPath.value,
    'referenceAudioText': referenceAudioText.value,
    'enableMultiSpeaker': enableMultiSpeaker.value,
    'emotionStyle': emotionStyle.value.name,
    'toneMode': toneMode.value.name,
    'customToneInstruct': customToneInstruct.value,
    'enableStreaming': enableStreaming.value,
    'temperature': temperature.value,
    'topP': topP.value,
    'repetitionPenalty': repetitionPenalty.value,
    'seed': seed.value,
  });

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> saveEnabled(bool value) async {
    log.debug('saveFishAudioEnabled:$value');
    enabled.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSelectedModelId(String? value) async {
    log.debug('saveFishAudioSelectedModelId:$value');
    selectedModelId.value =
        value == null || value.trim().isEmpty ? null : value.trim();
    await saveBeanConfig();
  }

  Future<void> saveEndpointUrl(String value) async {
    final String normalized =
        value.trim().isEmpty ? defaultEndpointUrl : value.trim();
    log.debug('saveFishAudioEndpointUrl:$normalized');
    endpointUrl.value = normalized;
    await saveBeanConfig();
  }

  Future<void> savePreferDomesticMirror(bool value) async {
    log.debug('saveFishAudioPreferDomesticMirror:$value');
    preferDomesticMirror.value = value;
    await saveBeanConfig();
  }

  Future<void> saveBypassProxyForMirror(bool value) async {
    log.debug('saveFishAudioBypassProxyForMirror:$value');
    bypassProxyForMirror.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDownloadThreads(int value) async {
    final int clamped = clampThreads(value);
    log.debug('saveFishAudioDownloadThreads:$clamped');
    downloadThreads.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveAutoConfigureOnDownload(bool value) async {
    log.debug('saveFishAudioAutoConfigureOnDownload:$value');
    autoConfigureOnDownload.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableVoiceFloatingBall(bool value) async {
    log.debug('saveFishAudioEnableVoiceFloatingBall:$value');
    enableVoiceFloatingBall.value = value;
    await saveBeanConfig();
  }

  Future<void> saveAutoSpeakOnPageTurn(bool value) async {
    log.debug('saveFishAudioAutoSpeakOnPageTurn:$value');
    autoSpeakOnPageTurn.value = value;
    await saveBeanConfig();
  }

  Future<void> savePageTurnDebounceMs(int value) async {
    final int clamped = clampDebounceMs(value);
    log.debug('saveFishAudioPageTurnDebounceMs:$clamped');
    pageTurnDebounceMs.value = clamped;
    await saveBeanConfig();
  }

  Future<void> savePrefetchNextPage(bool value) async {
    log.debug('saveFishAudioPrefetchNextPage:$value');
    prefetchNextPage.value = value;
    await saveBeanConfig();
  }

  Future<void> saveInterruptOnPageTurn(bool value) async {
    log.debug('saveFishAudioInterruptOnPageTurn:$value');
    interruptOnPageTurn.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSpeechSpeed(double value) async {
    final double clamped = clampSpeed(value);
    log.debug('saveFishAudioSpeechSpeed:$clamped');
    speechSpeed.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveSpeechVolume(double value) async {
    final double clamped = clampVolume(value);
    log.debug('saveFishAudioSpeechVolume:$clamped');
    speechVolume.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveTextSource(FishAudioTextSource value) async {
    log.debug('saveFishAudioTextSource:${value.name}');
    textSource.value = value;
    await saveBeanConfig();
  }

  Future<void> saveSkipOnomatopoeia(bool value) async {
    log.debug('saveFishAudioSkipOnomatopoeia:$value');
    skipOnomatopoeia.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableAudioCache(bool value) async {
    log.debug('saveFishAudioEnableAudioCache:$value');
    enableAudioCache.value = value;
    await saveBeanConfig();
  }

  Future<void> saveReferenceAudioPath(String? value) async {
    log.debug('saveFishAudioReferenceAudioPath:$value');
    referenceAudioPath.value =
        value == null || value.trim().isEmpty ? null : value.trim();
    if (referenceAudioPath.value == null) {
      referenceAudioMissing.value = false;
    }
    await saveBeanConfig();
  }

  /// Resolves [raw] (or [referenceAudioPath]) across iOS container relocations.
  /// Relative paths are resolved under `JHTData/`. Legacy absolute paths whose
  /// container UUID changed are recovered from `voice_refs/` or
  /// `FishAudioModel/reference_audio/` by basename.
  String? resolveReferenceAudioPath([String? raw]) {
    final String value = (raw ?? referenceAudioPath.value ?? '').trim();
    if (value.isEmpty) {
      return null;
    }
    if (!p.isAbsolute(value)) {
      try {
        final String candidate = p.join(pathService.jhDataDir.path, value);
        if (File(candidate).existsSync()) {
          return candidate;
        }
        final String? docPath = pathService.appDocDir?.path;
        if (docPath != null) {
          final String docCandidate = p.join(docPath, value);
          if (File(docCandidate).existsSync()) {
            return docCandidate;
          }
        }
        return candidate;
      } on Object {
        return value;
      }
    }
    if (File(value).existsSync()) {
      return value;
    }
    try {
      final String base = p.basename(value);
      for (final String fallback in <String>[
        p.join(pathService.jhDataDir.path, 'voice_refs', base),
        p.join(pathService.jhFishAudioModelDir.path, 'reference_audio', base),
        p.join(pathService.tempDir.path, 'voice_refs', base),
      ]) {
        if (File(fallback).existsSync()) {
          return fallback;
        }
      }
    } on Object {
      // PathService may not be initialized in isolated unit tests.
    }
    return value;
  }

  Future<void> saveReferenceAudioText(String value) async {
    log.debug('saveFishAudioReferenceAudioText:${value.length}');
    referenceAudioText.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableMultiSpeaker(bool value) async {
    log.debug('saveFishAudioEnableMultiSpeaker:$value');
    enableMultiSpeaker.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEmotionStyle(FishAudioEmotionStyle value) async {
    log.debug('saveFishAudioEmotionStyle:${value.name}');
    emotionStyle.value = value;
    await saveBeanConfig();
  }

  Future<void> saveToneMode(FishAudioToneMode value) async {
    log.debug('saveFishAudioToneMode:${value.name}');
    toneMode.value = value;
    await saveBeanConfig();
  }

  Future<void> saveCustomToneInstruct(String value) async {
    log.debug('saveFishAudioCustomToneInstruct:${value.length}');
    customToneInstruct.value = value.trim();
    await saveBeanConfig();
  }

  Future<void> saveEnableStreaming(bool value) async {
    log.debug('saveFishAudioEnableStreaming:$value');
    enableStreaming.value = value;
    await saveBeanConfig();
  }

  Future<void> saveTemperature(double value) async {
    final double clamped = clampTemperature(value);
    log.debug('saveFishAudioTemperature:$clamped');
    temperature.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveTopP(double value) async {
    final double clamped = clampTopP(value);
    log.debug('saveFishAudioTopP:$clamped');
    topP.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveRepetitionPenalty(double value) async {
    final double clamped = clampRepetitionPenalty(value);
    log.debug('saveFishAudioRepetitionPenalty:$clamped');
    repetitionPenalty.value = clamped;
    await saveBeanConfig();
  }

  Future<void> saveSeed(int? value) async {
    log.debug('saveFishAudioSeed:$value');
    seed.value = value;
    await saveBeanConfig();
  }
}
