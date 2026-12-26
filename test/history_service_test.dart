import 'dart:collection';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/pages/history/history_page.dart';
import 'package:jhentai/src/pages/history/history_page_logic.dart';
import 'package:jhentai/src/service/history_service.dart';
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

  testWidgets('history page toggles between normal and timeline mode', (
    WidgetTester tester,
  ) async {
    Get.put(HistoryService(), permanent: true);
    final _FakeHistoryPageLogic logic = _FakeHistoryPageLogic();
    Get.put<HistoryPageLogic>(logic, permanent: true);
    addTearDown(Get.reset);

    final DateTime day8 = DateTime(2026, 12, 8, 14, 30);
    final DateTime day7 = DateTime(2026, 12, 7, 9, 15);
    logic.state.galleries = [
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/101/abcdef1234/'),
        title: 'Day 8 Gallery',
        category: 'Doujinshi',
        cover: GalleryImage(url: 'https://example.com/101.jpg'),
        rating: 4.5,
        hasRated: false,
        publishTime: '2026-12-08 10:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
      Gallery(
        galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/102/abcdef1234/'),
        title: 'Day 7 Gallery',
        category: 'Manga',
        cover: GalleryImage(url: 'https://example.com/102.jpg'),
        rating: 4.0,
        hasRated: false,
        publishTime: '2026-12-07 10:00',
        isExpunged: false,
        tags: LinkedHashMap<String, List<GalleryTag>>(),
      ),
    ];
    logic.state.lastReadTimes[101] = day8;
    logic.state.lastReadTimes[102] = day7;
    logic.state.loadingState = LoadingState.noMore;

    await tester.pumpWidget(
      GetMaterialApp(
        home: HistoryPage(showTitle: true, name: 'History'),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(logic.state.isTimelineMode, isFalse);
    expect(find.byIcon(Icons.timeline), findsOneWidget);
    expect(find.byKey(const ValueKey('historyTimelineSliver')), findsNothing);

    await tester.tap(find.byIcon(Icons.timeline));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(logic.state.isTimelineMode, isTrue);
    expect(find.byIcon(Icons.view_list_outlined), findsOneWidget);
    expect(find.byKey(const ValueKey('historyTimelineSliver')), findsOneWidget);
    expect(find.text('2026-12-08'), findsOneWidget);
    expect(find.text('2026-12-07'), findsOneWidget);
    expect(find.text('14:30'), findsOneWidget);
    expect(find.text('09:15'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.view_list_outlined));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    expect(logic.state.isTimelineMode, isFalse);
    expect(find.byKey(const ValueKey('historyTimelineSliver')), findsNothing);
  });
}
