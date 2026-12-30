import 'dart:async';
import 'dart:collection';
import 'dart:io';

// Retain compatibility with stable Flutter SDKs before the Material package split.
// ignore: deprecated_member_use
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart' as dom;
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/search_config.dart';
import 'package:jhentai/src/pages/ranklist/ranklist_page_state.dart';
import 'package:jhentai/src/pages/read/read_page_state.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/local_gallery_service.dart';
import 'package:jhentai/src/service/quick_search_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/model/tag_set.dart';
import 'package:jhentai/src/utils/color_util.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/archive_bot_setting.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:jhentai/src/setting/style_setting.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    try {
      pathService.tempDir.path;
    } on Error {
      pathService.tempDir = await Directory.systemTemp.createTemp(
        'jh_bridge_test_',
      );
    }
  });

  group('LAN host offload', () {
    late Directory cache;
    late _OffloadTrust trust;
    const galleryUrl = 'https://e-hentai.org/g/123/abcdefghij/';

    setUp(() async {
      final wasEnabled = advancedSetting.enableLanSharing.value;
      final wasHost = advancedSetting.lanServerMode.value;
      final previousLog = log;
      log = _OffloadTestLog();
      advancedSetting.enableLanSharing.value = true;
      advancedSetting.lanServerMode.value = false;
      addTearDown(() {
        advancedSetting.enableLanSharing.value = wasEnabled;
        advancedSetting.lanServerMode.value = wasHost;
        log = previousLog;
      });
      cache = await Directory.systemTemp.createTemp('native_offload_test_');
      addTearDown(() => cache.delete(recursive: true));
      trust = _OffloadTrust();
    });

    test('remote download forwards metadata to the selected host', () async {
      final service = NativeBridgeService(
        v3Handlers: NativeBridgeV3Handlers(
          lanRuntime: LanSharingRuntime(trustService: trust),
        ),
      );
      final args = <String, dynamic>{
        'gid': 123,
        'token': 'abcdefghij',
        'galleryUrl': galleryUrl,
        'title': 'Gallery',
        'category': 'Manga',
        'pageCount': 40,
        'uploader': 'reader',
        'publishTime': '2026-01-01',
        'tags': ['language:english'],
        'downloadOriginalImage': true,
        'targetDeviceId': trust.host.deviceId,
      };
      final status = await service.dispatch(
        NativeBridgeMethod.lanGetStatus,
        {},
      );
      expect(status['hasActiveHost'], isTrue);
      expect(status['activeHostName'], 'Mac');
      expect(status['activeHostDeviceId'], trust.host.deviceId);
      expect(status['downloadHostDeviceId'], trust.host.deviceId);
      final reply = await service.dispatch(
        NativeBridgeMethod.lanRemoteDownloadGallery,
        args,
      );
      expect(reply, {'ok': true, 'deviceName': 'Mac'});
      expect(trust.download!.toJson(), Map.of(args)..remove('targetDeviceId'));
      trust.accept = false;
      expect(
        (await service.dispatch(
          NativeBridgeMethod.lanRemoteDownloadGallery,
          args,
        ))['error'],
        'lanDownloadRejected',
      );
      expect(
        (await service.dispatch(NativeBridgeMethod.lanRemoteDownloadGallery, {
          ...args,
          'targetDeviceId': 'offline',
        }))['error'],
        'lanNoDownloadHost',
      );
      expect(
        (await service.dispatch(NativeBridgeMethod.lanRemoteDownloadGallery, {
          ...args,
          'gid': 999,
        }))['error'],
        'lanInvalidGallery',
      );
    });

    test(
      'cache migration deletes only indexed and acknowledged files',
      () async {
        final runtime = LanSharingRuntime(
          trustService: trust,
          imageCacheDirectory: cache.path,
        );
        final service = NativeBridgeService(
          v3Handlers: NativeBridgeV3Handlers(lanRuntime: runtime),
        );
        final image = GalleryImage(url: 'https://example.test/move.jpg');
        final key = normalizedImageCacheKey(image.url);
        final file = File(p.join(cache.path, key))..writeAsBytesSync([1, 2]);
        final orphan = File(p.join(cache.path, 'orphan'))
          ..writeAsBytesSync([3]);
        await runtime.recordImagePage(
          'https://e-hentai.org/s/abcdefghij/123-1',
          image,
        );
        await runtime.recordImagePage(
          'https://e-hentai.org/s/abcdefghij/123-2',
          image,
        );
        trust.accept = false;
        expect(
          await service.dispatch(NativeBridgeMethod.lanMoveCacheToHost, {}),
          {'ok': false, 'message': 'lanCacheMoveFailed'},
        );
        expect(file.readAsBytesSync(), [1, 2]);
        expect(orphan.readAsBytesSync(), [3]);
        trust.accept = true;
        trust.indexedPages.clear();
        expect(
          await service.dispatch(NativeBridgeMethod.lanMoveCacheToHost, {}),
          {'ok': true, 'movedCount': 1},
        );
        expect(trust.indexedPages, [
          '/s/abcdefghij/123-1',
          '/s/abcdefghij/123-2',
        ]);
        expect(file.existsSync(), isFalse);
        expect(orphan.existsSync(), isTrue);
        trust.connected = false;
        expect(
          await service.dispatch(NativeBridgeMethod.lanMoveCacheToHost, {}),
          {'ok': false, 'message': 'lanNoCacheHost'},
        );
      },
    );

    test(
      'online reader uses host first, keeps its pages and skips a slow host',
      () async {
        final runtime = _OffloadReaderRuntime(trust, cache);
        final directCache = Directory(p.join(cache.path, 'direct'));
        final directPages = <String>[];
        final manager = NativeReaderSessionManager(
          lanRuntime: runtime,
          lanImageTimeout: const Duration(milliseconds: 100),
          lanSlowBackoff: const Duration(milliseconds: 300),
          bookmarkLoader: (_) async => [],
          onlineImagePageLoader: (href, _) async {
            directPages.add(href);
            return GalleryImage(
              url: 'https://example.test/${href.split('/').last}.jpg',
            );
          },
          thumbnailPageLoader:
              (_, page) async => DetailPageInfo(
                imageNoFrom: 0,
                imageNoTo: 39,
                imageCount: 40,
                currentPageNo: page,
                pageCount: 1,
                thumbnails: List.generate(
                  40,
                  (i) => GalleryThumbnail(
                    href: 'https://e-hentai.org/s/abcdefghij/123-${i + 1}',
                    thumbUrl: '',
                    isLarge: false,
                  ),
                ),
              ),
          imageResolver: NativeImageResolver(
            cacheDirectoryProvider: () async => directCache,
            downloadFn: (_, target, _) async {
              await File(target).writeAsBytes([1]);
            },
          ),
        );
        final service = NativeBridgeService(readerSessionManager: manager);
        final opened = await service
            .dispatch(NativeBridgeMethod.readerOpenSession, {
              'source': 'online',
              'galleryUrl': galleryUrl,
              'title': 'Gallery',
              'pageCount': 40,
              'initialIndex': 0,
            });
        final session = {'sessionId': opened['sessionId']};
        Future<Map<String, dynamic>> getPage(int index) => service.dispatch(
          NativeBridgeMethod.readerGetPageImage,
          {...session, 'pageIndex': index},
        );

        final first = File((await getPage(0))['filePath'] as String);
        expect((await getPage(0))['filePath'], first.path);
        expect(runtime.requests, [0]);
        expect(first.existsSync(), isTrue);
        expect(directCache.existsSync(), isFalse);
        for (var index = 1; index <= 32; index++) {
          await getPage(index);
        }
        // Reading on must not throw away pages the host already delivered.
        expect(first.existsSync(), isTrue);
        expect((await getPage(0))['filePath'], first.path);
        expect(runtime.requests, hasLength(33));
        expect(directPages, isEmpty);

        runtime.miss = 33;
        expect((await getPage(33))['filePath'], startsWith(directCache.path));
        runtime.delay = Completer<void>();
        final timeout = await getPage(34);
        expect(timeout['filePath'], startsWith(directCache.path));
        expect(directPages, hasLength(2));
        // The host was too slow, so the next page does not wait for it.
        final asked = runtime.requests.length;
        expect((await getPage(36))['filePath'], startsWith(directCache.path));
        expect(runtime.requests, hasLength(asked));
        runtime.delay!.complete();
        await Future<void>.delayed(const Duration(milliseconds: 350));

        runtime.delay = Completer<void>();
        final latePage = getPage(35);
        final closed = expectLater(
          latePage,
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'SESSION_NOT_FOUND',
            ),
          ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(runtime.requests.last, 35);
        expect(
          await service.dispatch(
            NativeBridgeMethod.readerCloseSession,
            session,
          ),
          {'closed': true},
        );
        runtime.delay!.complete();
        await closed;
        expect(first.existsSync(), isTrue);
      },
    );
  });

  group('Online reader retries', () {
    const galleryUrl = 'https://e-hentai.org/g/123/abcdefghij/';
    const href = 'https://e-hentai.org/s/abcdefghij/123-1';
    const primary = 'https://example.test/primary.jpg';
    const backup = 'https://example.test/backup.jpg';
    late Directory cache;

    setUp(() async {
      cache = await Directory.systemTemp.createTemp('native_reader_retry_');
      addTearDown(() => cache.delete(recursive: true));
    });

    Future<(NativeReaderSessionManager, Map<String, dynamic>)> openReader(
      Future<GalleryImage> Function(String, bool, String?) loadPage, {
      NativeImageDownloadFn? download,
      Duration retryDelay = Duration.zero,
    }) async {
      final manager = NativeReaderSessionManager(
        lanRuntime: LanSharingRuntime(
          trustService: _OffloadTrust()..connected = false,
        ),
        bookmarkLoader: (_) async => [],
        readProgressLoader: (_) async => 0,
        retryDelay: retryDelay,
        onlineImagePageWithReloadLoader: loadPage,
        thumbnailPageLoader:
            (_, page) async => DetailPageInfo(
              imageNoFrom: 0,
              imageNoTo: 0,
              imageCount: 1,
              currentPageNo: page,
              pageCount: 1,
              thumbnails: [
                GalleryThumbnail(href: href, thumbUrl: '', isLarge: false),
              ],
            ),
        imageResolver: NativeImageResolver(
          cacheDirectoryProvider: () async => cache,
          downloadedImagePathLookup: (_, _) async => null,
          downloadFn:
              download ??
              (_, path, _) async {
                await File(path).writeAsBytes([1]);
              },
        ),
      );
      final opened = await manager.openSession({
        'source': 'online',
        'galleryUrl': galleryUrl,
        'title': 'Gallery',
        'pageCount': 1,
        'initialIndex': 0,
      });
      final args = <String, dynamic>{
        'sessionId': opened['sessionId'],
        'pageIndex': 0,
      };
      return (manager, args);
    }

    test('foreground reads join the page prefetch and reuse its file', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      var pageRequests = 0;
      var downloads = 0;
      final (manager, args) = await openReader(
        (_, _, _) async {
          if (++pageRequests == 1) {
            started.complete();
          }
          await release.future;
          return GalleryImage(url: primary, width: 1280, height: 1800);
        },
        download: (_, path, _) async {
          downloads++;
          await File(path).writeAsBytes([1]);
        },
      );

      await manager.prefetchPages({...args, 'pageIndices': [0]});
      await started.future;
      final foreground = manager.getPageImage(args);
      release.complete();
      final page = await foreground;
      expect(await manager.getPageImage(args), page);
      expect(page['width'], 1280);
      expect((pageRequests, downloads), (1, 1));

      await File(page['filePath'] as String).delete();
      await manager.getPageImage(args);
      expect((pageRequests, downloads), (2, 2));
    });

    test('a page href from gallery previews skips thumbnail discovery', () async {
      final manager = NativeReaderSessionManager(
        imageResolver: NativeImageResolver(
          cacheDirectoryProvider: () async => cache,
          downloadedImagePathLookup: (_, _) async => null,
          downloadFn: (_, path, _) => File(path).writeAsBytes([1]),
        ),
        lanRuntime: LanSharingRuntime(
          trustService: _OffloadTrust()..connected = false,
        ),
        bookmarkLoader: (_) async => [],
        thumbnailPageLoader: (_, _) async => throw StateError('Already known'),
        onlineImagePageLoader: (resolvedHref, _) async {
          expect(resolvedHref, href);
          return GalleryImage(url: primary);
        },
      );
      final opened = await manager.openSession({
        'source': 'online',
        'galleryUrl': galleryUrl,
        'gid': 123,
        'title': 'Gallery',
        'pageCount': 1,
        'initialIndex': 0,
        'pageHrefs': {'0': href},
      });
      final page = await manager.getPageImage({
        'sessionId': opened['sessionId'],
        'pageIndex': 0,
      });
      expect(page['imageUrl'], primary);
    });

    test(
      'download failure switches nodes and saves the new reload key',
      () async {
        final attempts = <(bool, String?)>[];
        final downloads = <String>[];
        final (manager, args) = await openReader(
          (pageHref, refresh, key) async {
            expect(pageHref, href);
            attempts.add((refresh, key));
            return switch (key) {
              null => GalleryImage(url: primary, reloadKey: 'primary-key'),
              'primary-key' => GalleryImage(
                url: backup,
                reloadKey: 'backup-key',
              ),
              _ => GalleryImage(url: backup),
            };
          },
          download: (url, path, _) async {
            downloads.add(url);
            if (url == primary) {
              throw const FileSystemException('Primary failed');
            }
            await File(path).writeAsBytes([2]);
          },
        );

        final page = await manager.getPageImage(args);
        expect(page['imageUrl'], backup);
        expect(File(page['filePath'] as String).readAsBytesSync(), [2]);
        expect(downloads, [primary, backup]);
        expect(attempts, [(false, null), (true, 'primary-key')]);

        attempts.clear();
        await manager.getPageImage({...args, 'forceRefresh': true});
        expect(attempts, [(true, 'backup-key')]);
      },
    );

    test('manual refresh uses the stored key on its first attempt', () async {
      final attempts = <(bool, String?)>[];
      final (manager, args) = await openReader((_, refresh, key) async {
        attempts.add((refresh, key));
        return GalleryImage(
          url: key == 'primary-key' ? backup : primary,
          reloadKey: 'primary-key',
        );
      });

      expect((await manager.getPageImage(args))['imageUrl'], primary);
      attempts.clear();
      final page = await manager.getPageImage({...args, 'forceRefresh': true});
      expect(page['imageUrl'], backup);
      expect(attempts, [(true, 'primary-key')]);
    });

    test('rethrows the last failure after three attempts', () async {
      final attempts = <(bool, String?)>[];
      final failure = StateError('Last node failed');
      final (manager, args) = await openReader((_, refresh, key) async {
        attempts.add((refresh, key));
        if (attempts.length == 1) {
          throw const FormatException('Invalid page');
        }
        return GalleryImage(url: primary, reloadKey: 'another-node');
      }, download: (_, _, _) async => throw failure);

      await expectLater(manager.getPageImage(args), throwsA(same(failure)));
      expect(attempts, [(false, null), (true, null), (true, 'another-node')]);
    });

    test('closing during backoff stops the next attempt', () async {
      final firstAttempt = Completer<void>();
      var attempts = 0;
      final (manager, args) = await openReader((_, _, _) async {
        attempts++;
        if (attempts == 1) {
          firstAttempt.complete();
        }
        throw const FormatException('Invalid page');
      }, retryDelay: const Duration(milliseconds: 25));
      final result = expectLater(
        manager.getPageImage(args),
        throwsA(
          isA<PlatformException>().having(
            (error) => error.code,
            'code',
            'SESSION_NOT_FOUND',
          ),
        ),
      );
      await firstAttempt.future;
      await Future<void>.delayed(Duration.zero);
      manager.closeSession(args);
      await result;
      expect(attempts, 1);
    });
  });

  test(
    'bookmarks.listGalleries groups active pages, enriches launch data and sorts recency',
    () async {
      final old = DateTime.utc(2026, 1, 1);
      final recent = DateTime.utc(2026, 2, 1);
      ReaderBookmark bookmark(
        String key,
        int index,
        DateTime date, {
        bool deleted = false,
      }) => ReaderBookmark(
        galleryKey: key,
        pageIndex: index,
        createdAt: old,
        updatedAt: date,
        deletedAt: deleted ? date : null,
      );
      final service = NativeBridgeService(
        v3Handlers: NativeBridgeV3Handlers(
          bookmarkRowsLoader:
              () async => [
                bookmark('gid:12', 44, recent),
                bookmark('https://e-hentai.org/g/12/abcdef1234/', 11, old),
                bookmark('https://exhentai.org/g/12/abcdef1234/', 11, old),
                bookmark('https://e-hentai.org/g/12/abcdef1234/', 99, old),
                bookmark('gid:12', 99, recent, deleted: true),
                bookmark('/book/00 cover.jpg', 0, old),
                bookmark('gid:13', 0, old, deleted: true),
              ],
          bookmarkMetadataLoader:
              (key) async =>
                  key.startsWith('gid:')
                      ? <String, dynamic>{
                        'gid': 12,
                        'token': 'abcdef1234',
                        'title': 'Saved gallery',
                        'source': 'downloaded',
                        'coverPath': '/cover.jpg',
                      }
                      : <String, dynamic>{
                        'source': 'local',
                        'localPath': '/book',
                        'title': 'Local book',
                      },
        ),
      );
      final result = await service.dispatch(
        NativeBridgeMethod.bookmarksListGalleries,
        {},
      );
      final galleries = result['galleries'] as List;
      expect(galleries, hasLength(2));
      expect(galleries.first['galleryKey'], 'gid:12');
      expect(galleries.first['pageIndices'], [11, 44]);
      expect(galleries.first['latestPageIndex'], 44);
      expect(galleries.first['coverPath'], '/cover.jpg');
      expect(galleries.first['token'], 'abcdef1234');
      expect(galleries.last['source'], 'local');
    },
  );

  test(
    'native translation bounds preserve line order and clamp pixel edges',
    () {
      final blocks = NativeReaderSessionManager.normalizedTranslationBlocks(
        const ImageTranslationResult(
          status: ImageTranslationStatus.success,
          imageWidth: 100,
          imageHeight: 200,
          mergeTextBlocks: false,
          translatedText: 'First\nSecond',
          blocks: [
            RecognizedTextBlock(
              text: '原文',
              confidence: 1,
              left: 10,
              top: 20,
              width: 20,
              height: 15,
            ),
            RecognizedTextBlock(
              text: '原文',
              confidence: 1,
              left: 90,
              top: 180,
              width: 15,
              height: 25,
            ),
          ],
        ),
      );
      expect(blocks.map((block) => block['text']), ['First', 'Second']);
      expect(blocks.first['x'], closeTo(.02, .001));
      expect(blocks.first['y'], closeTo(.07, .001));
      expect(
        (blocks.last['x'] as double) + (blocks.last['width'] as double),
        1,
      );
      expect(
        (blocks.last['y'] as double) + (blocks.last['height'] as double),
        1,
      );
    },
  );

  test(
    'reader thumbnails calibrate account page size and coalesce concurrent sprite metadata requests',
    () async {
      final requests = <int>[];
      final manager = NativeReaderSessionManager(
        imageResolver: NativeImageResolver(),
        bookmarkLoader: (_) async => [],
        thumbnailPageLoader: (url, page) async {
          requests.add(page);
          await Future<void>.delayed(Duration.zero);
          return DetailPageInfo(
            imageNoFrom: page * 20,
            imageNoTo: page * 20 + 19,
            imageCount: 65,
            currentPageNo: page,
            pageCount: 4,
            thumbnails: List.generate(
              20,
              (index) => GalleryThumbnail(
                href:
                    'https://e-hentai.org/s/abcdef1234/12-${page * 20 + index + 1}',
                thumbUrl: 'https://example.test/sprite-$page.jpg',
                isLarge: false,
                thumbWidth: 100,
                thumbHeight: 150,
                offSet: index * 100.0,
              ),
            ),
          );
        },
      );
      final opened = await manager.openSession(<String, dynamic>{
        'source': 'online',
        'galleryUrl': 'https://e-hentai.org/g/12/abcdef1234/',
        'title': 'Book',
        'pageCount': 65,
      });
      final args = <String, dynamic>{
        'sessionId': opened['sessionId'],
        'startIndex': 39,
        'count': 20,
      };
      final results = await Future.wait([
        manager.getThumbnails(args),
        manager.getThumbnails(args),
      ]);
      expect(requests, [0, 1, 2]);
      final thumbnails = results.first['thumbnails'] as List;
      expect(thumbnails.first['pageIndex'], 39);
      expect(thumbnails.last['pageIndex'], 58);
      expect(thumbnails.first['thumbnail']['offset'], 1900.0);
      expect(thumbnails.first['thumbnail']['thumbWidth'], 100.0);
      expect(thumbnails.first['localPath'], isNull);
      await manager.getThumbnails(args);
      expect(requests, [0, 1, 2]);
      manager.closeSession(<String, dynamic>{'sessionId': opened['sessionId']});
    },
  );

  test('reader reuses launch thumbnails and loads only the missing detail page', () async {
    final requests = <int>[];
    final manager = NativeReaderSessionManager(
      imageResolver: NativeImageResolver(),
      bookmarkLoader: (_) async => [],
      thumbnailPageLoader: (_, page) async {
        requests.add(page);
        return DetailPageInfo(
          imageNoFrom: 2, imageNoTo: 2, imageCount: 3, currentPageNo: 2, pageCount: 2,
          thumbnails: [GalleryThumbnail(
            href: 'https://e-hentai.org/s/abcdef1234/12-3',
            thumbUrl: 'https://ehgt.org/third.jpg', isLarge: true,
          )],
        );
      },
    );
    final opened = await manager.openSession({
      'source': 'online', 'gid': 12, 'title': 'Gallery', 'pageCount': 3,
      'galleryUrl': 'https://e-hentai.org/g/12/abcdef1234/',
      'initialIndex': 0, 'thumbnailsPerPage': 2,
      'pageHrefs': {
        '0': 'https://e-hentai.org/s/abcdef1234/12-1',
        '1': 'https://e-hentai.org/s/abcdef1234/12-2',
        '2': 'https://e-hentai.org/s/abcdef1234/999-3',
      },
      'thumbnailPreviews': {
        '0': {'thumbUrl': 'https://ehgt.org/sprite.jpg', 'isLarge': false, 'thumbWidth': 100, 'thumbHeight': 150, 'offset': 0},
        '1': {'thumbUrl': 'https://ehgt.org/sprite.jpg', 'isLarge': false, 'thumbWidth': 100, 'thumbHeight': 150, 'offset': 100},
        '2': {'thumbUrl': 'https://ehgt.org/wrong.jpg', 'isLarge': true},
      },
    });
    final args = {'sessionId': opened['sessionId'], 'startIndex': 0};
    final seeded = (await manager.getThumbnails({...args, 'count': 2}))['thumbnails'] as List;
    expect(requests, isEmpty);
    expect(seeded.last['thumbnail']['offset'], 100.0);

    final all = (await manager.getThumbnails({...args, 'count': 3}))['thumbnails'] as List;
    expect(requests, [1]);
    expect(all.last['thumbnail']['thumbUrl'], 'https://ehgt.org/third.jpg');
    manager.closeSession(args);
  });

  test('reader starts Flutter online mode with the detail thumbnails', () {
    final preview = GalleryThumbnail(
      href: 'https://e-hentai.org/s/abcdef1234/12-1',
      thumbUrl: 'https://ehgt.org/first.jpg',
      isLarge: true,
    );
    final state = ReadPageState(ReadPageInfo(
      mode: ReadMode.online,
      galleryTitle: 'Gallery',
      initialIndex: 0,
      pageCount: 3,
      readProgressRecordStorageKey: '12',
      useSuperResolution: false,
      initialThumbnails: [preview],
      thumbnailsPerPage: 20,
    ));
    expect(state.thumbnails, [preview, null, null]);
    expect(state.thumbnailsCountPerPage, 20);
  });

  test('reader prefetch limits concurrent work and replaces queued pages after a jump', () async {
    final cache = await Directory.systemTemp.createTemp('jh-reader-prefetch');
    addTearDown(() => cache.delete(recursive: true));
    final requests = <int, Completer<GalleryImage>>{};
    final fifthStarted = Completer<void>();
    final manager = NativeReaderSessionManager(
      bookmarkLoader: (_) async => [],
      lanRuntime: LanSharingRuntime(imageCacheResolver: (_) async => null),
      imageResolver: NativeImageResolver(
        cacheDirectoryProvider: () async => cache,
        downloadedImagePathLookup: (_, _) async => null,
        downloadFn: (_, target, _) async { await File(target).writeAsBytes([1]); },
      ),
      onlineImagePageLoader: (href, _) {
        final page = int.parse(href.split('-').last) - 1;
        if (page == 5) fifthStarted.complete();
        return (requests[page] = Completer<GalleryImage>()).future;
      },
    );
    final opened = await manager.openSession({
      'source': 'online', 'gid': 12, 'title': 'Gallery', 'pageCount': 10,
      'galleryUrl': 'https://e-hentai.org/g/12/abcdef1234/', 'initialIndex': 0,
      'pageHrefs': {for (var i = 0; i < 10; i++) '$i': 'https://e-hentai.org/s/abcdef1234/12-${i + 1}'},
    });
    final args = {'sessionId': opened['sessionId']};
    addTearDown(() => manager.closeSession(args));
    await manager.prefetchPages({...args, 'pageIndices': [1, 2, 3]});
    await Future<void>.delayed(Duration.zero);
    expect(requests.keys, [1, 2]);
    final visible = manager.getPageImage({...args, 'pageIndex': 1});
    await manager.prefetchPages({...args, 'pageIndices': [5]});
    requests[1]!.complete(GalleryImage(url: 'https://ehgt.org/first.jpg'));
    await visible;
    await fifthStarted.future;
    expect(requests.keys, [1, 2, 5]);
    final remaining = [2, 5].map((page) => manager.getPageImage({...args, 'pageIndex': page})).toList();
    for (final page in [2, 5]) {
      requests[page]!.complete(GalleryImage(url: 'https://ehgt.org/$page.jpg'));
    }
    await Future.wait(remaining);
  });

  test('online prefetch surrounds the current page and follows a jump', () async {
    final cache = await Directory.systemTemp.createTemp('jh-reader-around');
    addTearDown(() => cache.delete(recursive: true));
    final lookups = <int>[];
    final images = <int>[];
    final blocked = <Completer<void>>[];
    var block = false;
    final manager = NativeReaderSessionManager(
      bookmarkLoader: (_) async => [],
      lanRuntime: LanSharingRuntime(imageCacheResolver: (_) async => null),
      imageResolver: NativeImageResolver(
        cacheDirectoryProvider: () async => cache,
        downloadedImagePathLookup: (_, _) async => null,
        downloadFn: (url, target, _) async {
          images.add(int.parse(url.split('/').last.split('.').first));
          if (block) {
            final gate = Completer<void>();
            blocked.add(gate);
            await gate.future;
          }
          await File(target).writeAsBytes([1]);
        },
      ),
      onlineImagePageLoader: (href, _) async {
        final page = int.parse(href.split('-').last) - 1;
        lookups.add(page);
        return GalleryImage(url: 'https://ehgt.org/$page.jpg');
      },
    );
    final opened = await manager.openSession({
      'source': 'online', 'gid': 12, 'title': 'Gallery', 'pageCount': 100,
      'galleryUrl': 'https://e-hentai.org/g/12/abcdef1234/', 'initialIndex': 0,
      'pageHrefs': {for (var i = 0; i < 100; i++) '$i': 'https://e-hentai.org/s/abcdef1234/12-${i + 1}'},
    });
    final args = {'sessionId': opened['sessionId']};
    addTearDown(() => manager.closeSession(args));
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 200 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(done(), isTrue);
    }

    await manager.prefetchPages({...args, 'pageIndices': [21, 22, 23], 'currentPage': 20});
    await until(() => images.length == 6 && lookups.length == 12);
    expect(images.toSet(), {17, 18, 19, 21, 22, 23});
    // Eight pages ahead and four behind, each looked up only once.
    expect(lookups.toSet(), {for (var i = 16; i <= 28; i++) if (i != 20) i});

    // Showing a page looked up ahead only loads the image.
    await manager.getPageImage({...args, 'pageIndex': 26});
    expect(images.last, 26);
    expect(lookups, hasLength(12));

    // Old downloads neither hold up the new position nor pull more along.
    block = true;
    images.clear();
    await manager.prefetchPages({...args, 'pageIndices': [51, 52, 53], 'currentPage': 50});
    await until(() => images.length == 2);
    await manager.prefetchPages({...args, 'pageIndices': [81, 82, 83], 'currentPage': 80});
    await until(() => images.length == 4);
    expect(images.toSet(), {51, 49, 81, 79});
    block = false;
    for (final gate in blocked) {
      gate.complete();
    }
    await until(() => images.length == 8);
    expect(images.skip(4).toSet(), {82, 78, 83, 77});
  });

  group('LAN reader queue', () {
    const url = 'https://e-hentai.org/g/12/abcdef1234/';
    Future<(NativeReaderSessionManager, Map<String, dynamic>)> open({
      Future<GalleryImage?> Function(int page)? page,
      Future<List<int>?> Function(int page)? thumbnail,
    }) async {
      final manager = NativeReaderSessionManager(
        imageResolver: NativeImageResolver(
          cacheDirectoryProvider: () async => Directory.systemTemp,
        ),
        readProgressLoader: (_) async => 0,
        bookmarkLoader: (_) async => [],
        lanManifestLoader:
            ({required galleryUrl, sourceDeviceId}) async =>
                const LanGalleryManifest(
                  galleryUrl: url,
                  pageCount: 100,
                  thumbnailsCountPerPage: 40,
                  pages: [],
                ),
        lanPageLoader:
            (
              href, {
              galleryUrl,
              pageIndex,
              sourceDeviceId,
              returnLocalPath = false,
            }) => page!(pageIndex!),
        lanThumbnailLoader:
            ({
              required galleryUrl,
              required pageIndex,
              required sourceDeviceId,
            }) => thumbnail!(pageIndex),
      );
      final opened = await manager.openSession({
        'source': 'lan',
        'gid': 12,
        'title': 'Peer gallery',
        'galleryUrl': url,
        'sourceDeviceId': 'peer',
      });
      final args = <String, dynamic>{'sessionId': opened['sessionId']};
      addTearDown(() => manager.closeSession(args));
      return (manager, args);
    }

    test('a jump cancels distant prefetches but not adjacent ones', () async {
      final started = <int>[];
      final cancelled = <int>[];
      final (manager, args) = await open(
        page: (page) {
          started.add(page);
          final done = Completer<GalleryImage?>();
          LanRequestOptions.current.cancellation!.addListener(() {
            cancelled.add(page);
            done.complete(null);
          });
          return done.future;
        },
      );
      await manager.prefetchPages({
        ...args,
        'pageIndices': [6, 4, 7, 3],
        'currentPage': 5,
      });
      await pumpEventQueue();
      expect(started, [6, 4]);

      // One page on: 4 left the plan, yet it is still next to the reader.
      await manager.prefetchPages({
        ...args,
        'pageIndices': [7, 5, 8],
        'currentPage': 6,
      });
      await pumpEventQueue();
      expect(cancelled, isEmpty);

      await manager.prefetchPages({
        ...args,
        'pageIndices': [51, 49, 52],
        'currentPage': 50,
      });
      await pumpEventQueue();
      expect(cancelled, unorderedEquals([6, 4]));
      expect(started, [6, 4, 51, 49]);
    });

    test('previews come from the peer and skip missing pages', () async {
      final asked = <int>[];
      final (manager, args) = await open(
        thumbnail: (page) async {
          asked.add(page);
          if (page == 8) throw StateError('unreadable');
          return page == 9 ? null : [page];
        },
      );
      final result = await manager.getLanThumbnails({
        ...args,
        'pageIndices': [10, 9, 8, 7, 500, -1],
      });
      expect(asked, [10, 9, 8, 7]);
      expect(result['thumbnails'], [
        {'pageIndex': 10, 'imageBase64': 'Cg=='},
        {'pageIndex': 7, 'imageBase64': 'Bw=='},
      ]);
    });
  });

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
        expect((gMap['tags'] as List).first['translatedNamespace'], '作者');
        expect((gMap['tags'] as List).first['tagName'], '测试作者');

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
          ((dMap['tags'] as Map)['artist'] as List).first['translatedNamespace'],
          '作者',
        );
        expect(
          ((dMap['tags'] as Map)['artist'] as List).first['tagName'],
          '测试作者',
        );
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
    test('concurrent Flutter activations share window preparation and mount',
        () async {
      final prepare = Completer<void>();
      final prepareStarted = Completer<void>();
      final mount = Completer<void>();
      final mountStarted = Completer<void>();
      int preparations = 0;
      int mounts = 0;
      final service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_ui_activation'),
      );
      Future<Map<String, dynamic>> activateFlutter() => service.dispatch(
            NativeBridgeMethod.appSetNativeMode,
            <String, dynamic>{'enabled': false},
          );
      late Future<Map<String, dynamic>> reentrantActivation;
      service.initialize(
        nativeMode: true,
        prepareFlutterWindowCallback: () {
          preparations++;
          if (preparations == 1) {
            reentrantActivation = activateFlutter();
            prepareStarted.complete();
          }
          return prepare.future;
        },
        mountFlutterUiCallback: () {
          mounts++;
          mountStarted.complete();
          return mount.future;
        },
      );

      final first = activateFlutter();
      final duplicate = activateFlutter();
      await prepareStarted.future;
      expect(preparations, 1);
      expect(mounts, 0);
      prepare.complete();
      await mountStarted.future;
      final whileMounting = activateFlutter();
      expect(preparations, 1);
      expect(mounts, 1);
      mount.complete();

      for (final result in await Future.wait([
        first,
        duplicate,
        reentrantActivation,
        whileMounting,
      ])) {
        expect(result['nativeMode'], isFalse);
        expect(result['flutterUiMounted'], isTrue);
      }
      await activateFlutter();
      expect(preparations, 1);
      expect(mounts, 1);
    });

    test('native mode skips a pending Flutter mount and permits a later retry',
        () async {
      final prepare = Completer<void>();
      final prepareStarted = Completer<void>();
      int preparations = 0;
      int mounts = 0;
      final service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_ui_activation_retry'),
      );
      service.initialize(
        nativeMode: true,
        prepareFlutterWindowCallback: () {
          preparations++;
          if (!prepareStarted.isCompleted) {
            prepareStarted.complete();
          }
          return prepare.future;
        },
        mountFlutterUiCallback: () async {
          mounts++;
        },
      );

      Future<Map<String, dynamic>> setMode(bool enabled) => service.dispatch(
            NativeBridgeMethod.appSetNativeMode,
            <String, dynamic>{'enabled': enabled},
          );

      final pending = setMode(false);
      await prepareStarted.future;
      await setMode(true);
      prepare.complete();
      expect((await pending)['nativeMode'], isTrue);
      expect(mounts, 0);

      expect((await setMode(false))['flutterUiMounted'], isTrue);
      expect(preparations, 2);
      expect(mounts, 1);
    });

    test(
      'bootstrap state, engine.ready emission, lazy Flutter mount, and unknown RPC',
      () async {
        final List<Map<String, dynamic>> events = <Map<String, dynamic>>[];
        final List<String> flutterActivations = <String>[];

        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_native_bridge'),
          customEventSink: (Map<String, dynamic> event) async {
            events.add(event);
          },
        );

        service.initialize(
          nativeMode: true,
          flutterUiMounted: false,
          prepareFlutterWindowCallback: () async {
            flutterActivations.add('prepare');
          },
          mountFlutterUiCallback: () async {
            flutterActivations.add('mount');
          },
        );

        final Map<String, dynamic> preReady = await service.dispatch(
          NativeBridgeMethod.appGetBootstrapState,
        );
        expect(preReady['protocolVersion'], kNativeBridgeProtocolVersion);
        expect(preReady['ready'], isFalse);
        expect(preReady['nativeMode'], isTrue);
        expect(flutterActivations, isEmpty);
        expect(preReady['pageListMode'], isA<Map>());
        expect(preReady['favoriteTagNames'], isA<List>());
        expect((preReady['favoriteTagNames'] as List).length, 10);

        service.markEngineReady();
        expect(events, hasLength(1));
        expect(events.first['type'], NativeBridgeEvent.engineReady);
        expect(events.first['payload']['ready'], isTrue);

        final Map<String, ListMode> originalPageModes =
            Map<String, ListMode>.from(styleSetting.nativePageListMode);
        try {
          styleSetting.nativePageListMode['/desktop_search'] =
              ListMode.listWithoutTags;
          await Future<void>.delayed(Duration.zero);
          expect(events.last['type'], NativeBridgeEvent.settingsChanged);
          expect(events.last['payload']['key'], 'pageListMode');
          expect(
            events
                .last['payload']['bootstrapState']['pageListMode']['/desktop_search'],
            'listWithoutTags',
          );
          styleSetting.nativePageListMode.remove('/desktop_search');
          await Future<void>.delayed(Duration.zero);
          expect(
            (events.last['payload']['bootstrapState']['pageListMode'] as Map)
                .containsKey('/desktop_search'),
            isFalse,
          );
        } finally {
          styleSetting.nativePageListMode.value = originalPageModes;
        }

        final Map<String, dynamic> modeResp = await service.dispatch(
          NativeBridgeMethod.appSetNativeMode,
          <String, dynamic>{'enabled': false},
        );
        expect(modeResp['nativeMode'], isFalse);
        expect(modeResp['flutterUiMounted'], isTrue);
        expect(flutterActivations, <String>['prepare', 'mount']);

        await service.dispatch(
          NativeBridgeMethod.appSetNativeMode,
          <String, dynamic>{'enabled': true},
        );
        expect(service.isNativeMode, isTrue);
        expect(flutterActivations, <String>['prepare', 'mount']);

        final Map<String, dynamic> restoredMode = await service.dispatch(
          NativeBridgeMethod.appSetNativeMode,
          <String, dynamic>{'enabled': false},
        );
        expect(restoredMode['nativeMode'], isFalse);
        expect(restoredMode['flutterUiMounted'], isTrue);
        expect(flutterActivations, <String>['prepare', 'mount', 'prepare']);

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
      'app.setAppleVisualStyle distinguishes Apple Flutter (preferNativeUI: false) from Classic Flutter',
      () async {
        final bool origApple = styleSetting.appleVisualStyle.value;
        final bool origPreferNative = styleSetting.preferNativeAppleUI.value;
        final LogService previousLog = log;
        final LocalConfigService previousConfig = localConfigService;
        log = _NoopDebugLog();
        localConfigService = _NoopLocalConfigService();
        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_apple_flutter_mode'),
        )..initialize(nativeMode: true);

        try {
          final Map<String, dynamic> appleFlutterResp = await service.dispatch(
            NativeBridgeMethod.appSetAppleVisualStyle,
            <String, dynamic>{'enabled': true, 'preferNativeUI': false},
          );
          expect(appleFlutterResp['appleVisualStyle'], isTrue);
          expect(appleFlutterResp['preferNativeAppleUI'], isFalse);
          expect(appleFlutterResp['useNativeAppleUI'], isFalse);
          expect(styleSetting.appleVisualStyle.value, isTrue);
          expect(styleSetting.preferNativeAppleUI.value, isFalse);
          expect(styleSetting.shouldUseNativeAppleUI, isFalse);
          expect(ThemeConfig.appleVisualStyleEnabled, isTrue);

          final Map<String, dynamic> classicFlutterResp = await service.dispatch(
            NativeBridgeMethod.appSetAppleVisualStyle,
            <String, dynamic>{'enabled': false, 'preferNativeUI': false},
          );
          expect(classicFlutterResp['appleVisualStyle'], isFalse);
          expect(classicFlutterResp['preferNativeAppleUI'], isFalse);
          expect(classicFlutterResp['useNativeAppleUI'], isFalse);
          expect(ThemeConfig.appleVisualStyleEnabled, isFalse);

          await styleSetting.saveUiPresentationMode(
            appleVisualStyle: true,
            preferNativeAppleUI: true,
          );
          final Map<String, dynamic> boot = await service.dispatch(
            NativeBridgeMethod.appGetBootstrapState,
          );
          expect(boot['appleVisualStyle'], isTrue);
          expect(boot['preferNativeAppleUI'], isTrue);
          expect(boot.containsKey('useNativeAppleUI'), isTrue);
        } finally {
          await styleSetting.saveUiPresentationMode(
            appleVisualStyle: origApple,
            preferNativeAppleUI: origPreferNative,
          );
          log = previousLog;
          localConfigService = previousConfig;
          service.dispose();
        }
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
      'LAN reader opens from the selected peer, even with no thumbnail manifest entries',
      () async {
        const url = 'https://exhentai.org/g/12/abcdef1234/';
        final pageFile = await File(
          p.join(tempDir.path, 'page.jpg'),
        ).writeAsString('peer page');
        final pendingPage = Completer<GalleryImage?>();
        final pageRequested = Completer<void>();
        final manager = NativeReaderSessionManager(
          imageResolver: NativeImageResolver(
            cacheDirectoryProvider: () async => tempDir,
          ),
          readProgressLoader: (_) async => 0,
          bookmarkLoader: (_) async => [],
          thumbnailPageLoader:
              (_, _) async => throw StateError('unexpected internet request'),
          lanManifestLoader: ({required galleryUrl, sourceDeviceId}) async {
            expect(galleryUrl, url);
            expect(sourceDeviceId, 'authenticated-peer');
            return const LanGalleryManifest(
              galleryUrl: url,
              pageCount: 2,
              thumbnailsCountPerPage: 40,
              pages: [],
            );
          },
          lanPageLoader: (
            href, {
            galleryUrl,
            pageIndex,
            sourceDeviceId,
            returnLocalPath = false,
          }) async {
            expect(href, '');
            expect(galleryUrl, url);
            expect(sourceDeviceId, 'authenticated-peer');
            expect(returnLocalPath, isTrue);
            if (pageIndex == 1) {
              pageRequested.complete();
              return pendingPage.future;
            }
            return GalleryImage(
              url: 'https://example.test/1.jpg',
              path: pageFile.path,
            );
          },
        );
        final opened = await manager.openSession({
          'source': 'lan',
          'gid': 12,
          'title': 'Peer gallery',
          'galleryUrl': url,
          'sourceDeviceId': 'authenticated-peer',
        });
        expect(opened['totalPages'], 2);
        final args = {'sessionId': opened['sessionId']};
        final page = await manager.getPageImage({...args, 'pageIndex': 0});
        expect(page['filePath'], pageFile.path);
        expect(page['source'], 'lan');
        final thumbnail = await manager.getThumbnails(args);
        expect(
          (thumbnail['thumbnails'] as List).single['localPath'],
          pageFile.path,
        );
        final late = manager.getPageImage({
          ...args,
          'pageIndex': 1,
          'preferTranslation': true,
        });
        final closed = expectLater(
          late,
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'SESSION_NOT_FOUND',
            ),
          ),
        );
        await pageRequested.future;
        manager.closeSession(args);
        pendingPage.complete(
          GalleryImage(url: 'https://example.test/2.jpg', path: pageFile.path),
        );
        await closed;
      },
    );

    test(
      'native translation reports failures, returns a repaired file, and cancels active work on close',
      () async {
        final original = await File(
          p.join(tempDir.path, 'page.jpg'),
        ).writeAsString('source');
        final translation = _FixtureTranslation();
        final repair = _FixtureInpainting();
        final manager = NativeReaderSessionManager(
          imageResolver: NativeImageResolver(
            cacheDirectoryProvider: () async => tempDir,
          ),
          translationService: translation,
          inpaintingService: repair,
          bookmarkLoader: (_) async => [],
        );
        final opened = await manager.openSession({
          'source': 'local',
          'localPath': tempDir.path,
        });
        final args = {
          'sessionId': opened['sessionId'],
          'pageIndex': 0,
          'preferTranslation': true,
        };
        for (final code in [
          'OCR_NOT_CONFIGURED',
          'TRANSLATOR_NOT_CONFIGURED',
          'TRANSLATION_NOT_INSTALLED',
          'TRANSLATION_UNAVAILABLE',
          'TRANSLATION_TIMEOUT',
        ]) {
          translation.result = ImageTranslationResult(
            status: ImageTranslationStatus.failed,
            errorMessage: code,
          );
          final page = await manager.getPageImage(args);
          expect(translation.lastForce, isFalse);
          expect(page['filePath'], original.path);
          expect(page['isTranslated'], isFalse);
          expect(page['translationError'], code);
        }
        final previous =
            imageTranslationSetting.imageProcessingDisplayMode.value;
        addTearDown(
          () =>
              imageTranslationSetting.imageProcessingDisplayMode.value =
                  previous,
        );
        imageTranslationSetting.imageProcessingDisplayMode.value =
            ImageProcessingDisplayMode.repairedBackgroundEmbeddedText;
        repair.path =
            (await File(
              p.join(tempDir.path, 'repaired.png'),
            ).writeAsString('repaired')).path;
        translation.result = const ImageTranslationResult(
          status: ImageTranslationStatus.success,
          imageWidth: 100,
          imageHeight: 100,
          translatedText: 'Translated',
          blocks: [
            RecognizedTextBlock(
              text: '原文',
              confidence: 1,
              left: 10,
              top: 10,
              width: 20,
              height: 20,
            ),
          ],
        );
        final page = await manager.getPageImage(args);
        expect(page['isTranslated'], isTrue);
        expect(page['filePath'], original.path);
        expect(page['translatedImagePath'], repair.path);
        expect(page['translationImageEmbedded'], isFalse);
        expect((page['translatedBlocks'] as List).single['text'], 'Translated');
        repair.embeddedPath =
            (await File(p.join(tempDir.path, 'embedded.png'))
                .writeAsString('embedded')).path;
        final embedded = await manager.getPageImage(args);
        expect(embedded['translatedImagePath'], repair.embeddedPath);
        expect(embedded['translationImageEmbedded'], isTrue);
        expect(repair.receivedTranslation, same(translation.result));
        repair.embeddedPath = null;
        repair.path = null;
        final fallback = await manager.getPageImage(args);
        expect(fallback['translationError'], 'INPAINT_FALLBACK');
        expect(fallback['isTranslated'], isTrue);

        translation.pending = Completer<void>();
        final late = manager.getPageImage(args);
        final closed = expectLater(
          late,
          throwsA(
            isA<PlatformException>().having(
              (error) => error.code,
              'code',
              'SESSION_NOT_FOUND',
            ),
          ),
        );
        final activeKey = await translation.started.future;
        manager.closeSession(args);
        await closed;
        expect(translation.cancelledKey, activeKey);
      },
    );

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

        // A Downloads/Bookmarks launch carries no detail-page thumbnail map.
        // Metadata still resolves every local preview in natural page order,
        // without requesting or decoding full-sized online reader images.
        final thumbs = await service.dispatch(
          NativeBridgeMethod.readerGetThumbnails,
          <String, dynamic>{
            'sessionId': sessionId,
            'startIndex': 0,
            'count': 80,
          },
        );
        expect((thumbs['thumbnails'] as List).map((t) => t['localPath']), [
          p1.path,
          p2.path,
          p10.path,
        ]);
        final marks = await service.dispatch(
          NativeBridgeMethod.readerListBookmarks,
          <String, dynamic>{'sessionId': sessionId},
        );
        expect(marks['bookmarks'], [
          <String, dynamic>{'pageIndex': 1},
        ]);
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.readerToggleBookmark,
            <String, dynamic>{'sessionId': sessionId, 'pageIndex': 3},
          ),
          throwsA(isA<PlatformException>()),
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
        expect(
          reloaded.nativePageListMode['/favorite'],
          ListMode.waterfallFlowSmall,
        );
        expect(reloaded.pageListMode.containsKey('/favorite'), isFalse);
        await update(<String, dynamic>{'/desktop_search': 'global'});
        expect(
          setting.nativePageListMode.containsKey('/desktop_search'),
          isFalse,
        );
        expect(
          setting.nativePageListMode['/favorite'],
          ListMode.waterfallFlowSmall,
        );
        await update(<String, dynamic>{'/favorite': null});
        expect(setting.nativePageListMode, isEmpty);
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
          expect(lan.containsKey('connectedPeerCount'), isTrue);
          expect(lan.containsKey('totalTransferredBytes'), isTrue);

          final trustSvc = lanSharingRuntime.trustService;
          trustSvc.recordTrafficSent(512, deviceId: 'peer-1');
          trustSvc.recordTrafficReceived(256, deviceId: 'peer-1');
          expect(trustSvc.sentBytesFor('peer-1'), 512);
          expect(trustSvc.receivedBytesFor('peer-1'), 256);
          expect(trustSvc.transferredBytesFor('peer-1'), 768);

          final Map<String, dynamic> dashboardStats = await service.dispatch(
            NativeBridgeMethod.lanGetHostDashboardStats,
          );
          expect(dashboardStats.containsKey('totalGalleryCount'), isTrue);
          expect(dashboardStats.containsKey('localDownloadBytes'), isTrue);
          expect(dashboardStats.containsKey('localCacheBytes'), isTrue);
          expect(dashboardStats['connectedDevices'], isA<List>());

          final Map<String, dynamic> silentResp = await service.dispatch(
            NativeBridgeMethod.lanSetSilentMode,
            <String, dynamic>{'enabled': true},
          );
          expect(silentResp['ok'], isTrue);
          expect(silentResp['enabled'], isTrue);
          await service.dispatch(
            NativeBridgeMethod.lanSetSilentMode,
            <String, dynamic>{'enabled': false},
          );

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
                'NOT_FOUND',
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
            'shareSuperResolutionCompute',
            'shareModelManagement',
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
              'shareSuperResolutionCompute': false,
              'shareModelManagement': true,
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
        expect(nextStatus['shareSuperResolutionCompute'], isFalse);
        expect(nextStatus['shareModelManagement'], isTrue);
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

  group('Details actions & download guards', () {
    test('details.toggleFavorite requires login and validates favIndex', () async {
      final int? previousMemberId = userSetting.ipbMemberId.value;
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_details_fav_guard'),
        customEventSink: (_) async {},
      );
      addTearDown(() {
        userSetting.ipbMemberId.value = previousMemberId;
        service.dispose();
      });

      userSetting.ipbMemberId.value = null;
      await expectLater(
        () => service.dispatch(NativeBridgeMethod.detailsToggleFavorite, {
          'gid': 123,
          'token': 'abcdefghij',
          'favIndex': 0,
        }),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'AUTH_REQUIRED'),
        ),
      );

      userSetting.ipbMemberId.value = 12345;
      await expectLater(
        () => service.dispatch(NativeBridgeMethod.detailsToggleFavorite, {
          'gid': 123,
          'token': 'abcdefghij',
          'favIndex': 10,
        }),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'INVALID_ARGS'),
        ),
      );
    });

    test(
      'EHRequest favorite mutations safely clear favorite cache when cacheManager is uninitialized',
      () async {
        final adapter = _FavRequestRecordingAdapter();
        final request = EHRequest.withDio(Dio()..httpClientAdapter = adapter);

        await request.requestAddFavorite<Response>(123, 'abcdefghij', 1, 'note');
        expect(adapter.requests.last.queryParameters['act'], 'addfav');
        expect(
          Uri.splitQueryString(adapter.bodies.last),
          containsPair('favcat', '1'),
        );

        await request.requestRemoveFavorite<Response>(123, 'abcdefghij');
        expect(
          Uri.splitQueryString(adapter.bodies.last),
          containsPair('favcat', 'favdel'),
        );

        await request.removeFavoritePageCache();
      },
    );

    test(
      'details.startArchiveDownload enforces AUTH_REQUIRED and ARCHIVE_BOT_NOT_READY',
      () async {
        final int? previousMemberId = userSetting.ipbMemberId.value;
        final String? previousApiAddress = archiveBotSetting.apiAddress.value;
        final String? previousApiKey = archiveBotSetting.apiKey.value;
        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel(
            'jhentai/test_details_archive_guard',
          ),
          customEventSink: (_) async {},
        );
        addTearDown(() {
          userSetting.ipbMemberId.value = previousMemberId;
          archiveBotSetting.apiAddress.value = previousApiAddress;
          archiveBotSetting.apiKey.value = previousApiKey;
          service.dispose();
        });

        userSetting.ipbMemberId.value = null;
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.detailsStartArchiveDownload,
            {
              'gid': 123,
              'token': 'abcdefghij',
              'isOriginal': true,
              'useArchiveBot': false,
            },
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'AUTH_REQUIRED',
            ),
          ),
        );

        archiveBotSetting.apiAddress.value = null;
        archiveBotSetting.apiKey.value = null;
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.detailsStartArchiveDownload,
            {
              'gid': 123,
              'token': 'abcdefghij',
              'isOriginal': true,
              'useArchiveBot': true,
            },
          ),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'ARCHIVE_BOT_NOT_READY',
            ),
          ),
        );
      },
    );

    test(
      'ai.translateGalleryText stays restricted to Apple on-device engine and reflects in bootstrap',
      () async {
        final bool prevAuto =
            imageTranslationSetting.autoTranslateGalleryText.value;
        final ImageTranslationEngine prevEngine =
            imageTranslationSetting.translatorEngine.value;
        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_gallery_text_i18n'),
          customEventSink: (_) async {},
        );
        addTearDown(() {
          imageTranslationSetting.autoTranslateGalleryText.value = prevAuto;
          imageTranslationSetting.translatorEngine.value = prevEngine;
          service.dispose();
        });

        imageTranslationSetting.translatorEngine.value =
            ImageTranslationEngine.appleOnDevice;
        imageTranslationSetting.autoTranslateGalleryText.value = false;
        expect(service.buildBootstrapState()['autoTranslateGalleryText'], isFalse);

        final Map<String, dynamic> disabledReply = await service.dispatch(
          NativeBridgeMethod.aiTranslateGalleryText,
          <String, dynamic>{'text': 'Original Title'},
        );
        expect(disabledReply['enabled'], isFalse);
        expect(disabledReply['translated'], 'Original Title');

        imageTranslationSetting.translatorEngine.value =
            ImageTranslationEngine.api;
        imageTranslationSetting.autoTranslateGalleryText.value = true;
        expect(service.buildBootstrapState()['autoTranslateGalleryText'], isFalse);

        final Map<String, dynamic> apiReply = await service.dispatch(
          NativeBridgeMethod.aiTranslateGalleryText,
          <String, dynamic>{'text': 'Original Comment'},
        );
        expect(apiReply['enabled'], isFalse);
        expect(apiReply['translated'], 'Original Comment');

        imageTranslationSetting.translatorEngine.value =
            ImageTranslationEngine.appleOnDevice;
        imageTranslationSetting.autoTranslateGalleryText.value = true;
        expect(
          service.buildBootstrapState()['autoTranslateGalleryText'],
          Platform.isIOS || Platform.isMacOS,
        );
      },
    );

    test(
      'bootstrapState exposes enableAuthOnResume and security section updates emit settings.changed',
      () async {
        final SecuritySetting previousSecurity = securitySetting;
        final LogService previousLog = log;
        log = _SilentAppearanceTestLog();
        final _MemorySecuritySetting setting = _MemorySecuritySetting();
        setting.supportBiometricAuth = true;
        securitySetting = setting;

        final List<Map<String, dynamic>> events = <Map<String, dynamic>>[];
        final NativeBridgeService service = NativeBridgeService(
          methodChannel: const MethodChannel('jhentai/test_security_sync'),
          customEventSink: (Map<String, dynamic> event) async {
            events.add(event);
          },
        );
        try {
          expect(service.buildBootstrapState()['lockEnabled'], isFalse);
          expect(service.buildBootstrapState()['enableAuthOnResume'], isFalse);
          expect(service.buildBootstrapState()['enableBlur'], isFalse);

          await service.dispatch(
            NativeBridgeMethod.settingsUpdateDetailedSection,
            <String, dynamic>{
              'section': 'security',
              'values': <String, dynamic>{
                'enableBiometricAuth': true,
                'enableAuthOnResume': true,
              },
            },
          );

          final Map<String, dynamic> bootstrap = service.buildBootstrapState();
          expect(bootstrap['lockEnabled'], isTrue);
          expect(bootstrap['enableAuthOnResume'], isTrue);

          final List<Map<String, dynamic>> securityEvents = events
              .where(
                (e) =>
                    e['type'] == NativeBridgeEvent.settingsChanged &&
                    (e['payload'] as Map?)?['section'] == 'security',
              )
              .toList();
          expect(securityEvents, isNotEmpty);
          final Map<String, dynamic> lastPayload = Map<String, dynamic>.from(
            securityEvents.last['payload'] as Map,
          );
          expect(lastPayload['lockEnabled'], isTrue);
          expect(lastPayload['enableAuthOnResume'], isTrue);
          expect(
            (lastPayload['bootstrapState'] as Map)['enableAuthOnResume'],
            isTrue,
          );
        } finally {
          service.dispose();
          securitySetting = previousSecurity;
          log = previousLog;
        }
      },
    );
  });

  group('host bridge bugfixes', () {
    test('network section save persists timeouts and clear-credential markers', () async {
      try {
        pathService.tempDir.path;
      } on Error {
        pathService.tempDir = await Directory.systemTemp.createTemp(
          'jh_bridge_net_',
        );
      }

      expect(
        resolveBridgeCredential(
          args: <String, dynamic>{'clearProxyUsername': true},
          valueKey: 'proxyUsername',
          clearKey: 'clearProxyUsername',
          current: 'old-user',
        ),
        '',
      );
      expect(
        resolveBridgeCredential(
          args: <String, dynamic>{'proxyPassword': ''},
          valueKey: 'proxyPassword',
          clearKey: 'clearProxyPassword',
          current: 'secret',
        ),
        '',
      );
      expect(
        resolveBridgeCredential(
          args: const <String, dynamic>{},
          valueKey: 'proxyUsername',
          clearKey: 'clearProxyUsername',
          current: 'keep-me',
        ),
        'keep-me',
      );
      expect(
        resolveBridgeCredential(
          args: <String, dynamic>{'clearApiKey': true},
          valueKey: 'apiKey',
          clearKey: 'clearApiKey',
          current: 'bot-key',
        ),
        '',
      );

      final int previousConnect = networkSetting.connectTimeout.value;
      final int previousReceive = networkSetting.receiveTimeout.value;
      final String? previousUser = networkSetting.proxyUsername.value;
      addTearDown(() {
        networkSetting.connectTimeout.value = previousConnect;
        networkSetting.receiveTimeout.value = previousReceive;
        networkSetting.proxyUsername.value = previousUser;
      });

      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_network_section'),
        customEventSink: (_) async {},
      );
      final Map<String, dynamic> saved = await service.dispatch(
        NativeBridgeMethod.settingsUpdateDetailedSection,
        <String, dynamic>{
          'section': 'network',
          'values': <String, dynamic>{
            'connectTimeout': 4321,
            'receiveTimeout': 8765,
            'clearProxyUsername': true,
          },
        },
      );
      expect(saved['ok'], isTrue);
      expect(networkSetting.connectTimeout.value, 4321);
      expect(networkSetting.receiveTimeout.value, 8765);
      expect(networkSetting.proxyUsername.value, '');
      service.dispose();
    });

    test('block-rule invalid enum returns INVALID_ARGS and toggleRule requires a group', () async {
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_block_enum'),
        customEventSink: (_) async {},
      );
      await expectLater(
        () => service.dispatch(
          NativeBridgeMethod.blockingAddRule,
          <String, dynamic>{
            'expression': 'sample',
            'target': 'notLike',
            'attribute': 'title',
            'pattern': 'like',
          },
        ),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'INVALID_ARGS'),
        ),
      );
      // Individually valid enum names still must agree across target/attribute/pattern.
      await expectLater(
        () => service.dispatch(
          NativeBridgeMethod.blockingAddRule,
          <String, dynamic>{
            'expression': 'sample',
            'target': 'gallery',
            'attribute': 'userName',
            'pattern': 'equal',
          },
        ),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'INVALID_ARGS'),
        ),
      );
      await expectLater(
        () => service.dispatch(
          NativeBridgeMethod.blockingToggleRule,
          const <String, dynamic>{},
        ),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'INVALID_ARGS'),
        ),
      );
      service.dispose();
    });

    test('tag-set merge defaults omitted weight hidden and color', () {
      const Color color = Color(0xFFAABBCC);
      final WatchedTag existing = WatchedTag(
        tagId: 7,
        tagData: const TagData(namespace: 'artist', key: 'tester'),
        watched: true,
        hidden: true,
        backgroundColor: color,
        weight: 42,
      );
      final resolved = resolveWatchedTagUpdate(
        <String, dynamic>{'watched': false},
        existing,
      );
      expect(resolved.watched, isFalse);
      expect(resolved.hidden, isTrue);
      expect(resolved.weight, 42);
      expect(resolved.tagColor, color2aRGBString(color));

      final tagSet = resolveTagSetUpdate(
        args: <String, dynamic>{'enable': false},
        existingEnable: true,
        existingColor: color,
      );
      expect(tagSet.enable, isFalse);
      expect(tagSet.color, color2aRGBString(color));
    });

    test('silent mode bootstrap flag follows the flutter window service', () async {
      final bool previous = windowService.isSilentModeActive;
      addTearDown(() async {
        await windowService.setSilentModeActive(previous);
      });
      await windowService.setSilentModeActive(true);
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_silent_flag'),
        customEventSink: (_) async {},
      );
      expect(service.buildBootstrapState()['silentModeActive'], isTrue);
      expect(service.buildBootstrapState()['residentTray'], isTrue);
      await windowService.setSilentModeActive(false);
      expect(service.buildBootstrapState()['silentModeActive'], isFalse);
      service.dispose();
    });

    test('enabling password auth requires a password hash', () async {
      final SecuritySetting previousSecurity = securitySetting;
      final LogService previousLog = log;
      log = _SilentAppearanceTestLog();
      final _MemorySecuritySetting setting = _MemorySecuritySetting();
      securitySetting = setting;
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_password_lock'),
        customEventSink: (_) async {},
      );
      try {
        await expectLater(
          () => service.dispatch(
            NativeBridgeMethod.settingsUpdateDetailedSection,
            <String, dynamic>{
              'section': 'security',
              'values': <String, dynamic>{'enablePasswordAuth': true},
            },
          ),
          throwsA(
            isA<PlatformException>().having((e) => e.code, 'code', 'INVALID_ARGS'),
          ),
        );
        expect(setting.enablePasswordAuth.value, isFalse);

        await service.dispatch(
          NativeBridgeMethod.settingsUpdateDetailedSection,
          <String, dynamic>{
            'section': 'security',
            'values': <String, dynamic>{
              'password': '1234',
              'enablePasswordAuth': true,
            },
          },
        );
        expect(setting.enablePasswordAuth.value, isTrue);
        expect(setting.encryptedPassword.value, isNotEmpty);
        expect(service.buildBootstrapState()['lockEnabled'], isTrue);

        await service.dispatch(
          NativeBridgeMethod.settingsUpdateDetailedSection,
          <String, dynamic>{
            'section': 'security',
            'values': <String, dynamic>{'enablePasswordAuth': false},
          },
        );
        expect(service.buildBootstrapState()['lockEnabled'], isFalse);
      } finally {
        service.dispose();
        securitySetting = previousSecurity;
        log = previousLog;
      }
    });

    test('preference exposes tag order optimization state and eh.getImageLimits guards auth', () async {
      final NativeBridgeService service = NativeBridgeService(
        methodChannel: const MethodChannel('jhentai/test_pref_image_limits'),
        customEventSink: (_) async {},
      );
      try {
        final Map<String, dynamic> pref = await service.dispatch(
          NativeBridgeMethod.settingsGetDetailedSection,
          <String, dynamic>{'section': 'preference'},
        );
        final Map<String, dynamic> values =
            pref['values'] as Map<String, dynamic>;
        expect(values, contains('enableTagZHSearchOrderOptimization'));
        expect(values, contains('tagOrderOptimizationState'));
        expect(values, contains('tagOrderOptimizationVersion'));
        expect(values, contains('tagOrderOptimizationProgress'));

        if (!userSetting.hasLoggedIn()) {
          await expectLater(
            () => service.dispatch(
              NativeBridgeMethod.ehGetImageLimits,
              <String, dynamic>{},
            ),
            throwsA(
              isA<PlatformException>().having((e) => e.code, 'code', 'AUTH_REQUIRED'),
            ),
          );
        }
      } finally {
        service.dispose();
      }
    });

    test('reader forceRetranslate bypasses translation and inpainting cache without forceRefresh', () async {
      final Directory dir = await Directory.systemTemp.createTemp(
        'jhentai-retranslate-test-',
      );
      addTearDown(() async {
        if (dir.existsSync()) {
          await dir.delete(recursive: true);
        }
      });
      await File(p.join(dir.path, 'page.jpg')).writeAsString('source');
      final translation = _FixtureTranslation()
        ..result = const ImageTranslationResult(
          status: ImageTranslationStatus.success,
          imageWidth: 100,
          imageHeight: 100,
          translatedText: '你好',
          blocks: [
            RecognizedTextBlock(
              text: 'hello',
              confidence: 1,
              left: 0,
              top: 0,
              width: 10,
              height: 10,
            ),
          ],
        );
      final repair = _FixtureInpainting()
        ..path = p.join(dir.path, 'repaired.png')
        ..embeddedPath = p.join(dir.path, 'embedded.png');
      final manager = NativeReaderSessionManager(
        imageResolver: NativeImageResolver(
          cacheDirectoryProvider: () async => dir,
        ),
        translationService: translation,
        inpaintingService: repair,
        bookmarkLoader: (_) async => [],
      );
      final opened = await manager.openSession({
        'source': 'local',
        'localPath': dir.path,
      });
      final previousMode =
          imageTranslationSetting.imageProcessingDisplayMode.value;
      imageTranslationSetting.imageProcessingDisplayMode.value =
          ImageProcessingDisplayMode.repairedBackgroundEmbeddedText;
      addTearDown(() {
        imageTranslationSetting.imageProcessingDisplayMode.value = previousMode;
      });
      await manager.getPageImage({
        'sessionId': opened['sessionId'],
        'pageIndex': 0,
        'preferTranslation': true,
        'forceRefresh': false,
        'forceRetranslate': true,
      });
      expect(translation.lastForce, isTrue);
      expect(repair.lastForce, isTrue);
    });
  });
}

