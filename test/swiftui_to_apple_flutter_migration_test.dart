import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/pages/download/download_base_page.dart';
import 'package:jhentai/src/pages/read/read_page_logic.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/eh_apple_toast_snack.dart';

class _InMemoryBookmarkRepo implements ReaderBookmarkRepository {
  final Map<String, ReaderBookmark> rows = <String, ReaderBookmark>{};

  @override
  Future<List<ReaderBookmark>> list(String galleryKey) async =>
      rows.values.where((ReaderBookmark b) => b.galleryKey == galleryKey).toList();

  @override
  Future<void> save(ReaderBookmark bookmark) async {
    rows['${bookmark.galleryKey}#${bookmark.pageIndex}'] = bookmark;
  }
}

void main() {
  tearDown(() {
    ThemeConfig.appleVisualStyleEnabled = false;
    ThemeConfig.appleAccentPreset = AppleAccentPreset.monochrome;
    readSetting.enableSmartAutoSpread.value = false;
    readSetting.enableSuperResolutionFloatingBall.value = false;
    readSetting.enableAdaptive3DLUT.value = false;
    readSetting.enableHDRTVNet.value = false;
    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
  });

  test('AppleAccentPreset resolves monochrome and colored accents with high contrast', () {
    ThemeConfig.appleVisualStyleEnabled = true;

    ThemeConfig.appleAccentPreset = AppleAccentPreset.monochrome;
    final ThemeData monoLight = ThemeConfig.theme(Colors.blue, Brightness.light);
    final ThemeData monoDark = ThemeConfig.theme(Colors.blue, Brightness.dark);
    expect(monoLight.colorScheme.primary, Colors.black);
    expect(monoLight.colorScheme.onPrimary, Colors.white);
    expect(monoDark.colorScheme.primary, Colors.white);
    expect(monoDark.colorScheme.onPrimary, Colors.black);

    ThemeConfig.appleAccentPreset = AppleAccentPreset.system;
    final ThemeData blueLight = ThemeConfig.theme(Colors.purple, Brightness.light);
    final ThemeData blueDark = ThemeConfig.theme(Colors.purple, Brightness.dark);
    expect(blueLight.colorScheme.primary, const Color(0xFF007AFF));
    expect(blueLight.colorScheme.onPrimary, Colors.white);
    expect(blueDark.colorScheme.primary, const Color(0xFF0A84FF));
    expect(blueDark.colorScheme.onPrimary, Colors.white);
  });

  testWidgets('buildAppleGlassToast renders message and triggers onTap dismissal', (tester) async {
    bool dismissed = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (BuildContext context) => Center(
              child: buildAppleGlassToast(
                context,
                'Saved successfully',
                onTap: () => dismissed = true,
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('Saved successfully'), findsOneWidget);
    await tester.tap(find.text('Saved successfully'));
    expect(dismissed, isTrue);
  });

  test('ReadSetting persists smart auto-spread, super-res ball, and color enhancement flags', () {
    readSetting.enableSmartAutoSpread.value = true;
    readSetting.enableSuperResolutionFloatingBall.value = true;
    readSetting.enableAdaptive3DLUT.value = true;
    readSetting.enableHDRTVNet.value = true;

    final String encoded = readSetting.toConfigString();
    final Map<String, dynamic> decoded =
        jsonDecode(encoded) as Map<String, dynamic>;
    expect(decoded['enableSmartAutoSpread'], isTrue);
    expect(decoded['enableSuperResolutionFloatingBall'], isTrue);
    expect(decoded['enableAdaptive3DLUT'], isTrue);
    expect(decoded['enableHDRTVNet'], isTrue);

    readSetting.enableSmartAutoSpread.value = false;
    readSetting.enableSuperResolutionFloatingBall.value = false;
    readSetting.enableAdaptive3DLUT.value = false;
    readSetting.enableHDRTVNet.value = false;

    readSetting.applyBeanConfig(encoded);
    expect(readSetting.enableSmartAutoSpread.value, isTrue);
    expect(readSetting.enableSuperResolutionFloatingBall.value, isTrue);
    expect(readSetting.enableAdaptive3DLUT.value, isTrue);
    expect(readSetting.enableHDRTVNet.value, isTrue);
  });

  testWidgets('ReadPageLogic.effectiveReadDirection stays single-page and normalizes legacy double-column directions', (tester) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final ReadPageLogic logic = ReadPageLogic(
      readPageInfo: ReadPageInfo(
        mode: ReadMode.local,
        galleryTitle: 'Test',
        initialIndex: 0,
        pageCount: 1,
        readProgressRecordStorageKey: 'test',
        images: const [],
        useSuperResolution: false,
      ),
    );

    readSetting.readDirection.value = ReadDirection.left2rightSinglePage;
    readSetting.enableSmartAutoSpread.value = false;
    expect(logic.effectiveReadDirection, ReadDirection.left2rightSinglePage);

    readSetting.enableSmartAutoSpread.value = true;
    expect(logic.effectiveReadDirection, ReadDirection.left2rightSinglePage);

    readSetting.readDirection.value = ReadDirection.left2rightDoubleColumn;
    expect(logic.effectiveReadDirection, ReadDirection.left2rightSinglePage);

    readSetting.readDirection.value = ReadDirection.right2leftDoubleColumn;
    expect(logic.effectiveReadDirection, ReadDirection.right2leftSinglePage);

    readSetting.readDirection.value = ReadDirection.right2leftSinglePageFitWidth;
    expect(logic.effectiveReadDirection, ReadDirection.right2leftSinglePageFitWidth);

    readSetting.readDirection.value = ReadDirection.top2bottomList;
    expect(logic.effectiveReadDirection, ReadDirection.top2bottomList);
  });

  test('computeCacheExpiryCountdown returns null for unlimited retention', () {
    expect(
      computeCacheExpiryCountdown(
        cachedAt: DateTime.now().subtract(const Duration(days: 30)),
        retention: Duration.zero,
      ),
      isNull,
    );
  });

  test('ReaderBookmarkService.remove tombstones aliased URL and canonical rows', () async {
    final _InMemoryBookmarkRepo repo = _InMemoryBookmarkRepo();
    final DateTime t0 = DateTime.utc(2026, 1, 1);
    const String urlKey = 'https://e-hentai.org/g/12345/abcdef/';
    await repo.save(
      ReaderBookmark(
        galleryKey: urlKey,
        pageIndex: 3,
        createdAt: t0,
        updatedAt: t0,
      ),
    );
    await repo.save(
      ReaderBookmark(
        galleryKey: 'gid:12345',
        pageIndex: 3,
        createdAt: t0,
        updatedAt: t0.add(const Duration(seconds: 1)),
      ),
    );

    final ReaderBookmarkService service = ReaderBookmarkService(repository: repo);
    await service.remove(galleryKey: urlKey, pageIndex: 3);

    expect(
      repo.rows.values.every((ReaderBookmark b) => b.isDeleted),
      isTrue,
    );
    expect(await service.load('gid:12345'), isEmpty);
  });

  testWidgets('DownloadPageSegmentControl shows Bookmarks tab in Apple Flutter mode and dispatches change notification', (tester) async {
    ThemeConfig.appleVisualStyleEnabled = true;
    advancedSetting.lanLocalTabAsLan.value = false;
    DownloadPageGalleryType? selectedType;

    await tester.pumpWidget(
      GetMaterialApp(
        translationsKeys: const {
          'en_US': {
            'gallery': 'Gallery',
            'archive': 'Archive',
            'bookmarks': 'Bookmarks',
            'lanGallery': 'LAN',
          },
        },
        locale: const Locale('en', 'US'),
        home: Scaffold(
          body: NotificationListener<DownloadPageBodyTypeChangeNotification>(
            onNotification: (notification) {
              selectedType = notification.galleryType;
              return true;
            },
            child: const Center(
              child: DownloadPageSegmentControl(
                galleryType: DownloadPageGalleryType.download,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Bookmarks'), findsOneWidget);
    await tester.tap(find.text('Bookmarks'));
    await tester.pumpAndSettle();
    expect(selectedType, DownloadPageGalleryType.bookmarks);
  });

  test('StyleSetting keeps nativePageListMode separate from pageListMode and migrates legacy config', () {
    final StyleSetting setting = StyleSetting();
    setting.applyBeanConfig(
      jsonEncode({
        'pageListMode': {
          '/watched': ListMode.waterfallFlowSmall.index,
        },
      }),
    );
    expect(setting.nativePageListMode['/watched'], ListMode.waterfallFlowSmall);

    setting.nativePageListMode['/favorite'] = ListMode.waterfallFlowBig;
    final String encoded = setting.toConfigString();
    final StyleSetting reloaded = StyleSetting()..applyBeanConfig(encoded);
    expect(reloaded.nativePageListMode['/favorite'], ListMode.waterfallFlowBig);
    expect(reloaded.pageListMode.containsKey('/favorite'), isFalse);
  });
}
