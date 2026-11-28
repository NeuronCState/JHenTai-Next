import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/widget/app_launch_splash.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

void main() {
  setUpAll(LiquidGlassWidgets.initialize);
  tearDown(Get.reset);

  testWidgets('splash shows the JHenTai-Next wordmark centered on an adaptive '
      'background', (WidgetTester tester) async {
    await tester.pumpWidget(const AppLaunchSplash());

    // The wordmark is present and centered in the window.
    final Finder wordmark = find.text('JHenTai-Next');
    expect(wordmark, findsOneWidget);
    expect(
      tester.getCenter(wordmark).dx,
      moreOrLessEquals(400, epsilon: 1),
    );
    expect(
      tester.getCenter(wordmark).dy,
      moreOrLessEquals(300, epsilon: 1),
    );

    // The host test surface reports light brightness, so the scaffold is
    // white and the wordmark black (inverted for the opposite theme).
    final BuildContext context = tester.element(wordmark);
    expect(
      Theme.of(context).scaffoldBackgroundColor,
      Colors.white,
    );
    final Text text = tester.widget<Text>(wordmark);
    expect(text.style?.color, Colors.black);
  });

  testWidgets(
      'after handoff, AppLaunchSplash does not wrap child in an outer '
      'MaterialApp and Get.dialog dismisses cleanly',
      (WidgetTester tester) async {
    await tester.pumpWidget(
      AppLaunchSplash(
        initialization: Future<void>.value(),
        child: LiquidGlassWidgets.wrap(
          theme: const GlassThemeData(),
          adaptiveQuality: true,
          child: const GetMaterialApp(
            home: Scaffold(
              body: Center(child: Text('Home')),
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    await tester.pumpAndSettle();

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Home'), findsOneWidget);

    Get.dialog<void>(
      Center(
        child: TextButton(
          onPressed: () => Get.back<void>(),
          child: const Text('Dismiss'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Dismiss'), findsOneWidget);
    expect(
      find.ancestor(
        of: find.text('Dismiss'),
        matching: find.byType(GlassTheme),
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Dismiss'));
    await tester.pumpAndSettle();

    expect(find.text('Dismiss'), findsNothing);
    expect(find.text('Home'), findsOneWidget);
  });
}