// Keep bridge persistence tests isolated from the user's on-disk configuration.
class _MemoryStyleSetting extends StyleSetting {
  @override
  Future<int> saveBeanConfig() async => 1;
}

class _MemorySecuritySetting extends SecuritySetting {
  @override
  Future<int> saveBeanConfig() async => 1;
}

class _SilentAppearanceTestLog extends LogService {
  @override
  Future<void> debug(Object msg, [bool withStack = false]) async {}
}

class _FixtureTranslation extends ImageTranslationService {
  ImageTranslationResult result = const ImageTranslationResult(
    status: ImageTranslationStatus.idle,
  );
  final started = Completer<String>();
  Completer<void>? pending;
  String? cancelledKey;
  bool? lastForce;

  @override
  String get configurationKey => 'fixture';

  @override
  ImageTranslationResult resultFor(String cacheKey) => result;

  @override
  Future<void> translate(
    ImageTranslationRequest request, {
    bool force = false,
  }) async {
    lastForce = force;
    final gate = pending;
    if (gate != null) {
      started.complete(request.cacheKey);
      await gate.future;
    }
  }

  @override
  void cancelActiveRequest(String key) {
    cancelledKey = key;
    pending?.complete();
  }
}

class _FixtureInpainting extends ImageInpaintingService {
  String? path;
  String? embeddedPath;
  ImageTranslationResult? receivedTranslation;
  bool? lastForce;

