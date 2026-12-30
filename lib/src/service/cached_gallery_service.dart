import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:extended_image/extended_image.dart'
    show extendedImageDiskCacheDirectory;
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/gallery_history_dao.dart';
import 'package:jhentai/src/database/dao/smart_cache_stat_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_history_model.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/jh_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as p;

CachedGalleryService cachedGalleryService = CachedGalleryService();

enum CachedGallerySource { local, lan, mixed }

/// Parsed components of an E-Hentai image page path `/s/<token>/<gid>-<pageNo>`.
typedef ParsedCachedImagePage = ({String imageToken, int gid, int serialNo});

final RegExp _cachedImagePagePathPattern = RegExp(r'^/s/([^/]+)/(\d+)-(\d+)$');

/// Extracts `(imageToken, gid, serialNo)` (0-based) from an image page URL or
/// canonical path. Returns null when the input doesn't match `/s/<tok>/<gid>-<p>`.
ParsedCachedImagePage? parseCachedImagePagePath(String href) {
  final String pathOnly = Uri.tryParse(href)?.path ?? href;
  final Match? match = _cachedImagePagePathPattern.firstMatch(pathOnly);
  if (match == null) {
    return null;
  }
  final int? gid = int.tryParse(match.group(2)!);
  final int? pageNo = int.tryParse(match.group(3)!);
  if (gid == null || pageNo == null || pageNo <= 0) {
    return null;
  }
  return (imageToken: match.group(1)!, gid: gid, serialNo: pageNo - 1);
}

class CachedGalleryPage {
  final int serialNo;
  final String href;
  final GalleryImage image;
  final bool isLocal;
  final String? localFilePath;
  final DateTime? cachedAt;
  final String? deviceId;
  final String? deviceName;

  const CachedGalleryPage({
    required this.serialNo,
    required this.href,
    required this.image,
    required this.isLocal,
    this.localFilePath,
    this.cachedAt,
    this.deviceId,
    this.deviceName,
  });
}

/// Computes remaining cache retention days from [cachedAt] and [retention]
/// (e.g. `networkSetting.effectiveCacheImageExpireDuration`). Returns `null`
/// when [cachedAt] is unavailable (such as LAN-only caches).
({int daysLeft, bool expired})? computeCacheExpiryCountdown({
  required DateTime? cachedAt,
  required Duration retention,
  DateTime? now,
}) {
  if (cachedAt == null || retention <= Duration.zero) {
    return null;
  }
  final DateTime current = now ?? DateTime.now();
  final Duration remaining = cachedAt.add(retention).difference(current);
  if (remaining <= Duration.zero) {
    return (daysLeft: 0, expired: true);
  }
  final int daysLeft = (remaining.inSeconds / Duration.secondsPerDay).ceil();
  return (daysLeft: daysLeft, expired: false);
}

class CachedGalleryEntry {
  final int gid;
  final String token;
  final String title;
  final String galleryUrl;
  final String category;
  final int pageCount;
  final String publishTime;
  final String? uploader;
  final String tags;
  final String? tagRefreshTime;
  final String? coverUrl;
  final List<int>? coverBytes;
  final Map<int, CachedGalleryPage> pages;
  final String? lanDeviceId;
  final String? lanDeviceName;

  /// All connected trusted LAN peers that advertised cached pages for this
  /// gallery (preserving first-seen order).
  final List<String> lanDeviceIds;

  /// Cached page count reported by a LAN summary when individual page entries
  /// haven't been fetched yet.
  final int summaryLanCachedCount;

  /// Whether at least one LAN peer advertised cached pages for this gallery.
  final bool hasLanCache;

  const CachedGalleryEntry({
    required this.gid,
    required this.token,
    required this.title,
    required this.galleryUrl,
    required this.category,
    required this.pageCount,
    required this.publishTime,
    this.uploader,
    this.tags = '',
    this.tagRefreshTime,
    this.coverUrl,
    this.coverBytes,
    this.pages = const {},
    this.lanDeviceId,
    this.lanDeviceName,
    this.lanDeviceIds = const <String>[],
    this.summaryLanCachedCount = 0,
    this.hasLanCache = false,
  });

