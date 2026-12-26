import 'dart:convert';
import 'dart:io';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/search_history_service.dart';
import 'package:jhentai/src/setting/download_setting.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/setting/mouse_setting.dart';
import 'package:jhentai/src/setting/performance_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/site_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

LanApplicationSettingsService lanApplicationSettingsService =
    LanApplicationSettingsService();

class _LanSettingBinding {
  final ConfigEnum key;
  final String Function() export;
  final void Function(String) apply;
  final Set<String> omittedFields;
  final Future<void> Function()? afterImport;

  const _LanSettingBinding({
    required this.key,
    required this.export,
    required this.apply,
    this.omittedFields = const <String>{},
    this.afterImport,
  });
}

class LanApplicationSettingsService {
  static const Set<String> _secretFields = <String>{
    'apikey',
    'api_key',
    'translationapikey',
    'translatorapikey',
    'translator_api_key',
    'proxypassword',
    'proxy_password',
    'applockpassword',
    'app_lock_password',
    'encryptedpassword',
  };

  final LocalConfigService _localConfigService;

  LanApplicationSettingsService({LocalConfigService? configService})
    : _localConfigService = configService ?? localConfigService;

  List<_LanSettingBinding> get _bindings => <_LanSettingBinding>[
    _LanSettingBinding(
      key: ConfigEnum.EHSetting,
      export: ehSetting.toConfigString,
      apply: ehSetting.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.mouseSetting,
      export: mouseSetting.toConfigString,
      apply: mouseSetting.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.downloadSetting,
      export: downloadSetting.toConfigString,
      apply: downloadSetting.applyBeanConfig,
      omittedFields: <String>{
        'downloadPath',
        'singleImageSavePath',
        'tempDownloadPath',
        'extraGalleryScanPath',
      },
    ),
    _LanSettingBinding(
      key: ConfigEnum.performanceSetting,
      export: performanceSetting.toConfigString,
      apply: performanceSetting.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.preferenceSetting,
      export: preferenceSetting.toConfigString,
      apply: preferenceSetting.applyBeanConfig,
      afterImport: _applyPreferenceSideEffects,
    ),
    _LanSettingBinding(
      key: ConfigEnum.readSetting,
      export: readSetting.toConfigString,
      apply: readSetting.applyBeanConfig,
      omittedFields: <String>{
        'thirdPartyViewerPath',
        'useThirdPartyViewer',
        'enablePageTurnByVolumeKeys',
        'notchOptimization',
      },
    ),
    _LanSettingBinding(
      key: ConfigEnum.siteSetting,
      export: siteSetting.toConfigString,
      apply: siteSetting.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.styleSetting,
      export: styleSetting.toConfigString,
      apply: styleSetting.applyBeanConfig,
      omittedFields: <String>{
        'layout',
        'portraitLayout',
        'landscapeLayout',
        'layoutFollowOrientation',
        'appleVisualStyle',
        'crossAxisCountInWaterFallFlow',
        'crossAxisCountInGridDownloadPageForGroup',
        'crossAxisCountInGridDownloadPageForGallery',
        'crossAxisCountInDetailPage',
      },
      afterImport: _applyStyleSideEffects,
    ),
    _LanSettingBinding(
      key: ConfigEnum.keyboardShortcutSetting,
      export: keyboardShortcutSetting.toConfigString,
      apply: keyboardShortcutSetting.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.imageTranslationSetting,
      export: imageTranslationSetting.toConfigString,
      apply: imageTranslationSetting.applyBeanConfig,
      omittedFields: <String>{
        'translatorEndpoint',
        'translatorApiKey',
        'localLlamaServerPath',
        // Forced by what the Lite edition ships, not chosen by the user.
        if (isLiteEdition) ..._liteImageTranslationFields,
      },
    ),
    _LanSettingBinding(
      key: ConfigEnum.quickSearch,
      export: quickSearchService.toConfigString,
      apply: quickSearchService.applyBeanConfig,
    ),
    _LanSettingBinding(
      key: ConfigEnum.searchHistory,
      export: searchHistoryService.toConfigString,
      apply: (String raw) {
        searchHistoryService.applyBeanConfig(raw);
      },
    ),
  ];

