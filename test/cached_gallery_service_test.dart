import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/cached_gallery_service.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as path;

GalleryHistoryModel _history({
  required int gid,
  required String token,
  required String title,
  required int pageCount,
}) {
  return GalleryHistoryModel(
    galleryUrl: GalleryUrl.parse('https://e-hentai.org/g/$gid/$token/'),
    title: title,
    category: 'Doujinshi',
    coverUrl: 'https://ehgt.org/cover/$gid.jpg',
    pageCount: pageCount,
    rating: 4.5,
    language: 'Japanese',
    uploader: 'tester',
    publishTime: '2026-01-01 00:00',
    isExpunged: false,
    tags: const ['tag1'],
  );
}

void main() {
  group('parseCachedImagePagePath', () {
    test('parses canonical paths and full URLs into 0-based serialNo', () {
      final a = parseCachedImagePagePath('/s/abc123/456789-1');
      expect(a, isNotNull);
      expect(a!.imageToken, 'abc123');
      expect(a.gid, 456789);
      expect(a.serialNo, 0);

      final b = parseCachedImagePagePath(
        'https://exhentai.org/s/def456/999-12',
      );
      expect(b, isNotNull);
      expect(b!.imageToken, 'def456');
      expect(b.gid, 999);
      expect(b.serialNo, 11);
    });

    test('rejects invalid paths and zero page number', () {
      expect(parseCachedImagePagePath('/s/abc/123-0'), isNull);
      expect(parseCachedImagePagePath('/g/123/abc/'), isNull);
      expect(parseCachedImagePagePath('not-a-page'), isNull);
    });
  });

  group('collectLocalCachedPagesByGid', () {
    test('groups verified cache files by gid and skips missing/empty files', () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'jh_cached_gallery_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      const String url1 = 'https://hath.network/om/1001/page1.jpg';
      const String url2 = 'https://hath.network/om/1002/page2.jpg';
      const String url3 = 'https://hath.network/om/1003/missing.jpg';

      await File(
        path.join(tempDir.path, normalizedImageCacheKey(url1)),
      ).writeAsBytes(const [1, 2, 3]);
      await File(
        path.join(tempDir.path, normalizedImageCacheKey(url2)),
      ).writeAsBytes(const []);

      final Map<int, Map<int, CachedGalleryPage>> grouped =
          await collectLocalCachedPagesByGid(
            manifest: {
              '/s/tok1/555-1': GalleryImage(url: url1),
              '/s/tok2/555-2': GalleryImage(url: url2),
              '/s/tok3/555-3': GalleryImage(url: url3),
              '/invalid/path': GalleryImage(url: url1),
            },
            cacheDirectory: tempDir.path,
          );

      expect(grouped.keys, [555]);
      expect(grouped[555]!.keys, [0]);
      expect(grouped[555]![0]!.isLocal, isTrue);
      expect(grouped[555]![0]!.localFilePath, isNotNull);
    });
  });

  group('mergeCachedGalleryEntries', () {
    test('merges local and LAN caches, excludes downloaded gids, computes progress', () {
      final Map<int, Map<int, CachedGalleryPage>> local = {
        // Complete local cache (2/2)
        100: {
          0: CachedGalleryPage(
            serialNo: 0,
            href: '/s/a/100-1',
            image: GalleryImage(url: 'https://example.com/100/0.jpg'),
            isLocal: true,
            localFilePath: '/tmp/0.jpg',
          ),
          1: CachedGalleryPage(
            serialNo: 1,
            href: '/s/b/100-2',
            image: GalleryImage(url: 'https://example.com/100/1.jpg'),
            isLocal: true,
            localFilePath: '/tmp/1.jpg',
          ),
        },
        // Partial local cache that also exists on LAN -> mixed
        200: {
          0: CachedGalleryPage(
            serialNo: 0,
            href: '/s/c/200-1',
            image: GalleryImage(url: 'https://example.com/200/0.jpg'),
            isLocal: true,
            localFilePath: '/tmp/200_0.jpg',
          ),
        },
        // Already downloaded -> excluded
        300: {
          0: CachedGalleryPage(
            serialNo: 0,
            href: '/s/d/300-1',
            image: GalleryImage(url: 'https://example.com/300/0.jpg'),
            isLocal: true,
            localFilePath: '/tmp/300_0.jpg',
          ),
        },
      };

      final List<LanSharedGallerySummary> lan = [
        const LanSharedGallerySummary(
          deviceId: 'peer-1',
          deviceName: 'Mac Studio',
          gid: 200,
          token: 'tok200',
          title: 'Mixed Book',
          galleryUrl: 'https://e-hentai.org/g/200/tok200/',
          pageCount: 10,
          category: 'Manga',
          publishTime: '2026-02-01',
          cachedCount: 4,
          isCachedOnly: true,
        ),
        const LanSharedGallerySummary(
          deviceId: 'peer-1',
          deviceName: 'Mac Studio',
          gid: 400,
          token: 'tok400',
          title: 'LAN Only Partial',
          galleryUrl: 'https://e-hentai.org/g/400/tok400/',
          pageCount: 20,
          category: 'Doujinshi',
          publishTime: '2026-03-01',
          cachedCount: 5,
          isCachedOnly: true,
        ),
      ];

      final Map<int, GalleryHistoryModel> history = {
        100: _history(gid: 100, token: '0123456789', title: 'Local Full', pageCount: 2),
        200: _history(gid: 200, token: 'abcdef1234', title: 'Mixed Book', pageCount: 10),
      };

      final List<CachedGalleryEntry> result = mergeCachedGalleryEntries(
        localByGid: local,
        lanSummaries: lan,
        historyByGid: history,
        excludedGids: const {300},
      );

      expect(result.map((e) => e.gid).toList(), [100, 400, 200]);

      final CachedGalleryEntry full = result.firstWhere((e) => e.gid == 100);
      expect(full.source, CachedGallerySource.local);
      expect(full.isComplete, isTrue);
      expect(full.cachedCount, 2);
      expect(full.progress, 1.0);

      final CachedGalleryEntry mixed = result.firstWhere((e) => e.gid == 200);
      expect(mixed.source, CachedGallerySource.mixed);
      expect(mixed.isComplete, isFalse);
      expect(mixed.cachedCount, 4);
      expect(mixed.progress, closeTo(0.4, 1e-6));
      expect(mixed.lanDeviceId, 'peer-1');

      final CachedGalleryEntry lanOnly = result.firstWhere((e) => e.gid == 400);
      expect(lanOnly.source, CachedGallerySource.lan);
      expect(lanOnly.isComplete, isFalse);
      expect(lanOnly.cachedCount, 5);
      expect(lanOnly.pageCount, 20);
      expect(lanOnly.progress, closeTo(0.25, 1e-6));
      expect(lanOnly.lanDeviceIds, ['peer-1']);
    });

    test('retains all contributing LAN peers for multi-peer merges', () {
      final List<CachedGalleryEntry> result = mergeCachedGalleryEntries(
        localByGid: const {},
        lanSummaries: const [
          LanSharedGallerySummary(
            deviceId: 'peer-a',
            deviceName: 'Mac A',
            gid: 500,
            token: '0123456789',
            title: 'Shared Book',
            galleryUrl: 'https://e-hentai.org/g/500/0123456789/',
            pageCount: 10,
            category: 'Manga',
            publishTime: '2026-03-01',
            cachedCount: 4,
            isCachedOnly: true,
          ),
          LanSharedGallerySummary(
            deviceId: 'peer-b',
            deviceName: 'Mac B',
            gid: 500,
            token: '0123456789',
            title: 'Shared Book',
            galleryUrl: 'https://e-hentai.org/g/500/0123456789/',
            pageCount: 10,
            category: 'Manga',
            publishTime: '2026-03-01',
            cachedCount: 6,
            isCachedOnly: true,
          ),
        ],
        historyByGid: const {},
        excludedGids: const {},
      );

      expect(result.length, 1);
      expect(result.single.lanDeviceIds, ['peer-a', 'peer-b']);
      expect(result.single.cachedCount, 6);
    });
  });

  group('LanSharedGallerySummary JSON compatibility', () {
    test('round-trips cachedCount and isCachedOnly', () {
      const LanSharedGallerySummary original = LanSharedGallerySummary(
        deviceId: 'dev1234567890123456',
        deviceName: 'Peer',
        gid: 777,
        token: 'tok777',
        title: 'Cached Title',
        galleryUrl: 'https://e-hentai.org/g/777/tok777/',
        pageCount: 12,
        category: 'Manga',
        publishTime: '2026-04-01',
        cachedCount: 7,
        isCachedOnly: true,
      );
      final LanSharedGallerySummary decoded = LanSharedGallerySummary.fromJson(
        original.toJson(),
      );
      expect(decoded.cachedCount, 7);
      expect(decoded.isCachedOnly, isTrue);

      // Legacy payloads without cached fields stay backwards compatible.
      final Map<String, dynamic> legacy = original.toJson()
        ..remove('cachedCount')
        ..remove('isCachedOnly');
      final LanSharedGallerySummary legacyDecoded =
          LanSharedGallerySummary.fromJson(legacy);
      expect(legacyDecoded.cachedCount, isNull);
      expect(legacyDecoded.isCachedOnly, isFalse);
    });
  });

  group('computeCacheExpiryCountdown', () {
    test('returns null when cachedAt is unavailable', () {
      expect(
        computeCacheExpiryCountdown(
          cachedAt: null,
          retention: const Duration(days: 7),
        ),
        isNull,
      );
    });

    test('computes rounded-up remaining days and expired state', () {
      final DateTime now = DateTime(2026, 12, 29, 12, 0);
      final fresh = computeCacheExpiryCountdown(
        cachedAt: now.subtract(const Duration(hours: 12)),
        retention: const Duration(days: 7),
        now: now,
      );
      expect(fresh, (daysLeft: 7, expired: false));

      final almost = computeCacheExpiryCountdown(
        cachedAt: now.subtract(const Duration(days: 6, hours: 18)),
        retention: const Duration(days: 7),
        now: now,
      );
      expect(almost, (daysLeft: 1, expired: false));

      final expired = computeCacheExpiryCountdown(
        cachedAt: now.subtract(const Duration(days: 8)),
        retention: const Duration(days: 7),
        now: now,
      );
      expect(expired, (daysLeft: 0, expired: true));
    });
  });
}
