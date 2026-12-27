import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/system_proxy_monitor.dart';
import 'package:jhentai/src/pages/setting/network/proxy/image_routes_card.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';

void main() {
  setUpAll(() {
    ehRequest.systemProxyMonitor = SystemProxyMonitor(onRouteChanged: () {});
  });
  testWidgets('ImageRoutesCard renders 8 concurrency segments in Apple style without assertion', (WidgetTester tester) async {
    final bool prevApple = styleSetting.appleVisualStyle.value;
    final int prevConcurrency = networkSetting.routeConcurrency.value;
    styleSetting.appleVisualStyle.value = true;
    networkSetting.routeConcurrency.value = 8;
    addTearDown(() {
      styleSetting.appleVisualStyle.value = prevApple;
      networkSetting.routeConcurrency.value = prevConcurrency;
    });

    await tester.pumpWidget(
      const GetMaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImageRoutesCard(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    for (int i = 1; i <= NetworkSetting.maxRouteConcurrency; i++) {
      expect(find.text('$i'), findsOneWidget);
    }
  });

  testWidgets('ImageRoutesCard renders 8 concurrency segments in Material style', (WidgetTester tester) async {
    final bool prevApple = styleSetting.appleVisualStyle.value;
    final int prevConcurrency = networkSetting.routeConcurrency.value;
    styleSetting.appleVisualStyle.value = false;
    networkSetting.routeConcurrency.value = 4;
    addTearDown(() {
      styleSetting.appleVisualStyle.value = prevApple;
      networkSetting.routeConcurrency.value = prevConcurrency;
    });

    await tester.pumpWidget(
      const GetMaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: ImageRoutesCard(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    for (int i = 1; i <= NetworkSetting.maxRouteConcurrency; i++) {
      expect(find.text('$i'), findsOneWidget);
    }
  });
}