  bool get hasLocalCache => pages.values.any((page) => page.isLocal);

  /// Earliest local cache file timestamp (this page expires first).
  DateTime? get earliestLocalCachedAt {
    DateTime? earliest;
    for (final CachedGalleryPage page in pages.values) {
      if (!page.isLocal || page.cachedAt == null) {
        continue;
      }
      if (earliest == null || page.cachedAt!.isBefore(earliest)) {
        earliest = page.cachedAt;
      }
    }
    return earliest;
  }

  CachedGallerySource get source {
    final bool local = hasLocalCache;
    final bool lan =
        hasLanCache || pages.values.any((page) => !page.isLocal);
    if (local && lan) {
      return CachedGallerySource.mixed;
    }
    return lan ? CachedGallerySource.lan : CachedGallerySource.local;
  }

  /// Best-known count of cached pages. Uses the higher of the locally indexed
  /// page count and the LAN summary count when LAN pages aren't expanded yet.
  /// When both local and LAN exist, we avoid double-counting past [pageCount].
  int get cachedCount {
    final int localCount = pages.length;
    final int raw =
        localCount > summaryLanCachedCount ? localCount : summaryLanCachedCount;
    if (pageCount > 0 && raw > pageCount) {
      return pageCount;
    }
    return raw;
  }

  bool get isComplete => pageCount > 0 && cachedCount >= pageCount;

  double? get progress =>
      pageCount > 0 ? (cachedCount / pageCount).clamp(0.0, 1.0) : null;

  GalleryImage? get coverImage {
    final CachedGalleryPage? first = pages[0];
    if (first != null && first.localFilePath != null) {
      return first.image.copyWith(
        path: first.localFilePath,
        downloadStatus: DownloadStatus.downloaded,
      );
    }
    if (coverUrl != null && coverUrl!.isNotEmpty) {
      return GalleryImage(url: coverUrl!);
    }
    if (first != null && first.image.url.isNotEmpty) {
      return first.image;
    }
    return null;
  }

  CachedGalleryEntry copyWith({
    String? token,
    String? title,
    String? galleryUrl,
    String? category,
    int? pageCount,
    String? publishTime,
    String? uploader,
    String? tags,
    String? tagRefreshTime,
    String? coverUrl,
    List<int>? coverBytes,
    Map<int, CachedGalleryPage>? pages,
    String? lanDeviceId,
    String? lanDeviceName,
    List<String>? lanDeviceIds,
    int? summaryLanCachedCount,
    bool? hasLanCache,
  }) => CachedGalleryEntry(
    gid: gid,
    token: token ?? this.token,
    title: title ?? this.title,
    galleryUrl: galleryUrl ?? this.galleryUrl,
    category: category ?? this.category,
    pageCount: pageCount ?? this.pageCount,
    publishTime: publishTime ?? this.publishTime,
    uploader: uploader ?? this.uploader,
    tags: tags ?? this.tags,
    tagRefreshTime: tagRefreshTime ?? this.tagRefreshTime,
    coverUrl: coverUrl ?? this.coverUrl,
    coverBytes: coverBytes ?? this.coverBytes,
    pages: pages ?? this.pages,
    lanDeviceId: lanDeviceId ?? this.lanDeviceId,
    lanDeviceName: lanDeviceName ?? this.lanDeviceName,
    lanDeviceIds: lanDeviceIds ?? this.lanDeviceIds,
    summaryLanCachedCount: summaryLanCachedCount ?? this.summaryLanCachedCount,
    hasLanCache: hasLanCache ?? this.hasLanCache,
  );
}

