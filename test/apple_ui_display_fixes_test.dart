import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

void main() {
  setUpAll(() async {
    await LiquidGlassWidgets.initialize();
  });

  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
    preferenceSetting.hideBottomBar.value = false;
    styleSetting.actualLayout = LayoutMode.mobileV2;
  });

  testWidgets('EHAppleIconButton renders selectedIcon when isSelected is true in Apple mode', (tester) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        child: MaterialApp(
          home: Scaffold(
            body: EHAppleIconButton(
              icon: const Icon(Icons.sort),
              selectedIcon: const Icon(Icons.save),
              isSelected: true,
              onPressed: () {},
            ),
          ),
        ),
      ),
    );

    expect(find.byIcon(Icons.save), findsOneWidget);
    expect(find.byIcon(Icons.sort), findsNothing);
  });

  testWidgets('EHCodexStyleDropdown handles wrapped children, shows checkmark, and caps menuMaxHeight', (tester) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(360, 640);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        child: MaterialApp(
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: EHCodexStyleDropdown<int>(
                value: 1,
                isExpanded: true,
                menuMaxHeight: 160,
                onChanged: (_) {},
                items: List<DropdownMenuItem<int>>.generate(
                  12,
                  (int i) => DropdownMenuItem<int>(
                    value: i,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 2),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          const Icon(Icons.label, size: 14),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'Very long option label number $i',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);

    await tester.tap(find.byType(EHCodexStyleDropdown<int>));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byIcon(CupertinoIcons.check_mark), findsOneWidget);
    final EHGlassMenu menu = tester.widget<EHGlassMenu>(find.byType(EHGlassMenu));
    expect(menu.menuHeight, 160);
    expect(menu.menuWidth, lessThanOrEqualTo(320));
  });

  testWidgets('UIConfig reader active colors stay visible on dark reader bar in Apple light & dark modes', (tester) async {
    ThemeConfig.appleVisualStyleEnabled = true;

    for (final Brightness brightness in <Brightness>[Brightness.light, Brightness.dark]) {
      late Color activeColor;
      late Color pillBg;
      late Color pillFg;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeConfig.theme(Colors.blue, brightness),
          home: Builder(
            builder: (BuildContext context) {
              activeColor = UIConfig.readPageActiveButtonColor(context);
              pillBg = UIConfig.readPageBottomCurrentImageHighlightBackgroundColor(context);
              pillFg = UIConfig.readPageBottomCurrentImageHighlightForegroundColor(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(activeColor, isNot(Colors.black));
      expect(activeColor, isNot(Colors.white));
      expect(pillBg, isNot(pillFg));
    }
  });

  testWidgets('EHGlassBottomBarScope scopes liquidGlassNavBarRaise to pages with a floating bar', (tester) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    styleSetting.actualLayout = LayoutMode.mobileV2;

    late double raiseOutside;
    late double raiseInside;
    await tester.pumpWidget(
      MaterialApp(
        home: Column(
          children: <Widget>[
            Builder(
              builder: (BuildContext context) {
                raiseOutside = UIConfig.liquidGlassNavBarRaise(context);
                return const SizedBox();
              },
            ),
            EHGlassBottomBarScope(
              hasFloatingBottomBar: true,
              child: Builder(
                builder: (BuildContext context) {
                  raiseInside = UIConfig.liquidGlassNavBarRaise(context);
                  return const SizedBox();
                },
              ),
            ),
          ],
        ),
      ),
    );

    expect(raiseOutside, 0);
    expect(raiseInside, greaterThanOrEqualTo(UIConfig.liquidGlassNavBarHeight + 20));
  });
}
