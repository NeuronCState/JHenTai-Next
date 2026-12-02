import 'dart:io';
import 'dart:convert';

import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/database/dao/reader_bookmark_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/service/path_service.dart';

void main() {
  late AppDb testDb;
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('jh-bookmark-db');
    pathService.tempDir = temp;
    testDb = AppDb(executor: NativeDatabase.memory());
    appDb = testDb;
  });

  tearDown(() async {
    await testDb.close();
    await temp.delete(recursive: true);
  });

  test(
    'image translation settings round-trip without exposing the API key',
    () async {
      final prior = imageTranslationSetting.toConfigString();
      addTearDown(() async {
        imageTranslationSetting.applyBeanConfig(prior);
      });
      final bridge = NativeBridgeV3Handlers();
      await bridge.handleAIUpdateConfig({
        'area': 'imageTranslation',
        'values': {
          'translatorApiKey': ' fixture-key ',
          'translatorEndpoint': 'https://example.test/v1',
          'translatorModel': 'fixture-model',
          'ocrEngine': 'appleLiveText',
          'translatorEngine': 'api',
          'appleLiveTextLanguage': 'ja-JP,en-US',
          'targetLanguage': '繁體中文',
          'imageProcessingDisplayMode': 'repairedBackgroundEmbeddedText',
          'contextBatchSize': 'four',
          'enableBubbleDetection': true,
        },
      });
      final stored =
          jsonDecode(imageTranslationSetting.toConfigString()) as Map;
      final public = bridge.handleAIGetStatus()['imageTranslation'] as Map;
      expect(stored['translatorApiKey'], 'fixture-key');
      expect(public.containsKey('translatorApiKey'), isFalse);
      expect(public['translatorApiKeyConfigured'], isTrue);
      for (final key in [
        'translatorEndpoint',
        'translatorModel',
        'ocrEngine',
        'translatorEngine',
        'appleLiveTextLanguage',
        'targetLanguage',
        'imageProcessingDisplayMode',
        'contextBatchSize',
        'enableBubbleDetection',
      ]) {
        expect(public[key], stored[key]);
      }
      expect(public['contextBatchSize'], 'four');
      await bridge.handleAIUpdateConfig({
        'area': 'imageTranslation',
        'values': {'translatorApiKey': ''},
      });
      expect(imageTranslationSetting.translatorApiKey.value, isNull);
    },
  );

  test('legacy aliases and duplicate deletes respect LAN tombstones', () async {
    final service = ReaderBookmarkService();
    const eh = 'https://e-hentai.org/g/42/abcdef1234/';
    const ex = 'https://exhentai.org/g/42/abcdef1234/';
    const native = 'gid:42';
    final old = DateTime.utc(2025, 1, 1);
    expect(await service.toggle(galleryKey: eh, pageIndex: 2), isTrue);
    final active = (await service.load(native)).single;
    expect(await service.legacyGalleryUrl(native), eh);
    expect(
      ReaderBookmarkService.canonicalKey('/books/manga/01 cover.png'),
      'local:/books/manga',
    );
    await Future.wait([
      service.remove(galleryKey: ex, pageIndex: 2),
      service.remove(galleryKey: native, pageIndex: 2),
      service.mergeSynced(
        ReaderBookmark(
          galleryKey: eh,
          pageIndex: 2,
          createdAt: old,
          updatedAt: active.updatedAt,
        ),
      ),
    ]);
    final manager = NativeReaderSessionManager(
      imageResolver: NativeImageResolver(
        cacheDirectoryProvider: () async => temp,
      ),
      readProgressLoader: (_) async => 0,
    );
    final opened = await manager.openSession({
      'source': 'online',
      'gid': 42,
      'galleryUrl': eh,
      'title': 'Fixture',
      'pageCount': 10,
    });
    final bridge = NativeBridgeService(readerSessionManager: manager);
    for (final index in [2, 7]) {
      final result = await bridge.dispatch(
        NativeBridgeMethod.readerRemoveBookmark,
        {'sessionId': opened['sessionId'], 'pageIndex': index},
      );
      expect(result['pageIndex'], index);
      expect(result['bookmarked'], isFalse);
      expect(result['bookmarks'], isEmpty);
    }
    expect(await service.load(ex), isEmpty);
    expect(await service.listAllActive(), isEmpty);
    final tombstone =
        (await ReaderBookmarkDao.selectByGalleryKey(native)).single;
    final stamp = tombstone.updatedAt;
    await service.remove(galleryKey: native, pageIndex: 2);
    expect(
      (await ReaderBookmarkDao.selectByGalleryKey(native)).single.updatedAt,
      stamp,
    );
  });

  test(
    'reader bookmark table persists multiple pages and tombstones',
    () async {
      final DateTime now = DateTime.now().toUtc();
      await ReaderBookmarkDao.upsert(
        ReaderBookmarkTableCompanion.insert(
          galleryKey: 'gallery',
          pageIndex: 3,
          createdAt: now.toIso8601String(),
          updatedAt: now.toIso8601String(),
          note: const Value('reserved'),
        ),
      );
      await ReaderBookmarkDao.upsert(
        ReaderBookmarkTableCompanion.insert(
          galleryKey: 'gallery',
          pageIndex: 7,
          createdAt: now.toIso8601String(),
          updatedAt: now.toIso8601String(),
          deletedAt: Value(now.toIso8601String()),
        ),
      );

      final rows = await ReaderBookmarkDao.selectByGalleryKey('gallery');
      expect(rows.map((row) => row.pageIndex), <int>[3, 7]);
      expect(rows.first.note, 'reserved');
      expect(rows.last.deletedAt, isNotNull);
    },
  );
}