  static const Set<String> _liteImageTranslationFields = <String>{
    'ocrEngine',
    'translatorEngine',
    'appleLiveTextUseThirdPartyApi',
    'enableBubbleDetection',
    'imageProcessingDisplayMode',
    'contextBatchSize',
  };

  static const String blockRulesConfigKey = 'blockRules';

  Future<LanApplicationSettingsPayload> exportSettings({
    required String sourceDeviceId,
    required DateTime generatedAt,
  }) async {
    final Map<String, String> configs = <String, String>{};
    for (final _LanSettingBinding binding in _bindings) {
      String? value = await _localConfigService.read(configKey: binding.key);
      if (value == null) {
        try {
          value = binding.export();
        } on Object {
          // Skip uninitialized setting singletons without a stored row.
          continue;
        }
      }
      configs[binding.key.key] = _sanitize(value, binding.omittedFields);
    }
    try {
      final List<LocalBlockRule> rules =
          await localBlockRuleService.getBlockRules();
      if (rules.isNotEmpty) {
        configs[blockRulesConfigKey] = jsonEncode(
          rules.map((LocalBlockRule r) => r.toJson()).toList(),
        );
      }
    } on Object {
      // Skip block rules in isolated unit tests without an open DB.
    }
    return LanApplicationSettingsPayload(
      sourceDeviceId: sourceDeviceId,
      generatedAt: generatedAt,
      configs: configs,
    );
  }

  Future<int> importSettings(LanApplicationSettingsPayload payload) async {
    final Map<String, _LanSettingBinding> bindings =
        <String, _LanSettingBinding>{
          for (final _LanSettingBinding binding in _bindings)
            binding.key.key: binding,
        };
    int imported = 0;
    for (final MapEntry<String, String> entry in payload.configs.entries) {
      if (entry.key == blockRulesConfigKey) {
        try {
          final dynamic decoded = jsonDecode(entry.value);
          if (decoded is List) {
            final List<LocalBlockRule> incomingRules = decoded
                .whereType<Map>()
                .map(
                  (Map raw) => LocalBlockRule.fromJson(
                    Map<String, dynamic>.from(raw),
                  )..id = null,
                )
                .where((LocalBlockRule r) => r.groupId != null)
                .toList();
            for (final MapEntry<String, List<LocalBlockRule>> group
                in incomingRules
                    .groupListsBy((LocalBlockRule r) => r.groupId!)
                    .entries) {
              if (!await localBlockRuleService.existsGroup(group.key)) {
                await localBlockRuleService.replaceBlockRulesByGroup(
                  group.key,
                  group.value,
                );
              }
            }
            imported++;
          }
        } catch (e, stack) {
          log.error('Apply imported blockRules failed', e, stack);
        }
        continue;
      }
      final _LanSettingBinding? binding = bindings[entry.key];
      if (binding == null) {
        continue;
      }
      final String sanitizedIncoming = _sanitize(
        entry.value,
        binding.omittedFields,
      );
      final String mergedValue = await _mergeWithExisting(
        binding: binding,
        incomingJson: sanitizedIncoming,
      );
      try {
        binding.apply(mergedValue);
      } catch (e, stack) {
        log.error('Apply imported setting ${binding.key.key} failed', e, stack);
        continue;
      }
      await _localConfigService.write(
        configKey: binding.key,
        value: mergedValue,
      );
      await binding.afterImport?.call();
      imported++;
    }
    return imported;
  }

