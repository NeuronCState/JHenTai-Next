import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/jh_layout.dart';
import 'package:jhentai/src/pages/gallery/dashboard/dashboard_page_logic.dart';
import 'package:jhentai/src/pages/layout/mobile_v2/mobile_layout_page_v2_logic.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_apple_content_shift_drawer.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_context_menu.dart';
import 'package:jhentai/src/widget/icon_text_button.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

void main() {
  setUpAll(() async {
    await LiquidGlassWidgets.initialize();
  });

  setUp(() {
    ThemeConfig.appleVisualStyleEnabled = true;
    styleSetting.actualLayout = LayoutMode.mobileV2;
  });

  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
    Get.reset();
  });

  Future<void> pump(WidgetTester tester, Widget child) {
    return tester.pumpWidget(
      LiquidGlassWidgets.wrap(
        child: GetMaterialApp(home: Scaffold(body: child)),
      ),
    );
  }

  testWidgets('a context menu action keeps the dialog it opens', (tester) async {
    await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showEHContextMenu(
            context,
            actions: [
              EHContextMenuAction(
                text: 'change group',
                onTap: () => Get.dialog(const AlertDialog(content: Text('group dialog'))),
              ),
            ],
          ),
          child: const Text('menu'),
        ),
      ),
    );

    await tester.tap(find.text('menu'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('change group'));
    await tester.pumpAndSettle();

    expect(find.text('group dialog'), findsOneWidget);
    expect(find.text('change group'), findsNothing);
  });

  group('content-shift drawer', () {
    late GlobalKey<EHAppleContentShiftDrawerState> key;
    late int contentTaps;

    Future<void> pumpDrawer(
      WidgetTester tester, {
      GlobalKey<EHAppleContentShiftDrawerState>? drawerKey,
      bool gestureEnabled = true,
      double edgeDragWidth = double.infinity,
    }) {
      key = drawerKey ?? GlobalKey();
      contentTaps = 0;
      return pump(
        tester,
        EHAppleContentShiftDrawer(
          key: key,
          gestureEnabled: gestureEnabled,
          edgeDragWidth: edgeDragWidth,
          panel: const SizedBox.expand(),
          content: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => contentTaps++,
            child: const SizedBox.expand(),
          ),
        ),
      );
    }

    Future<void> slowDrag(WidgetTester tester, Offset start, double dx) async {
      await tester.timedDragFrom(start, Offset(dx, 0), const Duration(seconds: 2));
      await tester.pumpAndSettle();
    }

    testWidgets('settles closed after a short slow drag', (tester) async {
      await pumpDrawer(tester);
      await slowDrag(tester, const Offset(50, 300), 100);
      expect(key.currentState!.isOpen, isFalse);
    });

    testWidgets('settles fully open after a long slow drag', (tester) async {
      await pumpDrawer(tester);
      await slowDrag(tester, const Offset(50, 300), 220);
      expect(key.currentState!.isOpen, isTrue);
      expect(tester.getTopLeft(find.byType(AbsorbPointer).last).dx, 278);
    });

    testWidgets('a tap on the shifted page only closes the drawer', (tester) async {
      await pumpDrawer(tester);
      key.currentState!.open();
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(600, 300));
      await tester.pumpAndSettle();
      expect(key.currentState!.isOpen, isFalse);
      expect(contentTaps, 0);

      await tester.tapAt(const Offset(600, 300));
      await tester.pump();
      expect(contentTaps, 1);
    });

    testWidgets('honours the gesture switch and the edge width', (tester) async {
      await pumpDrawer(tester, gestureEnabled: false);
      await slowDrag(tester, const Offset(50, 300), 220);
      expect(key.currentState!.isOpen, isFalse);

      await pumpDrawer(tester, edgeDragWidth: 100);
      await slowDrag(tester, const Offset(300, 300), 220);
      expect(key.currentState!.isOpen, isFalse);
      await slowDrag(tester, const Offset(50, 300), 220);
      expect(key.currentState!.isOpen, isTrue);
    });

    testWidgets('system back closes it before the app may exit', (tester) async {
      final MobileLayoutPageV2Logic logic = MobileLayoutPageV2Logic();
      await pumpDrawer(tester, drawerKey: logic.state.appleDrawerKey);
      key.currentState!.open();
      await tester.pumpAndSettle();

      expect(logic.closeTransientLayer(), isTrue);
      await tester.pumpAndSettle();
      expect(key.currentState!.isOpen, isFalse);
      expect(logic.closeTransientLayer(), isFalse);
    });
  });

  test('system back closes the quick-search overlay once', () {
    final DashboardPageLogic logic = DashboardPageLogic();
    expect(logic.closeSearchOverlay(), isFalse);
    logic.state.searchVisible.value = true;
    expect(logic.closeSearchOverlay(), isTrue);
    expect(logic.state.searchVisible.value, isFalse);
  });

  testWidgets('text field tap and suffix icon tap are separate', (tester) async {
    int fieldTaps = 0;
    int iconTaps = 0;
    await pump(
      tester,
      EHAppleTextField(
        onTap: () => fieldTaps++,
        decoration: InputDecoration(
          prefixIcon: const Icon(Icons.search),
          suffixIcon: GestureDetector(
            onTap: () => iconTaps++,
            child: const Icon(Icons.cancel),
          ),
        ),
      ),
    );
    expect(find.byIcon(Icons.search), findsOneWidget);

    await tester.tap(find.byIcon(Icons.cancel));
    await tester.pump(const Duration(seconds: 1));
    expect((fieldTaps, iconTaps), (0, 1));

    await tester.tap(find.byType(CupertinoTextField));
    await tester.pump(const Duration(seconds: 1));
    expect((fieldTaps, iconTaps), (1, 1));
  });

  testWidgets('text field shows error and suffix text without losing input', (tester) async {
    Widget field(String? error) => EHAppleTextField(
          decoration: InputDecoration(suffixText: 'ms', errorText: error),
        );
    await pump(tester, field(null));
    await tester.enterText(find.byType(CupertinoTextField), '42');
    await pump(tester, field('invalid'));
    await tester.pump();

    expect(find.text('ms'), findsOneWidget);
    expect(find.text('invalid'), findsOneWidget);
    expect(find.text('42'), findsOneWidget);
  });

  testWidgets('switch tile hints are not clamped to one line', (tester) async {
    await pump(
      tester,
      EHAppleSwitchListTile(
        title: const Text('title'),
        subtitle: const Text('hint'),
        value: true,
        onChanged: (_) {},
      ),
    );
    for (final String text in ['title', 'hint']) {
      expect(DefaultTextStyle.of(tester.element(find.text(text))).maxLines, isNull);
    }
  });

  testWidgets('the label of an IconTextButton is tappable', (tester) async {
    int taps = 0;
    await pump(
      tester,
      Center(
        child: IconTextButton(
          width: 200,
          height: 120,
          icon: const Icon(Icons.download),
          text: const Text('download'),
          onPressed: () => taps++,
        ),
      ),
    );
    await tester.tap(find.text('download'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    await tester.tap(find.byIcon(Icons.download));
    await tester.pumpAndSettle();
    expect(taps, 2);
  });

  testWidgets('the floating bar clears 3-button navigation', (tester) async {
    Future<double> marginFor(double inset) async {
      late double margin;
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(padding: EdgeInsets.only(bottom: inset)),
          child: Builder(
            builder: (context) {
              margin = UIConfig.liquidGlassNavBarBottomMargin(context);
              return const SizedBox();
            },
          ),
        ),
      );
      return margin;
    }

    expect(await marginFor(0), 8);
    expect(await marginFor(24), 8);
    // Plus the bar's own 20dp padding, the capsule starts above the 48dp area.
    expect(await marginFor(48) + 20, greaterThan(48));
  });

  testWidgets('low-emphasis text does not use the separator colour', (tester) async {
    for (final Brightness brightness in Brightness.values) {
      final ThemeData theme = ThemeConfig.theme(Colors.blue, brightness);
      late Color color;
      await tester.pumpWidget(
        Theme(
          data: theme,
          child: Builder(
            builder: (context) {
              color = UIConfig.galleryCardTextColor(context);
              return const SizedBox();
            },
          ),
        ),
      );
      expect(color, theme.colorScheme.onSurfaceVariant);
    }
  });
}