  @override
  Future<InpaintingResult> detectAndRepair({
    required String requestKey,
    required String sourcePath,
    ImageTranslationResult? translation,
    bool cacheOnly = false,
    bool force = false,
    bool Function()? isCancelled,
  }) async {
    lastForce = force;
    receivedTranslation = translation;
    return InpaintingResult(
      status: path == null ? InpaintingStatus.failed : InpaintingStatus.success,
      outputPath: path,
      translatedImagePath: embeddedPath,
    );
  }
}

class _OffloadTestLog extends LogService {
  @override
  Future<void> warning(
    Object msg, [
    Object? error,
    bool withStack = false,
  ]) async {}
}

class _NoopDebugLog extends LogService {
  @override
  Future<void> debug(Object msg, [bool withStack = false]) async {}
}

class _NoopLocalConfigService extends LocalConfigService {
  @override
  Future<int> write({
    required ConfigEnum configKey,
    String subConfigKey = LocalConfigService.defaultSubConfigKey,
    required String value,
    String? utime,
  }) async =>
      1;
}

class _OffloadTrust extends LanDeviceTrustService {
  final host = TrustedLanDevice(
    deviceId: 'mac-123456789012',
    displayName: 'Mac',
    identityPublicKey: '',
    identityFingerprint: '',
    permissions: {LanSharePermission.downloads, LanSharePermission.imageCache},
    autoConnect: true,
    pairedAt: DateTime.utc(2026),
    lastSeenAt: DateTime.utc(2026),
    protocolVersion: 2,
  );
  bool accept = true;
  bool connected = true;
  LanRemoteDownloadRequest? download;
  final indexedPages = <String>[];