  Future<String> _mergeWithExisting({
    required _LanSettingBinding binding,
    required String incomingJson,
  }) async {
    final dynamic incomingDecoded = jsonDecode(incomingJson);
    if (incomingDecoded is! Map) {
      return incomingJson;
    }
    final String? existingRaw = await _localConfigService.read(
      configKey: binding.key,
    );
    final Map<String, dynamic> merged = <String, dynamic>{};
    if (existingRaw != null) {
      try {
        final dynamic existingDecoded = jsonDecode(existingRaw);
        if (existingDecoded is Map) {
          merged.addAll(Map<String, dynamic>.from(existingDecoded));
        }
      } on FormatException {
        // Ignore corrupted local JSON and rebuild from current in-memory state.
      }
    } else {
      try {
        final dynamic fallbackDecoded = jsonDecode(binding.export());
        if (fallbackDecoded is Map) {
          merged.addAll(Map<String, dynamic>.from(fallbackDecoded));
        }
      } on Object {
        // Ignore if bean has not finished initialization in isolated tests.
      }
    }

    final Map<String, dynamic> incoming = Map<String, dynamic>.from(
      incomingDecoded,
    );
    if (binding.key == ConfigEnum.imageTranslationSetting &&
        !Platform.isIOS &&
        !Platform.isMacOS) {
      if (incoming['ocrEngine'] == ImageOcrEngine.appleLiveText.name) {
        incoming.remove('ocrEngine');
      }
      if (incoming['translatorEngine'] ==
          ImageTranslationEngine.appleOnDevice.name) {
        incoming.remove('translatorEngine');
        incoming.remove('appleLiveTextUseThirdPartyApi');
      }
    }
    for (final MapEntry<String, dynamic> entry in incoming.entries) {
      if (binding.omittedFields.contains(entry.key) ||
          _secretFields.contains(entry.key.toLowerCase())) {
        continue;
      }
      merged[entry.key] = entry.value;
    }
    return jsonEncode(merged);
  }

  Future<void> _applyPreferenceSideEffects() async {
    try {
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        await Get.updateLocale(preferenceSetting.locale.value);
      }
    } on Object {
      // Ignore in headless unit tests without a mounted GetMaterialApp.
    }
  }

  Future<void> _applyStyleSideEffects() async {
    try {
      if (Get.context != null && !nativeBridgeService.isNativeMode) {
        styleSetting.actualLayout = styleSetting.resolveActualLayout(
          styleSetting.preferredLayout,
        );
        Get.rootController.theme = ThemeConfig.theme(
          styleSetting.lightThemeColor.value,
          Brightness.light,
        );
        Get.rootController.darkTheme = ThemeConfig.theme(
          styleSetting.darkThemeColor.value,
          Brightness.dark,
        );
        await Get.forceAppUpdate();
      }
    } on Object {
      // Ignore in headless unit tests without a mounted GetMaterialApp.
    }
  }

  String _sanitize(String value, Set<String> omittedFields) {
    final dynamic decoded = jsonDecode(value);
    if (decoded is! Map) {
      return value;
    }
    final Map<String, dynamic> sanitized = _stripSecrets(
      Map<String, dynamic>.from(decoded),
      omittedFields: omittedFields,
    );
    return jsonEncode(sanitized);
  }

  Map<String, dynamic> _stripSecrets(
    Map<String, dynamic> source, {
    Set<String> omittedFields = const <String>{},
  }) {
    final Map<String, dynamic> result = <String, dynamic>{};
    for (final MapEntry<String, dynamic> entry in source.entries) {
      if (omittedFields.contains(entry.key) ||
          _secretFields.contains(entry.key.toLowerCase())) {
        continue;
      }
      result[entry.key] = _stripSecretValue(entry.value);
    }
    return result;
  }

  dynamic _stripSecretValue(dynamic value) {
    if (value is Map) {
      final Map<String, dynamic> nested = <String, dynamic>{};
      for (final MapEntry<Object?, Object?> entry in value.entries) {
        if (entry.key is! String) {
          continue;
        }
        final String key = entry.key as String;
        if (_secretFields.contains(key.toLowerCase())) {
          continue;
        }
        nested[key] = _stripSecretValue(entry.value);
      }
      return nested;
    }
    if (value is List) {
      return value.map(_stripSecretValue).toList();
    }
    return value;
  }
}
