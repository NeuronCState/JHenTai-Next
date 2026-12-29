import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/history/history_page.dart';
import 'package:jhentai/src/pages/history/history_page_logic.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

class _FakeHistoryPageLogic extends HistoryPageLogic {
  @override
  Future<void> loadMore({
    bool checkLoadingState = true,
    bool useCacheIfAvailable = true,
  }) async {
    state.loadingState = LoadingState.noMore;
    update();
  }
}

void main() {
  testWidgets('history change notification rebuilds history listeners', (
    WidgetTester tester,
  ) async {
    final HistoryService service = HistoryService();
    Get.put(service, permanent: true);
    addTearDown(Get.reset);

    int buildCount = 0;
    await tester.pumpWidget(
      GetMaterialApp(
        home: GetBuilder<HistoryService>(
          id: HistoryService.historyUpdateId,
          builder: (_) {
            buildCount++;
            return const SizedBox();
          },
        ),
      ),
    );
    expect(buildCount, 1);

    service.notifyHistoryChanged();
    await tester.pump();

    expect(buildCount, 2);
  });

  testWidgets('history page defaults to timeline mode with day rows and wrapping', (
    WidgetTester tester,
  ) async {
    tester.view.physicalSize = const Size(520, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    styleSetting.pageListMode.clear();
    Get.put(HistoryService(), permanent: true);
    final _FakeHistoryPageLogic logic = _FakeHistoryPageLogic();
    Get.put<HistoryPageLogic>(logic, permanent: true);
    addTearDown(Get.reset);

    final DateTime day8a = DateTime(2026, 12, 8, 14, 30);
    final DateTime day8b = DateTime(2026, 12, 8, 10, 05);
    final DateTime day8c = DateTime(2026, 12, 8, 08, 20);
    final DateTime day7 = DateTime(2026, 12, 7, 21, 15);
    logic.state.galleries = [
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/101/abcdef1234/'),
        title: 'Day 8 Gallery A',
        category: 'Doujinshi',
        cover: GalleryImage(url: 'https://example.com/101.jpg'),
        rating: 4.5,
        hasRated: false,
        publishTime: '2026-12-08 10:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/103/abcdef1234/'),
        title: 'Day 8 Gallery B',
        category: 'Doujinshi',
        cover: GalleryImage(url: 'https://example.com/103.jpg'),
        rating: 4.2,
        hasRated: false,
        publishTime: '2026-12-08 09:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/104/abcdef1234/'),
        title: 'Day 8 Gallery C',
        category: 'Manga',
        cover: GalleryImage(url: 'https://example.com/104.jpg'),
        rating: 4.1,
        hasRated: false,
        publishTime: '2026-12-08 08:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/101/abcdef1234/'),
        title: 'Day 7 Gallery A',
        category: 'Doujinshi',
        cover: GalleryImage(url: 'https://example.com/101.jpg'),
        rating: 4.5,
        hasRated: false,
        publishTime: '2026-12-07 10:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
    ];
    logic.state.galleryReadTimes.addAll([day8a, day8b, day8c, day7]);
    logic.state.galleryReadDates.addAll([
      '2026-12-08',
      '2026-12-08',
      '2026-12-08',
      '2026-12-07',
    ]);
    logic.state.loadingState = LoadingState.noMore;

    await tester.pumpWidget(
      GetMaterialApp(
        home: HistoryPage(showTitle: true, name: 'History'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(logic.isTimelineActive, isTrue);
    expect(find.byKey(const ValueKey('historyTimelineSliver')), findsOneWidget);
    expect(find.text('2026-12-08'), findsOneWidget);
    expect(find.text('2026-12-07'), findsOneWidget);
    expect(find.text('14:30'), findsOneWidget);
    expect(find.text('21:15'), findsOneWidget);
    expect(find.byType(Wrap), findsNWidgets(2));

    logic.toggleTimelineMode();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(logic.isTimelineActive, isFalse);
    expect(find.byKey(const ValueKey('historyTimelineSliver')), findsNothing);
  });

  test('galleryHistoryToBridgeMap includes lastReadTime and readDate', () {
    final GalleryHistoryModel model = GalleryHistoryModel(
      galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/101/abcdef1234/'),
      title: 'Test Gallery',
      category: 'Doujinshi',
      coverUrl: 'https://example.com/101.jpg',
      pageCount: 20,
      rating: 4.5,
      language: 'chinese',
      uploader: 'tester',
      publishTime: '2026-12-07 10:00',
      isExpunged: false,
      tags: const [],
    );

    final Map<String, dynamic> withTime = galleryHistoryToBridgeMap(
      model,
      lastReadTime: DateTime(2026, 12, 7, 21, 15),
    );
    expect(withTime['lastReadTime'], isA<String>());
    expect(withTime['readDate'], '2026-12-07');

    final Map<String, dynamic> withoutTime = galleryHistoryToBridgeMap(model);
    expect(withoutTime['lastReadTime'], isNull);
    expect(withoutTime['readDate'], isNull);
  });
}
