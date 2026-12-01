import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('NativeBridgeModels', () {
    test('theme mode and ranklist parsing round-trips cleanly', () {
      expect(themeModeToBridgeString(ThemeMode.system), 'system');
      expect(themeModeToBridgeString(ThemeMode.light), 'light');
      expect(themeModeToBridgeString(ThemeMode.dark), 'dark');

      expect(parseBridgeThemeMode('light'), ThemeMode.light);
      expect(parseBridgeThemeMode('dark'), ThemeMode.dark);
      expect(parseBridgeThemeMode('system'), ThemeMode.system);
      expect(parseBridgeThemeMode(1), ThemeMode.light);

      expect(parseBridgeRanklistType('allTime'), RanklistType.allTime);
      expect(parseBridgeRanklistType('year'), RanklistType.year);
      expect(parseBridgeRanklistType('month'), RanklistType.month);
      expect(parseBridgeRanklistType('yesterday'), RanklistType.day);

      expect(parseBridgeTotalCount('1,465,200'), 1465200);
      expect(parseBridgeTotalCount('50,000+'), 50000);
      expect(parseBridgeTotalCount(42), 42);
      expect(parseBridgeTotalCount(null), isNull);
      expect(parseBridgeTotalCount(''), isNull);
    });

    test(
      'parseBridgeSearchConfig applies keyword, tags, and category filter',
      () {
        final SearchConfig config = parseBridgeSearchConfig(<String, dynamic>{
          'keyword': '  touhou  ',
          'minimumRating': 4,
          'tags': <Map<String, dynamic>>[
            <String, dynamic>{'namespace': 'female', 'key': 'elf'},
          ],
        }, categoryFilter: 'Manga');

        expect(config.keyword, 'touhou');
        expect(config.minimumRating, 4);
        expect(config.includeManga, isTrue);
        expect(config.includeDoujinshi, isFalse);
        expect(config.tags, hasLength(1));
        expect(config.tags!.first.namespace, 'female');
        expect(config.tags!.first.key, 'elf');
      },
    );

    test(
      'galleryToBridgeMap and galleryDetailToBridgeMap produce JSON-safe maps',
      () {
        const GalleryUrl url = GalleryUrl(
          isEH: true,
          gid: 123456,
          token: 'abcdef1234',
        );
        final GalleryTag tag = GalleryTag(
          tagData: const TagData(
            namespace: 'artist',
            key: 'test_artist',
            translatedNamespace: '作者',
            tagName: '测试作者',
          ),
        );
        final LinkedHashMap<String, List<GalleryTag>> tags =
            LinkedHashMap<String, List<GalleryTag>>.of(
              <String, List<GalleryTag>>{
                'artist': <GalleryTag>[tag],
              },
            );

        final Gallery gallery = Gallery(
          galleryUrl: url,
          title: 'Test Gallery',
          category: 'Doujinshi',
          cover: GalleryImage(
            url: 'https://ehgt.org/t/1.jpg',
            width: 250,
            height: 350,
          ),
          pageCount: 24,
          rating: 4.5,
          hasRated: false,
          language: 'English',
          uploader: 'uploader1',
          publishTime: '2026-01-01 12:00',
          isExpunged: false,
          tags: tags,
        );

        final Map<String, dynamic> gMap = galleryToBridgeMap(gallery);
        expect(gMap['gid'], 123456);
        expect(gMap['token'], 'abcdef1234');
        expect(gMap['coverUrl'], 'https://ehgt.org/t/1.jpg');
        expect((gMap['tags'] as List).length, 1);

        final GalleryDetail detail = GalleryDetail(
          galleryUrl: url,
          rawTitle: 'Raw Title',
          japaneseTitle: '日本語タイトル',
          category: 'Doujinshi',
          cover: gallery.cover,
          pageCount: 24,
          rating: 4.5,
          realRating: 4.6,
          hasRated: false,
          ratingCount: 42,
          favoriteCount: 100,
          language: 'English',
          uploader: 'uploader1',
          publishTime: '2026-01-01 12:00',
          isExpunged: false,
          tags: tags,
          size: '42.0 MiB',
          torrentCount: '2',
          torrentPageUrl: 'https://e-hentai.org/gallerytorrents.php',
          archivePageUrl: 'https://e-hentai.org/archiver.php',
          comments: <GalleryComment>[
            GalleryComment(
              id: 1,
              username: 'alice',
              score: '+5',
              scoreDetails: const <String>[],
              content: dom.Element.html('<div>Great gallery!</div>'),
              time: '2026-01-02',
              fromMe: false,
              votedUp: false,
              votedDown: false,
            ),
          ],
          thumbnails: <GalleryThumbnail>[
            GalleryThumbnail(
              href: 'https://e-hentai.org/s/1234567890/123456-1',
              isLarge: true,
              thumbUrl: 'https://ehgt.org/t/1.jpg',
              thumbWidth: 200,
              thumbHeight: 280,
            ),
          ],
          thumbnailsPageCount: 2,
        );

        final Map<String, dynamic> dMap = galleryDetailToBridgeMap(detail);
        expect(dMap['gid'], 123456);
        expect(dMap['japaneseTitle'], '日本語タイトル');
        expect(
          (dMap['comments'] as List).first['contentText'],
          'Great gallery!',
        );
        expect((dMap['thumbnails'] as List).first['isLarge'], isTrue);
      },
    );
  });

  group('NativeImageResolver', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('jhentai_bridge_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('resolves local file paths and file:// URIs directly', () async {
      final File localFile = File(p.join(tempDir.path, 'cover.jpg'));
      await localFile.writeAsBytes(<int>[1, 2, 3, 4]);

      final NativeImageResolver resolver = NativeImageResolver(
        cacheDirectoryProvider: () async => tempDir,
        downloadFn:
            (_, __, ___) async => fail('should not download local file'),
      );

      final NativeImageResolveResult r1 = await resolver.resolveImagePath(
        url: localFile.path,
      );
      expect(r1.filePath, localFile.path);
      expect(r1.cached, isTrue);
      expect(r1.mimeType, 'image/jpeg');

      final NativeImageResolveResult r2 = await resolver.resolveImagePath(
        url: localFile.uri.toString(),
      );
      expect(r2.filePath, localFile.path);
      expect(r2.cached, isTrue);
    });

    test(
      'prefers downloaded gallery image when galleryId and pageIndex match',
      () async {
        final File downloaded = File(p.join(tempDir.path, 'page0.png'));
        await downloaded.writeAsBytes(<int>[9, 8, 7]);

        final NativeImageResolver resolver = NativeImageResolver(
          cacheDirectoryProvider: () async => tempDir,
          downloadedImagePathLookup: (int gid, int pageIndex) async {
            if (gid == 999 && pageIndex == 0) {
              return downloaded.path;
            }
            return null;
          },
          downloadFn: (_, __, ___) async => fail('should not hit network'),
        );

        final NativeImageResolveResult result = await resolver.resolveImagePath(
          url: 'https://ehgt.org/t/999.jpg',
          galleryId: 999,
          pageIndex: 0,
        );
        expect(result.filePath, downloaded.path);
        expect(result.cached, isTrue);
        expect(result.mimeType, 'image/png');
      },
    );

    test(
      'downloads, rewrites s.exhentai.org -> ehgt.org, caches, deduplicates, and supports forceRefresh',
      () async {
        int downloadCalls = 0;
        String? lastDownloadedUrl;
        final Completer<void> gate = Completer<void>();

        final NativeImageResolver resolver = NativeImageResolver(
          cacheDirectoryProvider: () async => tempDir,
          downloadedImagePathLookup: (_, __) async => null,
          downloadFn: (
            String url,
            String targetPath,
            Map<String, String>? _,
          ) async {
            downloadCalls++;
            lastDownloadedUrl = url;
            if (!gate.isCompleted) {
              await gate.future;
            }
            await File(targetPath).writeAsBytes(<int>[42, 43, 44]);
          },
        );

        const String rawUrl = 'https://s.exhentai.org/t/ab/cd/1234.jpg';
        final Future<NativeImageResolveResult> f1 = resolver.resolveImagePath(
          url: rawUrl,
        );
        final Future<NativeImageResolveResult> f2 = resolver.resolveImagePath(
          url: rawUrl,
        );

        gate.complete();
        final List<NativeImageResolveResult> results = await Future.wait([
          f1,
          f2,
        ]);

        expect(downloadCalls, 1);
        expect(lastDownloadedUrl, 'https://ehgt.org/t/ab/cd/1234.jpg');
        expect(results[0].cached, isFalse);
        expect(results[0].filePath, results[1].filePath);
        expect(File(results[0].filePath).existsSync(), isTrue);

        // Second call hits disk cache.
        final NativeImageResolveResult cached = await resolver.resolveImagePath(
          url: rawUrl,
        );
        expect(downloadCalls, 1);
        expect(cached.cached, isTrue);

        // forceRefresh re-downloads.
        final NativeImageResolveResult refreshed = await resolver
            .resolveImagePath(url: rawUrl, forceRefresh: true);
        expect(downloadCalls, 2);
        expect(refreshed.cached, isFalse);
      },
    );
  });

  group('NativeBridgeService & Headless Guards', () {
    test(
      'bootstrap state, engine.ready emission, lazy Flutter mount, and unknown RPC',
      () async {
        final List<Map<String, dynamic>> events = <Map<String, dynamic>>[];
        bool mountedFlutter = false;

        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_native_bridge'),
          customEventSink: (Map<String, dynamic> event) async {
            events.add(event);
          },
        );

        service.initialize(
          nativeMode: true,
          flutterUiMounted: false,
          mountFlutterUiCallback: () async {
            mountedFlutter = true;
          },
        );

        final Map<String, dynamic> preReady = await service.dispatch(
          NativeBridgeMethod.appGetBootstrapState,
        );
        expect(preReady['protocolVersion'], kNativeBridgeProtocolVersion);
        expect(preReady['ready'], isFalse);
        expect(preReady['nativeMode'], isTrue);
        expect(preReady['pageListMode'], isA<Map>());
        expect(preReady['favoriteTagNames'], isA<List>());
        expect((preReady['favoriteTagNames'] as List).length, 10);

        service.markEngineReady();
        expect(events, hasLength(1));
        expect(events.first['type'], NativeBridgeEvent.engineReady);
        expect(events.first['payload']['ready'], isTrue);

        final Map<String, ListMode> originalPageModes =
            Map<String, ListMode>.from(styleSetting.pageListMode);
        try {
          styleSetting.pageListMode['/desktop_search'] =
              ListMode.listWithoutTags;
          await Future<void>.delayed(Duration.zero);
          expect(events.last['type'], NativeBridgeEvent.settingsChanged);
          expect(events.last['payload']['key'], 'pageListMode');
          expect(
            events
                .last['payload']['bootstrapState']['pageListMode']['/desktop_search'],
            'listWithoutTags',
          );
          styleSetting.pageListMode.remove('/desktop_search');
          await Future<void>.delayed(Duration.zero);
          expect(
            (events.last['payload']['bootstrapState']['pageListMode'] as Map)
                .containsKey('/desktop_search'),
            isFalse,
          );
        } finally {
          styleSetting.pageListMode.value = originalPageModes;
        }

        final Map<String, dynamic> modeResp = await service.dispatch(
          NativeBridgeMethod.appSetNativeMode,
          <String, dynamic>{'enabled': false},
        );
        expect(mountedFlutter, isTrue);
        expect(modeResp['nativeMode'], isFalse);
        expect(modeResp['flutterUiMounted'], isTrue);

        final Map<String, dynamic> i18n = await service.dispatch(
          NativeBridgeMethod.appGetLocalizedStrings,
          <String, dynamic>{
            'keys': <String>['home', 'settings', 'nonexistent_key_xyz'],
          },
        );
        expect(i18n['strings']['nonexistent_key_xyz'], 'nonexistent_key_xyz');
        expect((i18n['strings'] as Map).containsKey('home'), isTrue);

        final Map<String, dynamic> snapshot = await service.dispatch(
          NativeBridgeMethod.settingsGetSnapshot,
        );
        expect(
          snapshot.keys,
          containsAll(<String>['style', 'preference', 'eh', 'network', 'user']),
        );
        expect(
          (snapshot['network'] as Map).containsKey('proxyPassword'),
          isFalse,
        );

        await expectLater(
          () => service.dispatch('does.not.exist'),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'UNIMPLEMENTED',
            ),
          ),
        );

        service.dispose();
      },
    );

    test(
      'toast, snack, snackAction, and quickSearchService are headless-safe',
      () async {
        final List<Map<String, dynamic>> events = <Map<String, dynamic>>[];
        final NativeBridgeService previous = nativeBridgeService;
        final NativeBridgeService testService = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_native_bridge_ui'),
          customEventSink: (Map<String, dynamic> event) async {
            events.add(event);
          },
        )..initialize(nativeMode: true);

        nativeBridgeService = testService;
        try {
          toast('Hello native toast', isCenter: false, isShort: false);
          expect(events.last['type'], NativeBridgeEvent.uiToast);
          expect(events.last['payload']['message'], 'Hello native toast');
          expect(events.last['payload']['isCenter'], isFalse);
          expect(events.last['payload']['isShort'], isFalse);

          bool actionPressed = false;
          snack(
            'Update',
            'v2.0 available',
            isShort: false,
            onPressed: () {
              actionPressed = true;
            },
          );
          expect(events.last['type'], NativeBridgeEvent.uiSnack);
          final String actionId = events.last['payload']['actionId'] as String;
          expect(events.last['payload']['hasAction'], isTrue);

          final Map<String, dynamic> invokeResp = await testService.dispatch(
            NativeBridgeMethod.uiInvokeSnackAction,
            <String, dynamic>{'actionId': actionId},
          );
          expect(invokeResp['invoked'], isTrue);
          expect(actionPressed, isTrue);

          // QuickSearchService.handleUpdateQuickSearch must return cleanly without Get.dialog crash.
          await quickSearchService.handleUpdateQuickSearch(
            MapEntry<String, SearchConfig>('test', SearchConfig()),
          );
        } finally {
          testService.dispose();
          nativeBridgeService = previous;
        }
      },
    );
  });

  group('Phase 2+3 Reader, Details Actions & Download Management', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('jhentai_reader_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test(
      'reader session lifecycle (open, getPageImage, prefetch, saveProgress, toggleBookmark, close)',
      () async {
        final File p1 = File(p.join(tempDir.path, '1.jpg'));
        final File p2 = File(p.join(tempDir.path, '2.png'));
        final File p10 = File(p.join(tempDir.path, '10.webp'));
        final File nonImage = File(p.join(tempDir.path, 'notes.txt'));
        await p1.writeAsBytes(<int>[1, 2, 3]);
        await p2.writeAsBytes(<int>[4, 5, 6]);
        await p10.writeAsBytes(<int>[7, 8, 9]);
        await nonImage.writeAsString('ignore');

        final Map<String, int> savedProgress = <String, int>{};
        final Set<int> storedBookmarks = <int>{1};

        final NativeImageResolver resolver = NativeImageResolver(
          cacheDirectoryProvider: () async => tempDir,
        );
        final NativeReaderSessionManager manager = NativeReaderSessionManager(
          imageResolver: resolver,
          readProgressLoader: (_) async => 0,
          readProgressSaver: (String key, int idx) async {
            savedProgress[key] = idx;
          },
          bookmarkLoader: (_) async => storedBookmarks.toList()..sort(),
          bookmarkToggler: (String _, int idx) async {
            final bool added = storedBookmarks.add(idx);
            if (!added) {
              storedBookmarks.remove(idx);
            }
            return (
              bookmarked: added,
              bookmarks: storedBookmarks.toList()..sort(),
            );
          },
        );

        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_reader_bridge'),
          imageResolver: resolver,
          readerSessionManager: manager,
          customEventSink: (_) async {},
        );

        final Map<String, dynamic> opened = await service.dispatch(
          NativeBridgeMethod.readerOpenSession,
          <String, dynamic>{
            'source': 'local',
            'localPath': tempDir.path,
            'initialIndex': 1,
          },
        );

        final String sessionId = opened['sessionId'] as String;
        expect(opened['totalPages'], 3);
        expect(opened['lastReadIndex'], 1);
        expect(opened['bookmarks'], <int>[1]);
        expect(opened['readSettings'], isA<Map<String, dynamic>>());
        expect(
          (opened['readSettings'] as Map).keys,
          containsAll(<String>[
            'enableTappingToTurnPage',
            'reverseTurnPageDirection',
            'enableKeyboardNavigation',
          ]),
        );

        // Natural sort order: 1.jpg -> 2.png -> 10.webp
        final Map<String, dynamic> page0 = await service.dispatch(
          NativeBridgeMethod.readerGetPageImage,
          <String, dynamic>{'sessionId': sessionId, 'pageIndex': 0},
        );
        expect(page0['filePath'], p1.path);
        expect(page0['mimeType'], 'image/jpeg');
        expect(page0['isSuperResolved'], isFalse);
        expect(page0['isTranslated'], isFalse);

        final Map<String, dynamic> page2 = await service.dispatch(
          NativeBridgeMethod.readerGetPageImage,
          <String, dynamic>{'sessionId': sessionId, 'pageIndex': 2},
        );
        expect(page2['filePath'], p10.path);
        expect(page2['mimeType'], 'image/webp');

        // Out of range throws OUT_OF_RANGE
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.readerGetPageImage,
            <String, dynamic>{'sessionId': sessionId, 'pageIndex': 99},
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'OUT_OF_RANGE',
            ),
          ),
        );

        // Prefetch skips out-of-range indices
        final Map<String, dynamic> prefetch = await service.dispatch(
          NativeBridgeMethod.readerPrefetchPages,
          <String, dynamic>{
            'sessionId': sessionId,
            'pageIndices': <int>[0, 1, 99],
          },
        );
        expect(prefetch['scheduled'], 2);

        // Save progress clamps and persists
        final Map<String, dynamic> prog = await service.dispatch(
          NativeBridgeMethod.readerSaveProgress,
          <String, dynamic>{'sessionId': sessionId, 'pageIndex': 2},
        );
        expect(prog['ok'], isTrue);
        expect(prog['pageIndex'], 2);
        expect(savedProgress.values.single, 2);

        // Toggle bookmark adds then removes
        final Map<String, dynamic> bmAdd = await service.dispatch(
          NativeBridgeMethod.readerToggleBookmark,
          <String, dynamic>{'sessionId': sessionId, 'pageIndex': 2},
        );
        expect(bmAdd['bookmarked'], isTrue);
        expect(bmAdd['bookmarks'], <int>[1, 2]);

        final Map<String, dynamic> bmRemove = await service.dispatch(
          NativeBridgeMethod.readerToggleBookmark,
          <String, dynamic>{'sessionId': sessionId, 'pageIndex': 1},
        );
        expect(bmRemove['bookmarked'], isFalse);
        expect(bmRemove['bookmarks'], <int>[2]);

        // Close session and verify subsequent access fails with SESSION_NOT_FOUND
        final Map<String, dynamic> closed = await service.dispatch(
          NativeBridgeMethod.readerCloseSession,
          <String, dynamic>{'sessionId': sessionId},
        );
        expect(closed['closed'], isTrue);
        expect(manager.activeSessionCount, 0);

        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.readerGetPageImage,
            <String, dynamic>{'sessionId': sessionId, 'pageIndex': 0},
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'SESSION_NOT_FOUND',
            ),
          ),
        );

        service.dispose();
      },
    );

    test(
      'download.searchDownloads, download.getGroups, and validation guards',
      () async {
        final List<LocalGallery> previousLocal = List<LocalGallery>.from(
          localGalleryService.allGalleries,
        );
        localGalleryService.allGalleries = <LocalGallery>[
          LocalGallery(
            title: 'Touhou Scarlet Anthology',
            path: '/local/touhou',
            cover: GalleryImage(url: '', path: null),
          ),
          LocalGallery(
            title: 'Blue Archive Fanbook',
            path: '/local/ba',
            cover: GalleryImage(url: '', path: null),
          ),
        ];

        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_dl_bridge'),
          customEventSink: (_) async {},
        );

        try {
          final Map<String, dynamic> groups = await service.dispatch(
            NativeBridgeMethod.downloadGetGroups,
          );
          expect(groups['galleryGroups'], isA<List>());
          expect(groups['archiveGroups'], isA<List>());
          expect(groups['allGroups'], isA<List>());

          final Map<String, dynamic> searchLocal = await service.dispatch(
            NativeBridgeMethod.downloadSearchDownloads,
            <String, dynamic>{'query': 'touhou scarlet', 'kind': 'local'},
          );
          expect((searchLocal['localGalleries'] as List).length, 1);
          expect(
            (searchLocal['localGalleries'] as List).first['title'],
            'Touhou Scarlet Anthology',
          );
          expect(searchLocal['galleries'], isEmpty);
          expect(searchLocal['archives'], isEmpty);

          // Validation guards for missing required args
          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.downloadPauseGallery,
              const <String, dynamic>{},
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'INVALID_ARGS',
              ),
            ),
          );
          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.detailsPostComment,
              <String, dynamic>{
                'gid': 1,
                'token': '1234567890',
                'content': '   ',
              },
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'INVALID_ARGS',
              ),
            ),
          );
          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.detailsRate,
              <String, dynamic>{'gid': 1, 'token': '1234567890'},
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'INVALID_ARGS',
              ),
            ),
          );
        } finally {
          localGalleryService.allGalleries = previousLocal;
          service.dispose();
        }
      },
    );
  });

  test(
    'native per-page styles round-trip, clear to global, and preserve other pages',
    () async {
      final StyleSetting previous = styleSetting;
      final LogService previousLog = log;
      log = _SilentAppearanceTestLog();
      final _MemoryStyleSetting setting = _MemoryStyleSetting();
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_page_styles'),
        customEventSink: (_) async {},
      );
      styleSetting = setting;
      try {
        Future<Map<String, dynamic>> update(Map<String, dynamic> modes) =>
            service.dispatch(
              NativeBridgeMethod.settingsUpdateDetailedSection,
              <String, dynamic>{
                'section': 'style',
                'values': <String, dynamic>{'pageListMode': modes},
              },
            );
        await update(<String, dynamic>{
          '/desktop_search': 'listWithoutTags',
          '/favorite': 'waterfallFlowSmall',
        });
        expect(service.buildBootstrapState()['pageListMode'], <String, String>{
          '/desktop_search': 'listWithoutTags',
          '/favorite': 'waterfallFlowSmall',
        });
        final StyleSetting reloaded =
            StyleSetting()..applyBeanConfig(setting.toConfigString());
        expect(reloaded.pageListMode['/favorite'], ListMode.waterfallFlowSmall);
        await update(<String, dynamic>{'/desktop_search': 'global'});
        expect(setting.pageListMode.containsKey('/desktop_search'), isFalse);
        expect(setting.pageListMode['/favorite'], ListMode.waterfallFlowSmall);
        await update(<String, dynamic>{'/favorite': null});
        expect(setting.pageListMode, isEmpty);
      } finally {
        service.dispose();
        styleSetting = previous;
        log = previousLog;
      }
    },
  );

  test(
    'iOS sync review rejects an empty selection rather than granting defaults',
    () async {
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_sync_options'),
        customEventSink: (_) async {},
      );
      try {
        await expectLater(
          service.dispatch(NativeBridgeMethod.lanTrustPeer, {
            'peerId': 'test-device',
            'permissions': <String>[],
            'reviewSyncOptions': true,
          }),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'INVALID_ARGS',
            ),
          ),
        );
      } finally {
        service.dispose();
      }
    },
  );

  group('Phase 4 v3 Bridge Handlers', () {
    late Directory logsTempDir;

    setUp(() async {
      logsTempDir = await Directory.systemTemp.createTemp('jhentai_logs_test_');
    });

    tearDown(() async {
      if (await logsTempDir.exists()) {
        await logsTempDir.delete(recursive: true);
      }
    });

    test(
      'account, network, lan, archiveBot, ai, cloud, and detailed settings sections',
      () async {
        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_v3_bridge'),
          v3Handlers: NativeBridgeV3Handlers(
            logsDirectoryProvider: () async => logsTempDir,
          ),
          customEventSink: (_) async {},
        );

        try {
          final Map<String, dynamic> acct = await service.dispatch(
            NativeBridgeMethod.accountGetStatus,
          );
          expect(acct.containsKey('hasLoggedIn'), isTrue);
          expect(acct.containsKey('cookieCount'), isTrue);

          final Map<String, dynamic> cookies = await service.dispatch(
            NativeBridgeMethod.accountGetCookies,
          );
          expect(cookies['cookies'], isA<List>());

          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.accountLoginWithCookies,
              <String, dynamic>{
                'cookies': <Map<String, dynamic>>[
                  <String, dynamic>{'name': 'foo', 'value': 'bar'},
                ],
              },
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'INVALID_COOKIES',
              ),
            ),
          );

          final Map<String, dynamic> proxy = await service.dispatch(
            NativeBridgeMethod.networkGetProxyConfig,
          );
          expect(proxy.containsKey('proxyType'), isTrue);
          expect(proxy.containsKey('enableDomainFronting'), isTrue);

          final Map<String, dynamic> lan = await service.dispatch(
            NativeBridgeMethod.lanGetStatus,
          );
          expect(lan['peers'], isA<List>());
          expect(lan['trustedDevices'], isA<List>());

          final Map<String, dynamic> peerGals = await service.dispatch(
            NativeBridgeMethod.lanFetchPeerGalleries,
            <String, dynamic>{'peerId': 'nonexistent-peer'},
          );
          expect(peerGals['galleries'], isEmpty);

          final Map<String, dynamic> bot = await service.dispatch(
            NativeBridgeMethod.archiveBotGetStatus,
          );
          expect(bot.containsKey('botType'), isTrue);
          expect(bot.containsKey('isReady'), isTrue);

          final Map<String, dynamic> ai = await service.dispatch(
            NativeBridgeMethod.aiGetStatus,
          );
          expect(
            ai.keys,
            containsAll(<String>[
              'inference',
              'imageTranslation',
              'superResolution',
            ]),
          );
          expect(
            (ai['imageTranslation'] as Map).containsKey('translatorApiKey'),
            isFalse,
          );

          final Map<String, dynamic> cloud = await service.dispatch(
            NativeBridgeMethod.cloudGetStatus,
          );
          expect(cloud['configCount'], greaterThan(0));

          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.blockingToggleRule,
              <String, dynamic>{'groupId': 'g1', 'enabled': false},
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'UNSUPPORTED',
              ),
            ),
          );

          for (final String sec in <String>[
            'style',
            'read',
            'download',
            'preference',
            'performance',
            'security',
            'advanced',
            'about',
          ]) {
            final Map<String, dynamic> detailed = await service.dispatch(
              NativeBridgeMethod.settingsGetDetailedSection,
              <String, dynamic>{'section': sec},
            );
            expect(detailed['section'], sec);
            expect(detailed['values'], isA<Map<String, dynamic>>());
          }

          final Map<String, dynamic> dlDetail = await service.dispatch(
            NativeBridgeMethod.settingsGetDetailedSection,
            <String, dynamic>{'section': 'download'},
          );
          expect(
            (dlDetail['values'] as Map).keys,
            containsAll(<String>[
              'downloadOriginalImageByDefault',
              'downloadTaskConcurrency',
              'maximum',
              'periodMs',
              'downloadAllGalleriesOfSamePriority',
              'restoreTasksAutomatically',
              'deleteArchiveFileAfterDownload',
              'archiveDownloadIsolateCount',
            ]),
          );

          final Map<String, dynamic> readDetail = await service.dispatch(
            NativeBridgeMethod.settingsGetDetailedSection,
            <String, dynamic>{'section': 'read'},
          );
          expect(
            (readDetail['values'] as Map).keys,
            containsAll(<String>[
              'readDirection',
              'preloadPageCount',
              'displayFirstPageAlone',
              'enablePageTurnByVolumeKeys',
              'enableDoubleTapToScaleUp',
              'showThumbnails',
              'showStatusInfo',
              'enableTappingToTurnPage',
              'reverseTurnPageDirection',
              'enableKeyboardNavigation',
            ]),
          );

          final Map<String, dynamic> delMissingQs = await service.dispatch(
            NativeBridgeMethod.galleryDeleteQuickSearch,
            <String, dynamic>{'name': 'does-not-exist'},
          );
          expect(delMissingQs['ok'], isFalse);

          // Direct gallery URL deep link
          final Map<String, dynamic> resolved = await service.dispatch(
            NativeBridgeMethod.galleryResolveImagePageUrl,
            <String, dynamic>{
              'url': 'https://e-hentai.org/g/2345678/abcdef1234/',
            },
          );
          expect(resolved['gid'], 2345678);
          expect(resolved['token'], 'abcdef1234');
          expect(resolved['pageIndex'], isNull);
        } finally {
          service.dispose();
        }
      },
    );

    test(
      'logs.listFiles, logs.readFile (truncation + path traversal guard), and logs.clearAll',
      () async {
        final File logFile = File(p.join(logsTempDir.path, 'app.log'));
        await logFile.writeAsString('0123456789ABCDEF');

        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_v3_logs_bridge'),
          v3Handlers: NativeBridgeV3Handlers(
            logsDirectoryProvider: () async => logsTempDir,
          ),
          customEventSink: (_) async {},
        );

        try {
          final Map<String, dynamic> listed = await service.dispatch(
            NativeBridgeMethod.logsListFiles,
          );
          expect((listed['files'] as List).length, 1);
          expect((listed['files'] as List).first['name'], 'app.log');

          final Map<String, dynamic> readTrunc = await service.dispatch(
            NativeBridgeMethod.logsReadFile,
            <String, dynamic>{'path': logFile.path, 'maxBytes': 6},
          );
          expect(readTrunc['truncated'], isTrue);
          expect(readTrunc['content'], 'ABCDEF');

          // Path outside log dir must be rejected with FORBIDDEN
          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.logsReadFile,
              <String, dynamic>{'path': '/etc/hosts'},
            ),
            throwsA(
              isA<PlatformException>().having(
                (e) => e.code,
                'code',
                'FORBIDDEN',
              ),
            ),
          );

          final Map<String, dynamic> cleared = await service.dispatch(
            NativeBridgeMethod.logsClearAll,
          );
          expect(cleared['ok'], isTrue);
          expect(cleared['deletedCount'], 1);

          final Map<String, dynamic> afterClear = await service.dispatch(
            NativeBridgeMethod.logsListFiles,
          );
          expect(afterClear['files'], isEmpty);
        } finally {
          service.dispose();
        }
      },
    );

    test('AI model management & full LAN sharing/handoff RPCs', () async {
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_v4_ai_lan_bridge'),
        v3Handlers: NativeBridgeV3Handlers(
          logsDirectoryProvider: () async => logsTempDir,
        ),
        customEventSink: (_) async {},
      );

      try {
        final Map<String, dynamic> listed = await service.dispatch(
          NativeBridgeMethod.aiListModels,
        );
        final List<dynamic> models = listed['models'] as List<dynamic>;
        expect(models, isNotEmpty);
        final Set<String> areas =
            models.map((m) => (m as Map)['area'].toString()).toSet();
        expect(
          areas,
          containsAll(<String>[
            'ocr',
            'inpaint',
            'superResolution',
            'translation',
          ]),
        );

        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.aiDownloadModel,
            <String, dynamic>{'id': 'nonexistent-model', 'area': 'ocr'},
          ),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'code', 'NOT_FOUND'),
          ),
        );
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.aiDeleteModel,
            <String, dynamic>{'id': 'nonexistent-model', 'area': 'ocr'},
          ),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'code', 'NOT_FOUND'),
          ),
        );

        final Map<String, dynamic> ehDetail = await service.dispatch(
          NativeBridgeMethod.settingsGetDetailedSection,
          <String, dynamic>{'section': 'eh'},
        );
        expect(
          (ehDetail['values'] as Map).containsKey('enableTagTranslation'),
          isTrue,
        );

        final Map<String, dynamic> lanStatus = await service.dispatch(
          NativeBridgeMethod.lanGetStatus,
        );
        expect(
          lanStatus.keys,
          containsAll(<String>[
            'hostRoleEnabled',
            'computeWorkerEnabled',
            'shareDownloads',
            'shareImageCache',
            'shareTranslationResults',
            'shareTranslationCompute',
            'shareOcrCompute',
            'shareLoginState',
            'shareApplicationHistory',
            'shareApplicationSettings',
            'shareReadProgress',
            'pendingPairingRequests',
            'handoffItems',
          ]),
        );

        final Map<String, dynamic> updated = await service
            .dispatch(NativeBridgeMethod.lanUpdateConfig, <String, dynamic>{
              'shareDownloads': false,
              'shareImageCache': true,
              'shareTranslationResults': false,
              'shareTranslationCompute': false,
              'shareOcrCompute': true,
              'shareLoginState': true,
              'shareApplicationHistory': true,
              'shareApplicationSettings': false,
            });
        expect(updated['ok'], isTrue);
        final Map<String, dynamic> nextStatus =
            updated['status'] as Map<String, dynamic>;
        expect(nextStatus['computeWorkerEnabled'], isTrue);
        expect(nextStatus['shareDownloads'], isFalse);
        expect(nextStatus['shareImageCache'], isTrue);
        expect(nextStatus['shareTranslationResults'], isFalse);
        expect(nextStatus['shareTranslationCompute'], isFalse);
        expect(nextStatus['shareOcrCompute'], isTrue);
        expect(nextStatus['shareLoginState'], isTrue);
        expect(nextStatus['shareApplicationHistory'], isTrue);
        expect(nextStatus['shareApplicationSettings'], isFalse);
        expect(nextStatus['shareReadProgress'], isTrue);

        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.lanRespondPairingRequest,
            <String, dynamic>{'requestId': 'missing-req', 'approve': true},
          ),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'code', 'NOT_FOUND'),
          ),
        );

        final Map<String, dynamic> syncResp = await service.dispatch(
          NativeBridgeMethod.lanTriggerHandoffSync,
        );
        expect(syncResp['ok'], isTrue);
        expect(syncResp['syncedCount'], isA<int>());

        // Search history & quick search validation guards
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.galleryDeleteSearchHistoryItem,
            const <String, dynamic>{},
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'INVALID_ARGS',
            ),
          ),
        );
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.gallerySaveQuickSearch,
            <String, dynamic>{'name': '   '},
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'INVALID_ARGS',
            ),
          ),
        );
      } finally {
        service.dispose();
      }
    });
  });
}

// Keep bridge persistence tests isolated from the user's on-disk configuration.
class _MemoryStyleSetting extends StyleSetting {
  @override
  Future<int> saveBeanConfig() async => 1;
}

class _SilentAppearanceTestLog extends LogService {
  @override
  Future<void> debug(Object msg, [bool withStack = false]) async {}
}