/// Pure helper shared by [CachedGalleryService] and [LanSharingRuntime] to
/// group verified image-cache manifest entries by gallery gid.
Future<Map<int, Map<int, CachedGalleryPage>>> collectLocalCachedPagesByGid({
  required Map<String, GalleryImage> manifest,
  required String? cacheDirectory,
  String? deviceId,
  String? deviceName,
  Duration? expireRetention,
  Map<String, int> lastReadByKey = const <String, int>{},
}) async {
  if (cacheDirectory == null || cacheDirectory.isEmpty || manifest.isEmpty) {
    return const {};
  }
  final DateTime now = DateTime.now();
  final Map<int, Map<int, CachedGalleryPage>> byGid = {};
  for (final MapEntry<String, GalleryImage> entry in manifest.entries) {
    final ParsedCachedImagePage? parsed = parseCachedImagePagePath(entry.key);
    if (parsed == null) {
      continue;
    }
    final String effectiveUrl = effectiveEHImageUrl(entry.value.url);
    final File? file = await findCompatibleImageCacheFile(
      directory: cacheDirectory,
      url: effectiveUrl,
    );
    if (file == null) {
      continue;
    }
    final int size = await file.length().catchError((_) => 0);
    if (size <= 0) {
      continue;
    }
    final DateTime rawModified = await file.lastModified().catchError(
      (_) => DateTime.fromMillisecondsSinceEpoch(0),
    );
    final String fileName = p.basename(file.path);
    final int statReadMs =
        lastReadByKey[fileName] ?? lastReadByKey[effectiveUrl] ?? 0;
    final int fileModifiedMs =
        rawModified.millisecondsSinceEpoch > 0
            ? rawModified.millisecondsSinceEpoch
            : 0;
    final int effectiveMs =
        statReadMs > fileModifiedMs ? statReadMs : fileModifiedMs;
    final DateTime? cachedAt =
        effectiveMs > 0
            ? DateTime.fromMillisecondsSinceEpoch(effectiveMs)
            : null;
    if (expireRetention != null &&
        expireRetention > Duration.zero &&
        cachedAt != null &&
        now.difference(cachedAt) > expireRetention) {
      await file.delete().catchError((_) => file);
      continue;
    }
    final Map<int, CachedGalleryPage> pages = byGid.putIfAbsent(
      parsed.gid,
      () => <int, CachedGalleryPage>{},
    );
    pages.putIfAbsent(
      parsed.serialNo,
      () => CachedGalleryPage(
        serialNo: parsed.serialNo,
        href: entry.key,
        image: entry.value,
        isLocal: true,
        localFilePath: file.path,
        cachedAt: cachedAt,
        deviceId: deviceId,
        deviceName: deviceName,
      ),
    );
  }
  return byGid;
}

/// Loads gallery history metadata keyed by gid, ignoring corrupted rows.
/// When [gids] is supplied, only those rows are queried from SQLite.
Future<Map<int, GalleryHistoryModel>> loadGalleryHistoryMetadataByGid({
  Iterable<int>? gids,
}) async {
  final Map<int, GalleryHistoryModel> result = {};
  try {
    final List<GalleryHistoryV2Data> rows =
        gids == null
            ? await GalleryHistoryDao.selectAll()
            : await GalleryHistoryDao.selectByGids(gids);
    for (final GalleryHistoryV2Data row in rows) {
      try {
        final dynamic decoded = jsonDecode(row.jsonBody);
        if (decoded is Map<String, dynamic>) {
          result[row.gid] = GalleryHistoryModel.fromJson(decoded);
        }
      } on Object {
        // Skip malformed history rows.
      }
    }
  } on Object catch (e) {
    log.warning('Load gallery history for cached index failed: $e');
  }
  return result;
}

