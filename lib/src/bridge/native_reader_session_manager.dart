import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/reader_page_super_resolution_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:path/path.dart' as p;

class NativeReaderSession {
  final String sessionId;
  final String source; // 'online' | 'downloaded' | 'archive' | 'local'
  final int? gid;
  final String? token;
  final String? galleryUrl;
  final String? localPath;
  final String title;
  final int totalPages;
  final String progressRecordKey;
  final String bookmarkGalleryKey;
  final bool retainedDownloadedImages;

  /// Local/archive resolved absolute file paths indexed by pageIndex.
  final List<String>? localFilePaths;

  /// Online thumbnail href cache (pageIndex -> href).
  final Map<int, String> onlinePageHrefs = <int, String>{};
  int thumbnailsPerPage = 40;
  final Set<int> loadedThumbnailPages = <int>{};

  NativeReaderSession({
    required this.sessionId,
    required this.source,
    this.gid,
    this.token,
    this.galleryUrl,
    this.localPath,
    required this.title,
    required this.totalPages,
    required this.progressRecordKey,
    required this.bookmarkGalleryKey,
    this.retainedDownloadedImages = false,
    this.localFilePaths,
  });
}

/// Manages headless Dart reader sessions backing the native SwiftUI Reader.
class NativeReaderSessionManager {
  final NativeImageResolver _imageResolver;
  final Future<int> Function(int gid)? _readProgressLoader;
  final Future<void> Function(String key, int index)? _readProgressSaver;
  final Future<List<int>> Function(String galleryKey)? _bookmarkLoader;
  final Future<({bool bookmarked, List<int> bookmarks})> Function(
    String galleryKey,
    int pageIndex,
  )? _bookmarkToggler;
  final Future<Map<String, bool>> Function()? _nativeReadPrefsLoader;

  int _sessionSeq = 0;
  final Map<String, NativeReaderSession> _sessions =
      <String, NativeReaderSession>{};

  NativeReaderSessionManager({
    required NativeImageResolver imageResolver,
    Future<int> Function(int gid)? readProgressLoader,
    Future<void> Function(String key, int index)? readProgressSaver,
    Future<List<int>> Function(String galleryKey)? bookmarkLoader,
    Future<({bool bookmarked, List<int> bookmarks})> Function(
      String galleryKey,
      int pageIndex,
    )? bookmarkToggler,
    Future<Map<String, bool>> Function()? nativeReadPrefsLoader,
  })  : _imageResolver = imageResolver,
        _readProgressLoader = readProgressLoader,
        _readProgressSaver = readProgressSaver,
        _bookmarkLoader = bookmarkLoader,
        _bookmarkToggler = bookmarkToggler,
        _nativeReadPrefsLoader = nativeReadPrefsLoader;

  int get activeSessionCount => _sessions.length;

  Map<String, dynamic> buildReadSettingsMap({
    Map<String, bool>? nativeReadPrefs,
  }) {
    return <String, dynamic>{
      'readDirection': readSetting.readDirection.value.name,
      'keepScreenAwake': readSetting.keepScreenAwakeWhenReading.value,
      'enableImmersiveMode': readSetting.enableImmersiveMode.value,
      'showThumbnails': readSetting.showThumbnails.value,
      'showStatusInfo': readSetting.showStatusInfo.value,
      'displayFirstPageAlone': readSetting.displayFirstPageAlone.value,
      'autoModeInterval': readSetting.autoModeInterval.value,
      'enablePageTurnByVolumeKeys':
          readSetting.enablePageTurnByVolumeKeys.value,
      'enableDoubleTapToScaleUp': readSetting.enableDoubleTapToScaleUp.value,
      'enableTappingToTurnPage':
          nativeReadPrefs?['enableTappingToTurnPage'] ?? true,
      'reverseTurnPageDirection':
          nativeReadPrefs?['reverseTurnPageDirection'] ?? false,
      'enableKeyboardNavigation':
          nativeReadPrefs?['enableKeyboardNavigation'] ?? true,
    };
  }

