import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/model/lan_application_settings.dart';
import 'package:jhentai/src/service/lan_application_settings_service.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

class _InMemoryLocalConfigService extends LocalConfigService {
  final Map<String, LocalConfig> _store = <String, LocalConfig>{};

  String _key(ConfigEnum configKey, String subConfigKey) =>
      '${configKey.key}::$subConfigKey';

  @override
  Future<int> write({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
    required String value,
    String? utime,
  }) async {
    _store[_key(configKey, subConfigKey)] = LocalConfig(
      configKey: configKey,
      subConfigKey: subConfigKey,
      value: value,
      utime: utime ?? DateTime.now().toUtc().toIso8601String(),
    );
    return 1;
  }

  @override
  Future<String?> read({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async {
    return _store[_key(configKey, subConfigKey)]?.value;
  }

  @override
  Future<List<LocalConfig>> readWithAllSubKeys({
    required ConfigEnum configKey,
  }) async {
    return _store.values
        .where((LocalConfig item) => item.configKey == configKey)
        .toList();
  }

  @override
  Future<bool> delete({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
  }) async {
    return _store.remove(_key(configKey, subConfigKey)) != null;
  }

  @override
  Future<void> batchWrite(List<LocalConfigCompanion> localConfigs) async {}
}

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-test-logs';
  });

  test('application settings payload round-trips safe config values', () {
    final LanApplicationSettingsPayload original =
        LanApplicationSettingsPayload(
          sourceDeviceId: 'device-a',
          generatedAt: DateTime.utc(2026, 8, 13),
          configs: const <String, String>{
            'styleSetting': '{"themeMode":"dark"}',
            'imageTranslationSetting': '{"targetLanguage":"zh-Hans"}',
          },
        );

    final LanApplicationSettingsPayload restored =
        LanApplicationSettingsPayload.fromJson(original.toJson());

    expect(restored.sourceDeviceId, original.sourceDeviceId);
    expect(restored.generatedAt, original.generatedAt);
    expect(restored.configs, original.configs);
  });

  test('application settings payload rejects sensitive fields', () {
    for (final String secretJson in <String>[
      '{"apiKey":"secret"}',
      '{"translatorApiKey":"secret"}',
      '{"translator_api_key":"secret"}',
      '{"encryptedPassword":"secret"}',
    ]) {
      final LanApplicationSettingsPayload payload =
          LanApplicationSettingsPayload(
            sourceDeviceId: 'device-a',
            generatedAt: DateTime.utc(2026, 8, 13),
            configs: <String, String>{
              'imageTranslationSetting': secretJson,
            },
          );

      expect(payload.toJson, throwsFormatException);
    }
  });

  test(
    'LanApplicationSettingsService strips secrets on export and preserves local omitted fields on import',
    () async {
      final _InMemoryLocalConfigService configService =
          _InMemoryLocalConfigService();
      await configService.write(
        configKey: ConfigEnum.imageTranslationSetting,
        value: jsonEncode(<String, dynamic>{
          'targetLanguage': 'English',
          'translatorApiKey': 'local-secret-key',
          'translatorEndpoint': 'https://local.example/v1',
          'localLlamaServerPath': '/opt/homebrew/bin/llama-server',
        }),
      );
      await configService.write(
        configKey: ConfigEnum.readSetting,
        value: jsonEncode(<String, dynamic>{
          'readDirection': ReadDirection.top2bottomList.index,
          'thirdPartyViewerPath': '/Applications/CustomViewer.app',
          'enablePageTurnByVolumeKeys': false,
        }),
      );

      final LanApplicationSettingsService service =
          LanApplicationSettingsService(configService: configService);

      final LanApplicationSettingsPayload exported = await service
          .exportSettings(
            sourceDeviceId: 'device-a',
            generatedAt: DateTime.utc(2026, 8, 13),
          );
      final Map<String, dynamic> exportedTranslation = Map<String, dynamic>.from(
        jsonDecode(
              exported.configs[ConfigEnum.imageTranslationSetting.key]!,
            )
            as Map,
      );
      expect(exportedTranslation['targetLanguage'], 'English');
      expect(exportedTranslation.containsKey('translatorApiKey'), isFalse);
      expect(exportedTranslation.containsKey('translatorEndpoint'), isFalse);
      expect(
        exportedTranslation.containsKey('localLlamaServerPath'),
        isFalse,
      );

      final LanApplicationSettingsPayload incoming =
          LanApplicationSettingsPayload(
            sourceDeviceId: 'device-b',
            generatedAt: DateTime.utc(2026, 8, 14),
            configs: <String, String>{
              ConfigEnum.imageTranslationSetting.key: jsonEncode(
                <String, dynamic>{
                  'targetLanguage': '简体中文',
                  if (!Platform.isIOS && !Platform.isMacOS)
                    'ocrEngine': 'apple_vision',
                  if (Platform.isIOS || Platform.isMacOS)
                    'ocrEngine': 'tesseract',
                },
              ),
              ConfigEnum.readSetting.key: jsonEncode(<String, dynamic>{
                'readDirection': ReadDirection.left2rightList.index,
              }),
            },
          );

      final int imported = await service.importSettings(incoming);
      expect(imported, 2);

      final String? storedTranslation = await configService.read(
        configKey: ConfigEnum.imageTranslationSetting,
      );
      final Map<String, dynamic> decodedTranslation = Map<String, dynamic>.from(
        jsonDecode(storedTranslation!) as Map,
      );
      expect(decodedTranslation['targetLanguage'], '简体中文');
      expect(decodedTranslation['translatorApiKey'], 'local-secret-key');
      expect(
        decodedTranslation['translatorEndpoint'],
        'https://local.example/v1',
      );
      expect(
        decodedTranslation['localLlamaServerPath'],
        '/opt/homebrew/bin/llama-server',
      );

      final String? storedRead = await configService.read(
        configKey: ConfigEnum.readSetting,
      );
      final Map<String, dynamic> decodedRead = Map<String, dynamic>.from(
        jsonDecode(storedRead!) as Map,
      );
      expect(
        decodedRead['readDirection'],
        ReadDirection.left2rightList.index,
      );
      expect(
        decodedRead['thirdPartyViewerPath'],
        '/Applications/CustomViewer.app',
      );
      expect(decodedRead['enablePageTurnByVolumeKeys'], isFalse);
      expect(imageTranslationSetting.targetLanguage.value, '简体中文');
      expect(readSetting.readDirection.value, ReadDirection.left2rightList);
    },
  );

  test(
    'StyleSetting, PreferenceSetting and ReadSetting tolerate out-of-range enum indices and preserve omitted fields',
    () {
      styleSetting.appleVisualStyle.value = true;
      styleSetting.crossAxisCountInWaterFallFlow.value = 5;
      styleSetting.layout.value = LayoutMode.tabletV2;
      styleSetting.applyBeanConfig(
        jsonEncode(<String, dynamic>{
          'themeMode': 99,
          'listMode': 99,
          'layout': 99,
          'portraitLayout': 99,
          'landscapeLayout': 99,
          'pageListMode': <String, int>{'/home': 99},
        }),
      );
      expect(styleSetting.appleVisualStyle.value, isTrue);
      expect(styleSetting.crossAxisCountInWaterFallFlow.value, 5);
      expect(styleSetting.layout.value, LayoutMode.tabletV2);

      preferenceSetting.applyBeanConfig(
        jsonEncode(<String, dynamic>{
          'defaultTab': 999,
          'hideScroll2TopButton': 999,
          'tagSearchConfig': 999,
          'defaultDownloadTab': 999,
        }),
      );

      readSetting.applyBeanConfig(
        jsonEncode(<String, dynamic>{
          'autoModeStyle': 999,
          'deviceDirection': 999,
          'readDirection': 999,
          'turnPageMode': 999,
          'failedImageRetryScope': 999,
          'portraitReadDirection': 999,
          'landscapeReadDirection': 999,
        }),
      );
    },
  );
}
