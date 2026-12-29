import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/setting/performance_setting.dart';

void main() {
  test('reader engine 2 and progressive pipeline default on; governor defaults off', () {
    final setting = PerformanceSetting();

    setting.applyBeanConfig('{"maxGalleryNum4Animation": 42}');

    expect(setting.enableReaderEngine2.value, isTrue);
    expect(setting.enablePerformanceGovernor.value, isFalse);
    expect(setting.enableProgressiveImagePipeline.value, isTrue);
  });

  test('experimental reader features round-trip through config JSON', () {
    final setting = PerformanceSetting();
    setting.enableReaderEngine2.value = false;
    setting.enablePerformanceGovernor.value = true;
    setting.enableProgressiveImagePipeline.value = false;

    final encoded =
        jsonDecode(setting.toConfigString()) as Map<String, dynamic>;
    expect(encoded['enableReaderEngine2'], isFalse);
    expect(encoded['enablePerformanceGovernor'], isTrue);
    expect(encoded['enableProgressiveImagePipeline'], isFalse);

    final restored = PerformanceSetting();
    restored.applyBeanConfig(setting.toConfigString());
    expect(restored.enableReaderEngine2.value, isFalse);
    expect(restored.enablePerformanceGovernor.value, isTrue);
    expect(restored.enableProgressiveImagePipeline.value, isFalse);
  });
}
