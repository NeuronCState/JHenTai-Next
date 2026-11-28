import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/enum/config_type_enum.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/utils/version_util.dart';
import 'package:jhentai/src/widget/eh_archive_parse_source_select_dialog.dart';
import 'package:jhentai/src/widget/eh_config_type_select_dialog.dart';
import 'package:jhentai/src/widget/eh_favorite_sort_order_dialog.dart';
import 'package:jhentai/src/widget/update_dialog.dart';
import 'package:jhentai/src/widget/eh_favorite_dialog.dart';
import 'package:jhentai/src/setting/favorite_setting.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

void main() {
  setUpAll(() async {
    await LiquidGlassWidgets.initialize();
  });
  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
    Get.reset();
  });

  test(
    'fork updates compare build numbers within the same release version',
    () {
      expect(compareVersion('v8.0.18+345', 'v8.0.18+346'), lessThan(0));
      expect(compareVersion('v8.0.18+345', 'v8.0.18'), greaterThan(0));
      expect(compareVersion('v8.0.18+345', 'v8.0.19'), lessThan(0));
    },
  );

  testWidgets('update alert gives version text a normal inherited style', (
    tester,
  ) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    await tester.pumpWidget(
      const GetMaterialApp(
        home: Scaffold(
          body: UpdateDialog(currentVersion: '1.0', latestVersion: '2.0'),
        ),
      ),
    );
    expect(find.byType(GlassDialog), findsOneWidget);
    final context = tester.element(find.textContaining('1.0'));
    expect(
      DefaultTextStyle.of(context).style.decoration,
      isNot(TextDecoration.underline),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('favorite order can be selected and confirmed in an overlay', (
    tester,
  ) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    FavoriteSortOrder? result;
    await tester.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: Builder(
            builder:
                (context) => TextButton(
                  onPressed: () async {
                    result = await Get.dialog<FavoriteSortOrder>(
                      const EHFavoriteSortOrderDialog(
                        init: FavoriteSortOrder.favoritedTime,
                      ),
                    );
                  },
                  child: const Text('open'),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(GlassDialog), findsOneWidget);
    await tester.tap(find.text('publishedTime'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result, FavoriteSortOrder.publishedTime);
    expect(tester.takeException(), isNull);
  });
  testWidgets('favorite selection returns add and remove results', (
    tester,
  ) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    ({bool isDelete, int favIndex, String note, bool remember})? result;
    await tester.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await Get.dialog(
                const EHFavoriteDialog(selectedIndex: 0),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(GlassDialog), findsOneWidget);
    await tester.tap(find.text(favoriteSetting.favoriteTagNames[0]));
    await tester.pumpAndSettle();
    expect(result?.isDelete, true);
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(favoriteSetting.favoriteTagNames[1]));
    await tester.pumpAndSettle();
    expect(result?.isDelete, false);
    expect(result?.favIndex, 1);
    expect(tester.takeException(), isNull);
  });
  testWidgets('favorite note and default selection work at narrow size', (
    tester,
  ) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    preferenceSetting.enableDefaultFavorite.value = true;
    addTearDown(() => preferenceSetting.enableDefaultFavorite.value = false);
    tester.view.physicalSize = (const Size(320, 600));
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    ({bool isDelete, int favIndex, String note, bool remember})? result;
    await tester.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: TextButton(
            onPressed: () async {
              result = await Get.dialog(
                const EHFavoriteDialog(selectedIndex: 0),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('asYourDefault'));
    await tester.tap(find.text('asYourDefault'));
    await tester.ensureVisible(find.byIcon(CupertinoIcons.pencil));
    await tester.tap(find.byIcon(CupertinoIcons.pencil));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CupertinoTextField));
    tester.view.viewInsets = FakeViewPadding(bottom: 250);
    addTearDown(tester.view.resetViewInsets);
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(CupertinoTextField));
    await tester.enterText(find.byType(CupertinoTextField), 'note');
    await tester.ensureVisible(find.text('OK'));
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(result?.note, 'note');
    expect(result?.remember, true);
    expect(result?.isDelete, false);
    expect(tester.takeException(), isNull);
  });

  testWidgets('archive and config selection work in Liquid Glass overlays', (
    tester,
  ) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    ArchiveParseSource? archive;
    List<CloudConfigTypeEnum>? configs;
    await tester.pumpWidget(
      GetMaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextButton(
                onPressed: () async {
                  archive = await Get.dialog(
                    const EHArchiveParseSourceSelectDialog(),
                  );
                },
                child: const Text('open archive'),
              ),
              TextButton(
                onPressed: () async {
                  configs = await Get.dialog(
                    const EHConfigTypeSelectDialog(title: 'choose config'),
                  );
                },
                child: const Text('open config'),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('open archive'));
    await tester.pumpAndSettle();
    expect(find.byType(GlassDialog), findsOneWidget);
    await tester.tap(find.text('archiveBot'));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(archive, ArchiveParseSource.bot);

    await tester.tap(find.text('open config'));
    await tester.pumpAndSettle();
    expect(find.byType(GlassDialog), findsOneWidget);
    final omitted = CloudConfigTypeEnum.values.first;
    await tester.tap(find.text(omitted.name));
    await tester.pump();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect(configs, CloudConfigTypeEnum.values.skip(1).toList());
    expect(tester.takeException(), isNull);
  });
}
