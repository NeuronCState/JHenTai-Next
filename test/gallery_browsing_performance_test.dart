import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:drift/drift.dart'
    show ApplyInterceptor, MigrationStrategy, QueryExecutor, QueryInterceptor;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

String _parsePage(Headers _, dynamic body) => body as String;

class _GalleryAdapter implements HttpClientAdapter {
  final release = Completer<void>();
  final requests = <Uri>[];
  int status = 200;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancellation,
  ) async {
    requests.add(options.uri);
    await release.future;
    return ResponseBody.fromString(
      options.uri.queryParameters['next'] ?? 'first',
      status,
    );
  }

  @override
  void close({bool force = false}) {}
}

class _TagQueryCounter extends QueryInterceptor {
  int selects = 0;

  @override
  Future<List<Map<String, Object?>>> runSelect(
    QueryExecutor executor,
    String sql,
    List<Object?> args,
  ) {
    if (sql.contains('FROM "tag"')) {
      selects++;
    }
    return executor.runSelect(sql, args);
  }
}

class _TagTestDatabase extends AppDb {
  _TagTestDatabase(_TagQueryCounter counter)
    : super(executor: NativeDatabase.memory().interceptWith(counter));

  @override
  MigrationStrategy get migration => MigrationStrategy();
}

void main() {
  group('gallery HTML requests', () {
    const url = 'https://example.test/galleries';
    late _GalleryAdapter adapter;
    late EHRequest request;
    late IsolateService savedIsolateService;

    setUpAll(() async {
      savedIsolateService = isolateService;
      isolateService = IsolateService();
      await isolateService.doInitBean();
    });
    tearDownAll(() async {
      await isolateService.dispose();
      isolateService = savedIsolateService;
    });
    setUp(() {
      adapter = _GalleryAdapter();
      request = EHRequest.withDio(Dio()..httpClientAdapter = adapter);
    });

    test(
      '100 concurrent reads share one GET while cursor and refresh stay independent',
      () async {
        final samePage = List.generate(
          100,
          (_) => request.requestGalleryPage(url: url, parser: _parsePage),
        );
        final nextPage = request.requestGalleryPage(
          url: url,
          nextGid: 'next',
          parser: _parsePage,
        );
        final refresh = request.requestGalleryPage(
          url: url,
          useCacheIfAvailable: false,
          parser: _parsePage,
        );
        adapter.release.complete();

        expect(await Future.wait(samePage), everyElement('first'));
        expect(await nextPage, 'next');
        expect(await refresh, 'first');
        expect(adapter.requests, hasLength(3));
        expect(
          adapter.requests.where((uri) => uri.queryParameters['next'] == null),
          hasLength(2),
        );
      },
    );

    test('a failed shared request can be retried', () async {
      adapter.status = 500;
      final failed = List.generate(
        2,
        (_) => request.requestGalleryPage(url: url, parser: _parsePage),
      );
      final checked = Future.wait(
        failed.map(
          (future) => expectLater(future, throwsA(isA<DioException>())),
        ),
      );
      adapter.release.complete();
      await checked;
      expect(adapter.requests, hasLength(1));

      adapter.status = 200;
      expect(
        await request.requestGalleryPage(url: url, parser: _parsePage),
        'first',
      );
      expect(adapter.requests, hasLength(2));
    });

    test(
      'detail parsers share HTML while thumbnail pages and cancel tokens stay independent',
      () async {
        final detail = request.requestDetailPage(
          galleryUrl: url,
          parser: _parsePage,
        );
        final commentCount = request.requestDetailPage<int>(
          galleryUrl: url,
          parser: (_, body) => (body as String).length,
        );
        final thumbnailPage = request.requestDetailPage(
          galleryUrl: url,
          thumbnailsPageIndex: 1,
          parser: _parsePage,
        );
        final cancellable = request.requestDetailPage(
          galleryUrl: url,
          cancelToken: CancelToken(),
          parser: _parsePage,
        );
        adapter.release.complete();

        expect(await detail, 'first');
        expect(await commentCount, 5);
        expect(await thumbnailPage, 'first');
        expect(await cancellable, 'first');
        expect(
          adapter.requests.map((uri) => uri.queryParameters['p']),
          unorderedEquals(['0', '0', '1']),
        );
      },
    );
  });

  test(
    'gallery tags batch lookups across galleries and cache missing tags',
    () async {
      final savedDb = appDb;
      final wasEnabled = preferenceSetting.enableTagZHTranslation.value;
      final counter = _TagQueryCounter();
      final db = _TagTestDatabase(counter);
      appDb = db;
      preferenceSetting.enableTagZHTranslation.value = true;
      addTearDown(() async {
        appDb = savedDb;
        preferenceSetting.enableTagZHTranslation.value = wasEnabled;
        await db.close();
      });
      await db.batch(
        (batch) => batch.insertAll(db.tag, const [
          TagData(namespace: 'female', key: 'shared', tagName: '甲'),
          TagData(namespace: 'male', key: 'shared', tagName: '乙'),
        ]),
      );

      final service =
          TagTranslationService()..loadingState.value = LoadingState.success;
      Map<String, List<GalleryTag>> gallery() => {
        'female': [
          GalleryTag(
            tagData: const TagData(namespace: 'female', key: 'shared'),
          ),
          GalleryTag(
            tagData: const TagData(namespace: 'female', key: 'missing'),
          ),
        ],
        'male': [
          GalleryTag(tagData: const TagData(namespace: 'male', key: 'shared')),
        ],
      };
      final galleries = List.generate(40, (_) => gallery());
      await service.translateGalleryTagsIfNeeded(galleries);
      for (final result in galleries) {
        expect(result['female']!.first.tagData.tagName, '甲');
        expect(result['female']!.last.tagData.tagName, isNull);
        expect(result['male']!.single.tagData.tagName, '乙');
      }
      expect(counter.selects, 1);

      await service.translateGalleryTagsIfNeeded([gallery()]);
      expect(counter.selects, 1);

      await service.translateGalleryTagsIfNeeded([
        {
          'female': List.generate(
            401,
            (index) => GalleryTag(
              tagData: TagData(namespace: 'female', key: 'missing-$index'),
            ),
          ),
        },
      ]);
      expect(counter.selects, 3);
    },
  );
}
