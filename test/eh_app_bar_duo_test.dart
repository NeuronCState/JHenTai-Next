import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_native_controls.dart';

void main() {
  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
  });

  Future<void> pumpSubPage(
    WidgetTester tester, {
    required bool isAppleStyle,
    required FakeViewPadding viewPadding,
    Widget? customLeading,
  }) async {
    ThemeConfig.appleVisualStyleEnabled = isAppleStyle;
    tester.view.viewPadding = viewPadding;
    addTearDown(tester.view.resetViewPadding);

    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (BuildContext context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => Scaffold(
                        appBar: EHAppBar(
                          leading: customLeading,
                          title: const Text('Settings'),
                        ),
                        body: const Text('DetailBody'),
                      ),
                    ),
                  );
                },
                child: const Text('Push'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Push'));
    await tester.pumpAndSettle();
  }

  testWidgets('moves implied back button to right on iPhone Duo in Apple style',
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
      (WidgetTester tester) async {
    await pumpSubPage(
      tester,
      isAppleStyle: true,
      viewPadding: const FakeViewPadding(left: 0, top: 0, right: 120, bottom: 0),
    );

    final AppBar appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.leading, isNull);
    expect(appBar.automaticallyImplyLeading, isFalse);

    final Finder backFinder = find.byKey(const ValueKey<String>('eh-appbar-back-button'));
    expect(backFinder, findsOneWidget);
    final Offset backCenter = tester.getCenter(backFinder);
    final Offset titleCenter = tester.getCenter(find.text('Settings'));
    expect(backCenter.dx, greaterThan(titleCenter.dx));

    await tester.tap(backFinder);
    await tester.pumpAndSettle();
    expect(find.text('Push'), findsOneWidget);
  });

  testWidgets('moves explicit BackButton and Cupertino back EHAppleIconButton to right on Duo',
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
      (WidgetTester tester) async {
    await pumpSubPage(
      tester,
      isAppleStyle: true,
      viewPadding: const FakeViewPadding(left: 120, top: 0, right: 0, bottom: 0),
      customLeading: EHAppleIconButton(
        key: const ValueKey<String>('custom-login-back'),
        icon: const Icon(CupertinoIcons.back),
        onPressed: () {},
      ),
    );

    final AppBar appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.leading, isNull);
    final Finder backFinder = find.byKey(const ValueKey<String>('custom-login-back'));
    expect(backFinder, findsOneWidget);
    expect(tester.getCenter(backFinder).dx, greaterThan(tester.getCenter(find.text('Settings')).dx));
  });

  testWidgets('keeps back button on left on standard portrait iPhone even in Apple style',
      variant: const TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS}),
      (WidgetTester tester) async {
    await pumpSubPage(
      tester,
      isAppleStyle: true,
      viewPadding: const FakeViewPadding(left: 0, top: 141, right: 0, bottom: 102),
    );

    final AppBar appBar = tester.widget<AppBar>(find.byType(AppBar));
    expect(appBar.automaticallyImplyLeading, isTrue);
    expect(find.byKey(const ValueKey<String>('eh-appbar-back-button')), findsNothing);
  });

  test('sfSymbolForIconData maps standard back/menu/action icons without colliding', () {
    expect(sfSymbolForIconData(CupertinoIcons.back), 'chevron.backward');
    expect(sfSymbolForIconData(Icons.arrow_back), 'chevron.backward');
    expect(sfSymbolForIconData(CupertinoIcons.bars), 'line.3.horizontal');
    expect(sfSymbolForIconData(Icons.settings), 'gearshape');
  });
}