  @override
  TrustedLanDevice? connectedOffloadPeer({
    Set<LanSharePermission> permissions = const {
      LanSharePermission.downloads,
      LanSharePermission.imageCache,
    },
    String? targetDeviceId,
    bool requiresIndexedCache = false,
  }) =>
      connected && (targetDeviceId == null || targetDeviceId == host.deviceId)
          ? host
          : null;

  @override
  Future<bool> requestDownloadGallery(
    String deviceId,
    LanRemoteDownloadRequest request,
  ) async {
    expect(deviceId, host.deviceId);
    download = request;
    return accept;
  }

  @override
  Future<bool> pushIndexedCacheFileToServer({
    required String key,
    required List<int> bytes,
    required String imagePageHref,
    required Map<String, dynamic> image,
    String? sourceDeviceId,
  }) async {
    expect(sourceDeviceId, host.deviceId);
    expect(bytes, [1, 2]);
    expect(image['path'], isNull);
    indexedPages.add(imagePageHref);
    return accept;
  }
}

class _OffloadReaderRuntime extends LanSharingRuntime {
  _OffloadReaderRuntime(LanDeviceTrustService trust, this.directory)
    : super(trustService: trust);
  final Directory directory;
  final requests = <int>[];
  final files = <File>[];
  int? miss;
  Completer<void>? delay;

  @override
  Future<GalleryImage?> fetchCachedImage(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    bool returnLocalPath = false,
  }) async {
    expect(
      imagePageHref,
      'https://e-hentai.org/s/abcdefghij/123-${pageIndex! + 1}',
    );
    expect(galleryUrl, 'https://e-hentai.org/g/123/abcdefghij/');
    expect(sourceDeviceId, 'mac-123456789012');
    expect(returnLocalPath, isTrue);
    requests.add(pageIndex);
    if (pageIndex == miss) {
      return null;
    }
    await delay?.future;
    final file = File(p.join(directory.path, 'lan-reader-${files.length}.jpg'));
    file.writeAsBytesSync([1, 2, 3]);
    files.add(file);
    return GalleryImage(url: 'https://example.test/host.jpg', path: file.path);
  }
}

class _FavRequestRecordingAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = <RequestOptions>[];
  final List<String> bodies = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      bodies.add(await Future.value(requestStream.toList()).then(
        (chunks) => String.fromCharCodes(chunks.expand((chunk) => chunk)),
      ));
    } else {
      bodies.add('');
    }
    return ResponseBody.fromString('ok', 200);
  }

  @override
  void close({bool force = false}) {}
}
