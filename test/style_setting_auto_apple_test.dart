import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/setting/style_setting.dart';

void main() {
  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
  });

  test('parseOsMajorVersion extracts leading major version', () {
    expect(StyleSetting.parseOsMajorVersion('Version 26.0 (Build 23A5260n)'), 26);
    expect(StyleSetting.parseOsMajorVersion('Version 27.3 (Build 24D70)'), 27);
    expect(StyleSetting.parseOsMajorVersion('Version 18.4 (Build 22E5222f)'), 18);
    expect(StyleSetting.parseOsMajorVersion('26.1.2'), 26);
    expect(StyleSetting.parseOsMajorVersion('unknown'), isNull);
  });

  test('shouldAutoEnableAppleVisualStyle only enables for native Apple OS 26+', () {
    expect(
      StyleSetting.shouldAutoEnableAppleVisualStyle(
        isWeb: false,
        isAppleOs: true,
        operatingSystemVersion: 'Version 26.0 (Build 23A5260n)',
      ),
      isTrue,
    );
    expect(
      StyleSetting.shouldAutoEnableAppleVisualStyle(
        isWeb: false,
        isAppleOs: true,
        operatingSystemVersion: 'Version 27.3 (Build 24D70)',
      ),
      isTrue,
    );
    expect(
      StyleSetting.shouldAutoEnableAppleVisualStyle(
        isWeb: false,
        isAppleOs: true,
        operatingSystemVersion: 'Version 25.9',
      ),
      isFalse,
    );
    expect(
      StyleSetting.shouldAutoEnableAppleVisualStyle(
        isWeb: false,
        isAppleOs: false,
        operatingSystemVersion: 'Version 26.0',
      ),
      isFalse,
    );
    expect(
      StyleSetting.shouldAutoEnableAppleVisualStyle(
        isWeb: true,
        isAppleOs: true,
        operatingSystemVersion: 'Version 26.0',
      ),
      isFalse,
    );
  });

  test('applyBeanConfig preserves explicit false over OS 26+ auto-enable', () {
    final StyleSetting setting = StyleSetting();
    setting.appleVisualStyle.value = true;
    ThemeConfig.appleVisualStyleEnabled = true;

    setting.applyBeanConfig('{"appleVisualStyle":false}');
    expect(setting.appleVisualStyle.value, isFalse);
    expect(ThemeConfig.appleVisualStyleEnabled, isFalse);
  });
}