  Future<Map<String, dynamic>> openSession(Map<String, dynamic> args) async {
    final String source = (args['source']?.toString() ?? 'online').toLowerCase();
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? token = args['token']?.toString();
    String? galleryUrl = args['galleryUrl']?.toString();
    final String? localPath = args['localPath']?.toString();
    final int? initialIndex = (args['initialIndex'] as num?)?.toInt();
    String title = args['title']?.toString() ?? '';
    int totalPages = (args['pageCount'] as num?)?.toInt() ?? 0;

    if ((galleryUrl == null || galleryUrl.isEmpty) &&
        gid != null &&
        token != null &&
        token.length == 10) {
      galleryUrl = GalleryUrl(
        isEH: ehSetting.site.value == 'EH',
        gid: gid,
        token: token,
      ).url;
    }

    _sessionSeq++;
    final String sessionId = 'reader_$_sessionSeq';

    List<String>? localFiles;
    bool retainedDownloaded = false;
    final Map<int, String> initialHrefs = <int, String>{};
    int thumbsPerPage = 40;
    bool loadedFirstThumbPage = false;

    switch (source) {
      case 'downloaded':
        if (gid == null) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'reader.openSession(downloaded) requires gid',
          );
        }
        final GalleryDownloadInfo? info =
            galleryDownloadService.galleryDownloadInfos[gid];
        if (info == null) {
          throw PlatformException(
            code: 'NOT_FOUND',
            message: 'Downloaded gallery $gid not found',
          );
        }
        info.retainImages(owner: 'NativeReader:$sessionId');
        await info.ensureImagesLoaded();
        retainedDownloaded = true;
        title = title.isEmpty ? info.title : title;
        totalPages = info.pageCount;
        galleryUrl ??= info.galleryUrl;
        break;