/// Discovers galleries present in the local image cache and on connected
/// trusted LAN peers, exposes them alongside downloaded/local galleries with
/// accurate progress, and materializes only the cached pages on demand.
class CachedGalleryService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  static const String cachedGalleriesChangedId = 'cachedGalleriesChangedId';
  static const Duration _refreshCooldown = Duration(seconds: 5);

  List<CachedGalleryEntry> entries = const [];
  final Set<int> materializingGids = <int>{};
  bool isLoading = false;

  DateTime? _lastRefreshAt;
  Future<void>? _refreshFuture;

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies
        ..add(galleryDownloadService)
        ..add(lanSharingRuntime)
        ..add(lanDeviceTrustService);

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {
    unawaited(refresh(force: true));
  }

  /// Re-scans local cache and queries connected LAN peers for cached galleries.
  /// Excludes any gallery already tracked by [galleryDownloadService].
  Future<void> refresh({bool force = false}) async {
    if (_refreshFuture != null) {
      return _refreshFuture!;
    }
    if (!force &&
        _lastRefreshAt != null &&
        DateTime.now().difference(_lastRefreshAt!) < _refreshCooldown) {
      return;
    }
    final Future<void> run = _doRefresh();
    _refreshFuture = run;
    try {
      await run;
    } finally {
      _refreshFuture = null;
    }
  }

  Future<void> _doRefresh() async {
    isLoading = true;
    update([cachedGalleriesChangedId]);
    try {
      final Map<String, int> lastReadByKey = <String, int>{};
      try {
        for (final SmartCacheStatData stat in await SmartCacheStatDao.selectAll()) {
          if (stat.kind == 'image') {
            lastReadByKey[stat.cacheKey] = stat.lastAccessAt.millisecondsSinceEpoch;
          }
        }
      } on Object {
        // Fallback to file mtime when SmartCacheStatDao is unavailable.
      }
      final Duration? expireRetention =
          networkSetting.isSmartCacheRetentionUnlimited
              ? null
              : networkSetting.effectiveCacheImageExpireDuration;
      final Map<int, Map<int, CachedGalleryPage>> localByGid =
          await collectLocalCachedPagesByGid(
            manifest: lanSharingRuntime.imagePageManifestSnapshot,
            cacheDirectory: extendedImageDiskCacheDirectory,
            expireRetention: expireRetention,
            lastReadByKey: lastReadByKey,
          );
      List<LanSharedGallerySummary> lanSummaries = const [];
      try {
        lanSummaries = await lanDeviceTrustService.listCachedGalleries();
      } on Object catch (e) {
        log.warning('Query LAN cached galleries failed: $e');
      }
      final Set<int> discoveredGids = <int>{
        ...localByGid.keys,
        for (final LanSharedGallerySummary s in lanSummaries)
          if (s.gid > 0) s.gid,
      };
      final Map<int, GalleryHistoryModel> historyByGid =
          await loadGalleryHistoryMetadataByGid(gids: discoveredGids);

      entries = mergeCachedGalleryEntries(
        localByGid: localByGid,
        lanSummaries: lanSummaries,
        historyByGid: historyByGid,
        excludedGids: galleryDownloadService.galleryDownloadInfos.keys.toSet(),
      );
      _lastRefreshAt = DateTime.now();
    } on Object catch (e, st) {
      log.error('Refresh cached galleries failed', e, st);
    } finally {
      isLoading = false;
      update([cachedGalleriesChangedId]);
    }
  }

  /// Materializes ONLY the already-cached pages (local + LAN) of [entry] into
  /// local download storage. If all pages (`pageCount`) are cached, the gallery
  /// is marked `downloaded`; otherwise it is saved as `paused` so the user can
  /// tap Resume to download the remaining missing pages.
  Future<bool> materializeGallery(CachedGalleryEntry entry) async {
    if (materializingGids.contains(entry.gid) ||
        galleryDownloadService.containGallery(entry.gid)) {
      return false;
    }
    materializingGids.add(entry.gid);
    update([cachedGalleriesChangedId]);
    try {
      final Map<
        int,
        ({GalleryImage image, String? localCachePath, List<int>? bytes})
      >
      pagesToSave = {};

      // 1. Reuse already-verified local cache files.
      for (final MapEntry<int, CachedGalleryPage> p in entry.pages.entries) {
        if (p.value.isLocal && p.value.localFilePath != null) {
          pagesToSave[p.key] = (
            image: p.value.image,
            localCachePath: p.value.localFilePath,
            bytes: null,
          );
        }
      }

      // 2. Pull any missing cached pages from all contributing LAN peers
      // (cacheOnly: true guarantees a server-mode peer never fetches online).
      final List<String> peerIds =
          entry.lanDeviceIds.isNotEmpty
              ? entry.lanDeviceIds
              : (entry.lanDeviceId != null
                  ? <String>[entry.lanDeviceId!]
                  : const <String>[]);
      if (entry.hasLanCache && peerIds.isNotEmpty) {
        for (final String peerId in peerIds) {
          final List<LanCachedGalleryPageInfo> remotePages =
              await lanDeviceTrustService.fetchCachedGalleryPages(
                sourceDeviceId: peerId,
                gid: entry.gid,
              );
          for (final LanCachedGalleryPageInfo remote in remotePages) {
            if (pagesToSave.containsKey(remote.serialNo)) {
              continue;
            }
            try {
              final ({GalleryImage image, List<int> bytes})? fetched =
                  await lanSharingRuntime.fetchCachedImageBytes(
                    remote.href,
                    galleryUrl: entry.galleryUrl,
                    pageIndex: remote.serialNo,
                    sourceDeviceId: peerId,
                    cacheOnly: true,
                  );
              if (fetched != null && fetched.bytes.isNotEmpty) {
                pagesToSave[remote.serialNo] = (
                  image: fetched.image,
                  localCachePath: null,
                  bytes: fetched.bytes,
                );
              }
            } on Object catch (e) {
              log.warning(
                'Fetch LAN cached page failed: gid=${entry.gid}, peer=$peerId, serialNo=${remote.serialNo}, err=$e',
              );
            }
          }
        }
      }

      if (pagesToSave.isEmpty) {
        toast('materializeCacheEmpty'.tr);
        return false;
      }

      final int maxSerial = pagesToSave.keys.reduce((a, b) => a > b ? a : b);
      final int totalCount =
          entry.pageCount > 0 ? entry.pageCount : maxSerial + 1;
      final bool contiguousUnknown =
          entry.pageCount <= 0 && pagesToSave.length == totalCount;
      final bool isComplete =
          (entry.pageCount > 0 && pagesToSave.length >= entry.pageCount) ||
          contiguousUnknown;

      final GalleryDownloadRequest request = GalleryDownloadRequest(
        gid: entry.gid,
        token: entry.token,
        title: entry.title,
        category: entry.category,
        pageCount: totalCount,
        galleryUrl: entry.galleryUrl,
        uploader: entry.uploader,
        publishTime: entry.publishTime,
        downloadOriginalImage: false,
        group: 'default'.tr,
        tags: entry.tags,
        tagRefreshTime: entry.tagRefreshTime,
      );

      final bool saved = await galleryDownloadService.importCachedGallery(
        request: request,
        pages: pagesToSave,
        isComplete: isComplete,
      );
      if (saved) {
        entries = entries.where((item) => item.gid != entry.gid).toList();
        toast(
          isComplete
              ? 'materializeCacheDone'.tr
              : 'materializeCachePartial'.trParams({
                'cur': '${pagesToSave.length}',
                'total': '$totalCount',
              }),
        );
      }
      return saved;
    } on Object catch (e, st) {
      log.error('Materialize cached gallery failed: gid=${entry.gid}', e, st);
      toast('downloadFailed'.tr);
      return false;
    } finally {
      materializingGids.remove(entry.gid);
      update([cachedGalleriesChangedId]);
    }
  }
}

