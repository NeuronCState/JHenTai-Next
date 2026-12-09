import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_page.dart';
import 'package:jhentai/src/pages/base/base_page_logic.dart';
import 'package:jhentai/src/pages/base/base_page_state.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_logic_mixin.dart';
import 'package:jhentai/src/pages/search/mixin/search_page_state_mixin.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final expunged in [false, true]) {
    test('changing ${expunged ? 'expunged' : 'search'} filters replaces an in-flight pagination request', () async {
      final logic = _TestSearchLogic();
      logic.state.searchConfigInitCompleter.complete();
      logic.state.searchConfig.minimumRating = 4;
      logic.state.nextGid = 'previous-cursor';

      final previous = logic.loadMore();
      expect(logic.requests.single.cursor, 'previous-cursor');

      final restarted = expunged ? logic.toggleExpungedSearch() : logic.toggleSearchFilters();
      await Future<void>.delayed(Duration.zero);
      expect(logic.requests, hasLength(2));
      final newRequest = logic.requests.last;
      expect(newRequest.cursor, isNull);
      expect(newRequest.query['f_sh'], expunged ? 'on' : isNull);
      expect(newRequest.query['f_srdd'], expunged ? 4 : isNull);

      newRequest.reply.complete(GalleryPageInfo(galleries: [], nextGid: 'fresh-cursor'));
      await restarted;
      logic.requests.first.reply.complete(GalleryPageInfo(galleries: [], nextGid: 'stale-cursor'));
      await previous;
      expect(logic.state.nextGid, 'fresh-cursor');
      expect(logic.state.loadingState, LoadingState.idle);
    });
  }

  test('a completed refresh discards the previous list pagination response', () async {
    final logic = _TestSearchLogic();
    logic.state.searchConfigInitCompleter.complete();
    logic.state.nextGid = 'previous-cursor';

    final previous = logic.loadMore();
    final refresh = logic.handleRefresh();
    expect(logic.requests.map((request) => request.cursor), ['previous-cursor', null]);

    logic.requests.last.reply.complete(GalleryPageInfo(galleries: [], nextGid: 'fresh-cursor'));
    await refresh;
    logic.requests.first.reply.complete(GalleryPageInfo(galleries: [], nextGid: 'stale-cursor'));
    await previous;

    expect(logic.state.nextGid, 'fresh-cursor');
    expect(logic.state.loadingState, LoadingState.idle);
  });
}

class _TestSearchState extends BasePageState with SearchPageStateMixin {
  @override
  String get route => '/test-search';
}

class _TestSearchLogic extends BasePageLogic with SearchPageLogicMixin {
  @override
  final state = _TestSearchState();

  final requests = <({String? cursor, Map<String, dynamic> query, Completer<GalleryPageInfo> reply})>[];

  @override
  Future<GalleryPageInfo> getGalleryPage({String? prevGid, String? nextGid, DateTime? seek, bool useCacheIfAvailable = true}) {
    final reply = Completer<GalleryPageInfo>();
    requests.add((cursor: nextGid, query: effectiveSearchConfig.toQueryParameters(), reply: reply));
    return reply.future;
  }

  @override
  Future<List<Gallery>> postHandleNewGalleries(List<Gallery> galleries, {bool cleanDuplicate = true}) async => galleries;
}