      case 'archive':
        if (gid == null) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'reader.openSession(archive) requires gid',
          );
        }
        final List<GalleryImage> images =
            await archiveDownloadService.getUnpackedImages(gid);
        localFiles = images
            .where((img) => img.path != null && img.path!.isNotEmpty)
            .map(
              (img) => DownloadPathResolver
                  .computeImageDownloadAbsolutePathFromRelativePath(img.path!),
            )
            .toList();
        totalPages = localFiles.length;
        if (title.isEmpty) {
          for (final archive in archiveDownloadService.archives) {
            if (archive.gid == gid) {
              title = archive.title;
              break;
            }
          }
        }
        break;

      case 'local':
        if (localPath == null || localPath.isEmpty) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'reader.openSession(local) requires localPath',
          );
        }
        final Directory dir = Directory(localPath);
        if (!await dir.exists()) {
          throw PlatformException(
            code: 'NOT_FOUND',
            message: 'Local gallery directory not found: $localPath',
          );
        }
        final List<File> imageFiles = dir
            .listSync()
            .whereType<File>()
            .where((f) => FileUtil.isImageExtension(f.path))
            .toList()
          ..sort(FileUtil.naturalCompareFile);
        localFiles = imageFiles.map((f) => f.path).toList();
        totalPages = localFiles.length;
        if (title.isEmpty) {
          title = p.basename(localPath);
        }
        break;

      case 'online':
      default:
        if (galleryUrl == null || galleryUrl.isEmpty) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'reader.openSession(online) requires galleryUrl or (gid, token)',
          );
        }
        if (totalPages <= 0 || title.isEmpty) {
          final ({GalleryDetail galleryDetails, String apikey}) parsed =
              await ehRequest.requestDetailPage(
            galleryUrl: galleryUrl,
            thumbnailsPageIndex: 0,
            parser: EHSpiderParser.detailPage2GalleryAndDetailAndApikey,
          );
          final GalleryDetail detail = parsed.galleryDetails;
          title = title.isEmpty
              ? (detail.japaneseTitle ?? detail.rawTitle)
              : title;
          totalPages = detail.pageCount;
          if (detail.thumbnails.isNotEmpty) {
            thumbsPerPage = detail.thumbnails.length;
            loadedFirstThumbPage = true;
            for (int i = 0; i < detail.thumbnails.length; i++) {
              initialHrefs[i] = detail.thumbnails[i].replacedMPVHref(i + 1);
            }
          }
        }
        break;
    }

    final String progressKey =
        gid != null ? gid.toString() : (localPath ?? galleryUrl ?? sessionId);
    final String bookmarkKey = gid != null
        ? 'gid:$gid'
        : (localPath != null ? 'local:$localPath' : 'url:${galleryUrl ?? sessionId}');

    int lastReadIndex = initialIndex ?? 0;
    if (initialIndex == null && gid != null) {
      lastReadIndex = await _loadReadProgress(gid);
    }
    if (totalPages > 0) {
      lastReadIndex = lastReadIndex.clamp(0, totalPages - 1);
    } else {
      lastReadIndex = 0;
    }

    final List<int> bookmarks = await _loadBookmarks(bookmarkKey);

    final NativeReaderSession session = NativeReaderSession(
      sessionId: sessionId,
      source: source,
      gid: gid,
      token: token,
      galleryUrl: galleryUrl,
      localPath: localPath,
      title: title,
      totalPages: totalPages,
      progressRecordKey: progressKey,
      bookmarkGalleryKey: bookmarkKey,
      retainedDownloadedImages: retainedDownloaded,
      localFilePaths: localFiles,
    );
    session.thumbnailsPerPage = thumbsPerPage;
    session.onlinePageHrefs.addAll(initialHrefs);
    if (loadedFirstThumbPage) {
      session.loadedThumbnailPages.add(0);
    }
    _sessions[sessionId] = session;

    final Map<String, bool>? nativeReadPrefs =
        _nativeReadPrefsLoader != null ? await _nativeReadPrefsLoader() : null;

    return <String, dynamic>{
      'sessionId': session.sessionId,
      'source': session.source,
      'gid': session.gid,
      'token': session.token,
      'galleryUrl': session.galleryUrl,
      'title': session.title,
      'totalPages': session.totalPages,
      'lastReadIndex': lastReadIndex,
      'bookmarks': bookmarks,
      'readSettings': buildReadSettingsMap(nativeReadPrefs: nativeReadPrefs),
    };
  }

  Future<Map<String, dynamic>> getPageImage(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    if (pageIndex == null ||
        pageIndex < 0 ||
        (session.totalPages > 0 && pageIndex >= session.totalPages)) {
      throw PlatformException(
        code: 'OUT_OF_RANGE',
        message: 'Invalid pageIndex: $pageIndex (totalPages: ${session.totalPages})',
      );
    }

    final bool preferSuperRes = args['preferSuperResolution'] == true;
    final bool preferTranslation = args['preferTranslation'] == true;
    final bool forceRefresh = args['forceRefresh'] == true;

    String? resolvedPath;
    String? imageUrl;
    double? width;
    double? height;
    String? relativePathForOverlays;

    if (session.source == 'local' || session.source == 'archive') {
      final List<String>? files = session.localFilePaths;
      if (files == null || pageIndex >= files.length) {
        throw PlatformException(
          code: 'NOT_FOUND',
          message: 'Page $pageIndex missing from ${session.source} session',
        );
      }
      resolvedPath = files[pageIndex];
    } else if (session.source == 'downloaded' && session.gid != null) {
      final GalleryDownloadInfo? info =
          galleryDownloadService.galleryDownloadInfos[session.gid!];
      final GalleryImage? img = await info?.imageAt(pageIndex);
      if (img != null && img.path != null && img.path!.isNotEmpty) {
        relativePathForOverlays = img.path;
        final String absPath = DownloadPathResolver
            .computeImageDownloadAbsolutePathFromRelativePath(img.path!);
        if (await File(absPath).exists()) {
          resolvedPath = absPath;
          imageUrl = img.url;
          width = img.width;
          height = img.height;
        }
      }
      if (resolvedPath == null &&
          img != null &&
          img.url.isNotEmpty) {
        final NativeImageResolveResult remote =
            await _imageResolver.resolveImagePath(
          url: img.url,
          galleryId: session.gid,
          pageIndex: pageIndex,
          forceRefresh: forceRefresh,
        );
        resolvedPath = remote.filePath;
        imageUrl = img.url;
        width = img.width;
        height = img.height;
      }
    }

    // Online fallback (or primary path for `source == 'online'`)
    if (resolvedPath == null) {
      final String href = await _resolveOnlinePageHref(session, pageIndex);
      final GalleryImage parsedImage = await ehRequest.requestImagePage(
        href,
        useCacheIfAvailable: !forceRefresh,
        parser: EHSpiderParser.imagePage2GalleryImage,
      );
      imageUrl = parsedImage.url;
      width = parsedImage.width;
      height = parsedImage.height;

      final NativeImageResolveResult result =
          await _imageResolver.resolveImagePath(
        url: parsedImage.url,
        galleryId: session.gid,
        pageIndex: pageIndex,
        forceRefresh: forceRefresh,
      );
      resolvedPath = result.filePath;
    }

    String finalPath = resolvedPath;
    bool isSuperResolved = false;
    bool isTranslated = false;
    List<Map<String, dynamic>>? translatedBlocks;
    int? translatedImageWidth;
    int? translatedImageHeight;

    if (preferSuperRes) {
      try {
        if (relativePathForOverlays != null) {
          final String srPath = superResolutionService
              .computeImageOutputAbsolutePath(relativePathForOverlays);
          if (await File(srPath).exists() && await File(srPath).length() > 0) {
            finalPath = srPath;
            isSuperResolved = true;
          }
        }
        if (!isSuperResolved) {
          final ReaderPageSuperResolutionService pageSr =
              ReaderPageSuperResolutionService(
            sourceResolver: (_, __, ___) async => finalPath,
          );
          final ReadMode readMode = switch (session.source) {
            'downloaded' => ReadMode.downloaded,
            'archive' => ReadMode.archive,
            'local' => ReadMode.local,
            _ => ReadMode.online,
          };
          final String? upscaledPath = await pageSr.upscale(
            galleryKey: session.bookmarkGalleryKey,
            pageIndex: pageIndex,
            mode: readMode,
            image: GalleryImage(url: imageUrl ?? '', path: finalPath),
          );
          if (upscaledPath != null &&
              await File(upscaledPath).exists() &&
              await File(upscaledPath).length() > 0) {
            finalPath = upscaledPath;
            isSuperResolved = true;
          }
        }
      } catch (_) {}
    }

    if (preferTranslation) {
      try {
        ImageTranslationResult tr =
            imageTranslationService.resultFor(finalPath);
        if (tr.status == ImageTranslationStatus.idle || forceRefresh) {
          await imageTranslationService.translate(
            ImageTranslationRequest(
              cacheKey: finalPath,
              imagePath: finalPath,
              sourceUrl: imageUrl,
            ),
            force: forceRefresh,
          );
          tr = imageTranslationService.resultFor(finalPath);
        }
        if (tr.status == ImageTranslationStatus.success) {
          isTranslated = true;
          translatedImageWidth = tr.imageWidth;
          translatedImageHeight = tr.imageHeight;
          translatedBlocks = _buildNormalizedTranslationBlocks(tr);
        }
      } catch (_) {}
    }

    return <String, dynamic>{
      'pageIndex': pageIndex,
      'filePath': finalPath,
      'width': width,
      'height': height,
      'imageUrl': imageUrl,
      'isSuperResolved': isSuperResolved,
      'isTranslated': isTranslated,
      'source': session.source,
      'mimeType': _guessMimeType(finalPath),
      if (translatedBlocks != null) 'translatedBlocks': translatedBlocks,
      if (translatedImageWidth != null) 'imageWidth': translatedImageWidth,
      if (translatedImageHeight != null) 'imageHeight': translatedImageHeight,
    };
  }

  Future<Map<String, dynamic>> prefetchPages(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final Object? rawIndices = args['pageIndices'];
    if (rawIndices is! List) {
      return <String, dynamic>{'scheduled': 0};
    }

    final bool preferSuperRes = args['preferSuperResolution'] == true;
    final bool preferTranslation = args['preferTranslation'] == true;
    int scheduled = 0;

    for (final Object? raw in rawIndices) {
      if (raw is! num) {
        continue;
      }
      final int idx = raw.toInt();
      if (idx < 0 || (session.totalPages > 0 && idx >= session.totalPages)) {
        continue;
      }
      scheduled++;
      unawaited(
        getPageImage(<String, dynamic>{
          'sessionId': session.sessionId,
          'pageIndex': idx,
          'preferSuperResolution': preferSuperRes,
          'preferTranslation': preferTranslation,
        }).catchError((Object _) => <String, dynamic>{}),
      );
    }

    return <String, dynamic>{'scheduled': scheduled};
  }

  Future<Map<String, dynamic>> saveProgress(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final int pageIndex = (args['pageIndex'] as num?)?.toInt() ?? 0;
    final int clamped = session.totalPages > 0
        ? pageIndex.clamp(0, session.totalPages - 1)
        : pageIndex;

    final Future<void> Function(String, int)? saver = _readProgressSaver;
    if (saver != null) {
      await saver(session.progressRecordKey, clamped);
    } else {
      await readProgressService.updateReadProgress(
        session.progressRecordKey,
        clamped,
      );
    }

    return <String, dynamic>{
      'ok': true,
      'pageIndex': clamped,
    };
  }

  Future<Map<String, dynamic>> toggleBookmark(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    if (pageIndex == null || pageIndex < 0) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'reader.toggleBookmark requires non-negative pageIndex',
      );
    }

    final Future<({bool bookmarked, List<int> bookmarks})> Function(
      String,
      int,
    )? toggler = _bookmarkToggler;
    if (toggler != null) {
      final result = await toggler(session.bookmarkGalleryKey, pageIndex);
      return <String, dynamic>{
        'pageIndex': pageIndex,
        'bookmarked': result.bookmarked,
        'bookmarks': result.bookmarks,
      };
    }

    final bool bookmarked = await readerBookmarkService.toggle(
      galleryKey: session.bookmarkGalleryKey,
      pageIndex: pageIndex,
    );
    final List<int> bookmarks = readerBookmarkService
        .cached(session.bookmarkGalleryKey)
        .map((ReaderBookmark b) => b.pageIndex)
        .toList()
      ..sort();

    return <String, dynamic>{
      'pageIndex': pageIndex,
      'bookmarked': bookmarked,
      'bookmarks': bookmarks,
    };
  }

  Map<String, dynamic> closeSession(Map<String, dynamic> args) {
    final String? sessionId = args['sessionId']?.toString();
    if (sessionId == null) {
      return <String, dynamic>{'closed': false};
    }
    final NativeReaderSession? removed = _sessions.remove(sessionId);
    if (removed == null) {
      return <String, dynamic>{'closed': false};
    }
    if (removed.retainedDownloadedImages && removed.gid != null) {
      galleryDownloadService.galleryDownloadInfos[removed.gid!]?.releaseImages(
        owner: 'NativeReader:${removed.sessionId}',
      );
    }
    return <String, dynamic>{'closed': true};
  }

  void closeAllSessions() {
    for (final String id in _sessions.keys.toList()) {
      closeSession(<String, dynamic>{'sessionId': id});
    }
  }

  NativeReaderSession _requireSession(Map<String, dynamic> args) {
    final String? sessionId = args['sessionId']?.toString();
    final NativeReaderSession? session =
        sessionId == null ? null : _sessions[sessionId];
    if (session == null) {
      throw PlatformException(
        code: 'SESSION_NOT_FOUND',
        message: 'Reader session not found: $sessionId',
      );
    }
    return session;
  }

  Future<String> _resolveOnlinePageHref(
    NativeReaderSession session,
    int pageIndex,
  ) async {
    final String? cached = session.onlinePageHrefs[pageIndex];
    if (cached != null) {
      return cached;
    }

    final String? galleryUrl = session.galleryUrl;
    if (galleryUrl == null || galleryUrl.isEmpty) {
      throw PlatformException(
        code: 'INVALID_SESSION',
        message: 'Online reader session missing galleryUrl',
      );
    }

    Future<void> fetchThumbPage(int thumbPageIndex) async {
      if (session.loadedThumbnailPages.contains(thumbPageIndex)) {
        return;
      }
      final DetailPageInfo pageInfo = await ehRequest.requestDetailPage(
        galleryUrl: galleryUrl,
        thumbnailsPageIndex: thumbPageIndex,
        parser: EHSpiderParser.detailPage2RangeAndThumbnails,
      );
      session.loadedThumbnailPages.add(thumbPageIndex);
      if (pageInfo.imageNoFrom == 0 && pageInfo.thumbnails.isNotEmpty) {
        session.thumbnailsPerPage = pageInfo.thumbnails.length;
      }
      for (int i = 0; i < pageInfo.thumbnails.length; i++) {
        final int absoluteIndex = pageInfo.imageNoFrom + i;
        final GalleryThumbnail thumb = pageInfo.thumbnails[i];
        session.onlinePageHrefs[absoluteIndex] =
            thumb.replacedMPVHref(absoluteIndex + 1);
      }
    }

    final int initialThumbPage = pageIndex ~/ session.thumbnailsPerPage;
    await fetchThumbPage(initialThumbPage);

    // If the user's EH account uses a different thumbnails-per-page count
    // (e.g. 20 instead of 40), `initialThumbPage` may have recalibrated
    // `session.thumbnailsPerPage`; fetch the corrected page once.
    if (!session.onlinePageHrefs.containsKey(pageIndex) &&
        session.thumbnailsPerPage > 0) {
      final int correctedThumbPage = pageIndex ~/ session.thumbnailsPerPage;
      if (correctedThumbPage != initialThumbPage) {
        await fetchThumbPage(correctedThumbPage);
      }
    }

    final String? href = session.onlinePageHrefs[pageIndex];
    if (href == null) {
      throw PlatformException(
        code: 'NOT_FOUND',
        message: 'Could not resolve online page href for pageIndex $pageIndex',
      );
    }
    return href;
  }

  Future<int> _loadReadProgress(int gid) async {
    final Future<int> Function(int)? loader = _readProgressLoader;
    if (loader != null) {
      return loader(gid);
    }
    try {
      return await readProgressService.getReadProgress(gid);
    } catch (_) {
      return 0;
    }
  }

  Future<List<int>> _loadBookmarks(String galleryKey) async {
    final Future<List<int>> Function(String)? loader = _bookmarkLoader;
    if (loader != null) {
      return loader(galleryKey);
    }
    try {
      final List<ReaderBookmark> list =
          await readerBookmarkService.load(galleryKey);
      final List<int> indices = list.map((b) => b.pageIndex).toList()..sort();
      return indices;
    } catch (_) {
      return <int>[];
    }
  }

  List<Map<String, dynamic>> _buildNormalizedTranslationBlocks(
    ImageTranslationResult tr,
  ) {
    final double imgW = (tr.imageWidth ?? 0).toDouble();
    final double imgH = (tr.imageHeight ?? 0).toDouble();
    final List<Map<String, dynamic>> out = <Map<String, dynamic>>[];

    if (tr.containers.isNotEmpty && tr.translatedGroups.isNotEmpty) {
      final int count = tr.containers.length < tr.translatedGroups.length
          ? tr.containers.length
          : tr.translatedGroups.length;
      for (int i = 0; i < count; i++) {
        final RecognizedTextContainer c = tr.containers[i];
        final String text = tr.translatedGroups[i].trim();
        if (text.isEmpty) {
          continue;
        }
        out.add(<String, dynamic>{
          'x': imgW > 0 ? (c.left / imgW).clamp(0.0, 1.0) : 0.0,
          'y': imgH > 0 ? (c.top / imgH).clamp(0.0, 1.0) : 0.0,
          'width': imgW > 0 ? (c.width / imgW).clamp(0.0, 1.0) : 0.0,
          'height': imgH > 0 ? (c.height / imgH).clamp(0.0, 1.0) : 0.0,
          'text': text,
        });
      }
      return out;
    }

    for (int i = 0; i < tr.blocks.length; i++) {
      final RecognizedTextBlock b = tr.blocks[i];
      final String text = i < tr.translatedGroups.length &&
              tr.translatedGroups[i].trim().isNotEmpty
          ? tr.translatedGroups[i].trim()
          : (tr.translatedText.trim().isNotEmpty
              ? tr.translatedText.trim()
              : b.text.trim());
      if (text.isEmpty) {
        continue;
      }
      out.add(<String, dynamic>{
        'x': imgW > 0 ? (b.left / imgW).clamp(0.0, 1.0) : 0.0,
        'y': imgH > 0 ? (b.top / imgH).clamp(0.0, 1.0) : 0.0,
        'width': imgW > 0 ? (b.width / imgW).clamp(0.0, 1.0) : 0.0,
        'height': imgH > 0 ? (b.height / imgH).clamp(0.0, 1.0) : 0.0,
        'text': text,
      });
    }
    return out;
  }

  String? _guessMimeType(String pathStr) {
    final String lower = pathStr.toLowerCase();
    if (lower.endsWith('.png')) {
      return 'image/png';
    }
    if (lower.endsWith('.webp')) {
      return 'image/webp';
    }
    if (lower.endsWith('.gif')) {
      return 'image/gif';
    }
    if (lower.endsWith('.avif')) {
      return 'image/avif';
    }
    if (lower.endsWith('.jpg') || lower.endsWith('.jpeg')) {
      return 'image/jpeg';
    }
    return null;
  }
}