/// Pure merge/sort helper (also used directly by unit tests).
List<CachedGalleryEntry> mergeCachedGalleryEntries({
  required Map<int, Map<int, CachedGalleryPage>> localByGid,
  required List<LanSharedGallerySummary> lanSummaries,
  required Map<int, GalleryHistoryModel> historyByGid,
  required Set<int> excludedGids,
}) {
  final Map<int, CachedGalleryEntry> merged = {};

  for (final MapEntry<int, Map<int, CachedGalleryPage>> local
      in localByGid.entries) {
    final int gid = local.key;
    if (excludedGids.contains(gid) || local.value.isEmpty) {
      continue;
    }
    final GalleryHistoryModel? history = historyByGid[gid];
    merged[gid] = CachedGalleryEntry(
      gid: gid,
      token: history?.galleryUrl.token ?? '',
      title: history?.title ?? 'Gallery #$gid',
      galleryUrl: history?.galleryUrl.url ?? '',
      category: history?.category ?? '',
      pageCount: history?.pageCount ?? 0,
      publishTime: history?.publishTime ?? '',
      uploader: history?.uploader,
      tags: history?.tags.join(',') ?? '',
      tagRefreshTime: history == null ? null : DateTime.now().toString(),
      coverUrl: history?.coverUrl,
      pages: Map<int, CachedGalleryPage>.of(local.value),
    );
  }

  for (final LanSharedGallerySummary summary in lanSummaries) {
    final int gid = summary.gid;
    if (gid <= 0 || excludedGids.contains(gid)) {
      continue;
    }
    final int lanCached = summary.cachedCount ?? summary.pageCount;
    if (lanCached <= 0) {
      continue;
    }
    final CachedGalleryEntry? existing = merged[gid];
    if (existing == null) {
      final GalleryHistoryModel? history = historyByGid[gid];
      merged[gid] = CachedGalleryEntry(
        gid: gid,
        token:
            summary.token.isNotEmpty
                ? summary.token
                : (history?.galleryUrl.token ?? ''),
        title:
            summary.title.isNotEmpty
                ? summary.title
                : (history?.title ?? 'Gallery #$gid'),
        galleryUrl:
            summary.galleryUrl.isNotEmpty
                ? summary.galleryUrl
                : (history?.galleryUrl.url ?? ''),
        category:
            summary.category.isNotEmpty
                ? summary.category
                : (history?.category ?? ''),
        pageCount:
            summary.pageCount > 0 ? summary.pageCount : (history?.pageCount ?? 0),
        publishTime:
            summary.publishTime.isNotEmpty
                ? summary.publishTime
                : (history?.publishTime ?? ''),
        uploader: history?.uploader,
        tags: history?.tags.join(',') ?? '',
        coverUrl: summary.coverUrl ?? history?.coverUrl,
        coverBytes: summary.coverBytes,
        lanDeviceId: summary.deviceId,
        lanDeviceName: summary.deviceName,
        lanDeviceIds: <String>[summary.deviceId],
        summaryLanCachedCount: lanCached,
        hasLanCache: true,
      );
    } else {
      final List<String> peerIds = <String>[
        ...existing.lanDeviceIds,
        if (summary.deviceId.isNotEmpty &&
            !existing.lanDeviceIds.contains(summary.deviceId))
          summary.deviceId,
      ];
      merged[gid] = existing.copyWith(
        token: existing.token.isNotEmpty ? existing.token : summary.token,
        title:
            existing.title != 'Gallery #$gid'
                ? existing.title
                : (summary.title.isNotEmpty ? summary.title : existing.title),
        galleryUrl:
            existing.galleryUrl.isNotEmpty
                ? existing.galleryUrl
                : summary.galleryUrl,
        category:
            existing.category.isNotEmpty ? existing.category : summary.category,
        pageCount:
            existing.pageCount > 0 ? existing.pageCount : summary.pageCount,
        publishTime:
            existing.publishTime.isNotEmpty
                ? existing.publishTime
                : summary.publishTime,
        coverUrl: existing.coverUrl ?? summary.coverUrl,
        coverBytes: existing.coverBytes ?? summary.coverBytes,
        lanDeviceId: existing.lanDeviceId ?? summary.deviceId,
        lanDeviceName: existing.lanDeviceName ?? summary.deviceName,
        lanDeviceIds: peerIds,
        summaryLanCachedCount:
            lanCached > existing.summaryLanCachedCount
                ? lanCached
                : existing.summaryLanCachedCount,
        hasLanCache: true,
      );
    }
  }

  final List<CachedGalleryEntry> list = merged.values.toList();
  list.sort((a, b) {
    if (a.isComplete != b.isComplete) {
      return a.isComplete ? -1 : 1;
    }
    final int countCmp = b.cachedCount.compareTo(a.cachedCount);
    if (countCmp != 0) {
      return countCmp;
    }
    return b.gid.compareTo(a.gid);
  });
  return list;
}
