import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Size;

import 'package:crypto/crypto.dart';

import 'package:flutter/services.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/bridge/native_translation_queue.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/history_service.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/engine/engine_registry.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/utils/convert_util.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/reader_page_super_resolution_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/file_util.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as p;

class NativeReaderSession {
  final String sessionId;
  final String source;
  final String? sourceDeviceId;
  final translationKeys = <String>{};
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
  final onlineImages = <int, GalleryImage>{};
  final onlineImageRequests =
      <int, ({Future<GalleryImage> future, bool refresh})>{};
  final Map<int, String> lastReloadKeys = <int, String>{};
  final Map<int, GalleryThumbnail> thumbnails = {};
  final Map<int, String> loadedPagePaths = {};
  final Map<int, GalleryImage> transientLanImages = {};
  final Map<int, Future<GalleryImage?>> transientLanRequests = {};
  final LinkedHashMap<int, Uint8List> memoryPageBytes =
      LinkedHashMap<int, Uint8List>();
  final LinkedHashMap<int, Uint8List> memorySrBytes =
      LinkedHashMap<int, Uint8List>();
  final Map<int, Future<void>> thumbnailRequests = {};
  final pendingPrefetchPages = <int, bool>{};
  final activePrefetchPages = <int>{};
  int thumbnailsPerPage = 40;
  /// Page on screen, from openSession and saveProgress; orders translation jobs.
  int currentPageIndex = 0;
  final Set<int> loadedThumbnailPages = <int>{};

  NativeReaderSession({
    required this.sessionId,
    required this.source,
    this.sourceDeviceId,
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

/// Logging must never turn a handled failure into a second one.
void _logTranslationFailure(String message, Object error, StackTrace stack) {
  unawaited(
    Future<void>.sync(
      () => log.error(message, error, stack),
    ).catchError((Object _) {}),
  );
}

/// Manages headless Dart reader sessions backing the native SwiftUI Reader.
class NativeReaderSessionManager {
  static const int _maxTransientLanPages = 32;
  static const int _maxConcurrentPrefetches = 2;
  final NativeImageResolver _imageResolver;
  final LanSharingRuntime? _lanRuntime;
  LanSharingRuntime get _runtime => _lanRuntime ?? lanSharingRuntime;
  final Duration _lanImageTimeout;
  final Duration _retryDelay;
  final Future<GalleryImage> Function(String href, bool forceRefresh)?
  _onlineImagePageLoader;
  final Future<GalleryImage> Function(
    String href,
    bool forceRefresh,
    String? reloadKey,
  )?
  _onlineImagePageWithReloadLoader;
  final ImageTranslationService _translationService;
  final ImageInpaintingService _inpaintingService;
  final Future<LanGalleryManifest?> Function({
    required String galleryUrl,
    String? sourceDeviceId,
  })?
  lanManifestLoader;
  final Future<GalleryImage?> Function(
    String href, {
    String? galleryUrl,
    int? pageIndex,
    String? sourceDeviceId,
    bool returnLocalPath,
  })?
  lanPageLoader;
  final Future<DetailPageInfo> Function(String galleryUrl, int page)?
  thumbnailPageLoader;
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
    ImageTranslationService? translationService,
    ImageInpaintingService? inpaintingService,
    this.thumbnailPageLoader,
    this.lanManifestLoader,
    this.lanPageLoader,
    LanSharingRuntime? lanRuntime,
    Duration lanImageTimeout = const Duration(seconds: 12),
    Duration retryDelay = const Duration(milliseconds: 350),
    Future<GalleryImage> Function(String href, bool forceRefresh)?
    onlineImagePageLoader,
    Future<GalleryImage> Function(
      String href,
      bool forceRefresh,
      String? reloadKey,
    )?
    onlineImagePageWithReloadLoader,
    Future<int> Function(int gid)? readProgressLoader,
    Future<void> Function(String key, int index)? readProgressSaver,
    Future<List<int>> Function(String galleryKey)? bookmarkLoader,
    Future<({bool bookmarked, List<int> bookmarks})> Function(
      String galleryKey,
      int pageIndex,
    )? bookmarkToggler,
    Future<Map<String, bool>> Function()? nativeReadPrefsLoader,
  }) : _imageResolver = imageResolver,
       _lanRuntime = lanRuntime,
       _lanImageTimeout = lanImageTimeout,
       _retryDelay = retryDelay,
       _onlineImagePageLoader = onlineImagePageLoader,
       _onlineImagePageWithReloadLoader = onlineImagePageWithReloadLoader,
       _translationService = translationService ?? imageTranslationService,
       _inpaintingService = inpaintingService ?? imageInpaintingService,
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
      'readerBackground': readSetting.readerBackground.value.name,
      'doubleTapZoomScale': readSetting.doubleTapZoomScale.value,
      'reloadImageBindings': [
        for (final binding in keyboardShortcutSetting.bindingsFor(
          ReadAction.reloadCurrentImage,
        ))
          if (binding != null)
            binding.isKeyboard
                ? binding.logicalKey?.keyLabel.toLowerCase() ?? ''
                : binding.type.name,
      ],
      'followSwipe': readSetting.followSwipe,
      'enablePageTurnAnime': readSetting.enablePageTurnAnime.value,
      'enableTappingToTurnPage':
          nativeReadPrefs?['enableTappingToTurnPage'] ?? true,
      'reverseTurnPageDirection':
          nativeReadPrefs?['reverseTurnPageDirection'] ?? false,
      'enableKeyboardNavigation':
          nativeReadPrefs?['enableKeyboardNavigation'] ?? true,
    };
  }

  final NativeTranslationQueue _translationQueue = NativeTranslationQueue();
  String? _translationOwner;
  String? _activeTranslationKey;

  bool _isOpen(NativeReaderSession session) =>
      identical(_sessions[session.sessionId], session);

  Future<Map<String, dynamic>> openSession(Map<String, dynamic> args) async {
    final String source =
        (args['source']?.toString() ?? 'online').toLowerCase();
    final int? gid = (args['gid'] as num?)?.toInt();
    final String? sourceDeviceId = args['sourceDeviceId']?.toString();
    String? token = args['token']?.toString();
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
    final Map<int, GalleryThumbnail> initialThumbnails = {};
    final Map<int, String> initialHrefs = <int, String>{};
    int thumbsPerPage = 40;
    bool loadedFirstThumbPage = false;

    switch (source) {
      case 'lan':
        if (sourceDeviceId == null ||
            sourceDeviceId.isEmpty ||
            galleryUrl == null) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'LAN reader requires a peer and gallery URL',
          );
        }
        final manifest = await (lanManifestLoader ??
            lanSharingRuntime.fetchGalleryManifest)(
          galleryUrl: galleryUrl,
          sourceDeviceId: sourceDeviceId,
        );
        if (manifest == null || manifest.pageCount <= 0) {
          throw PlatformException(code: 'LAN_GALLERY_UNAVAILABLE');
        }
        galleryUrl = manifest.galleryUrl;
        totalPages = manifest.pageCount;
        for (final page in manifest.pages) {
          initialHrefs[page.pageIndex] = page.thumbnail.replacedMPVHref(
            page.pageIndex + 1,
          );
        }
        break;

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
        token ??= info.token;
        break;

      case 'archive':
        if (gid == null) {
          throw PlatformException(
            code: 'INVALID_ARGS',
            message: 'reader.openSession(archive) requires gid',
          );
        }
        final List<GalleryImage> images = await archiveDownloadService
            .getUnpackedImages(gid);
        localFiles =
            images
                .where((img) => img.path != null && img.path!.isNotEmpty)
                .map(
                  (img) =>
                      DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
                        img.path!,
                      ),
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
            message:
                'reader.openSession(online) requires galleryUrl or (gid, token)',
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
          try {
            unawaited(
              historyService.record(galleryDetail2GalleryHistoryModel(detail)),
            );
          } catch (_) {}
          title =
              title.isEmpty ? (detail.japaneseTitle ?? detail.rawTitle) : title;
          totalPages = detail.pageCount;
          if (detail.thumbnails.isNotEmpty) {
            thumbsPerPage = detail.thumbnails.length;
            loadedFirstThumbPage = true;
            for (int i = 0; i < detail.thumbnails.length; i++) {
              initialThumbnails[i] = detail.thumbnails[i];
              initialHrefs[i] = detail.thumbnails[i].replacedMPVHref(i + 1);
            }
          }
        }
        // The detail view already has page links for the previews it displayed.
        final launchHrefs = args['pageHrefs'];
        final launchPreviews = args['thumbnailPreviews'];
        final galleryUri = Uri.tryParse(galleryUrl);
        if (launchHrefs is Map &&
            gid != null &&
            (galleryUri?.host == 'e-hentai.org' ||
                galleryUri?.host == 'exhentai.org')) {
          for (final entry in launchHrefs.entries) {
            final index =
                entry.key is String ? int.tryParse(entry.key as String) : null;
            final href = entry.value;
            if (index == null ||
                index < 0 ||
                index >= totalPages ||
                href is! String) {
              continue;
            }
            final uri = Uri.tryParse(href);
            if (uri == null ||
                uri.scheme != 'https' ||
                uri.host != galleryUri!.host ||
                uri.hasPort ||
                uri.userInfo.isNotEmpty ||
                uri.pathSegments.length != 3 ||
                uri.pathSegments.first != 's' ||
                uri.pathSegments.last != '$gid-${index + 1}') {
              continue;
            }
            initialHrefs.putIfAbsent(index, () => href);
            if (launchPreviews is Map && !initialThumbnails.containsKey(index)) {
              final preview = _readLaunchPreview(href, launchPreviews[entry.key]);
              if (preview != null) {
                initialThumbnails[index] = preview;
              }
            }
          }
        }
        final launchPageSize = args['thumbnailsPerPage'];
        if (!loadedFirstThumbPage &&
            launchPageSize is int &&
            launchPageSize > 0 &&
            launchPageSize <= 400 &&
            launchPageSize <= totalPages &&
            Iterable<int>.generate(launchPageSize).every(initialThumbnails.containsKey)) {
          thumbsPerPage = launchPageSize;
          loadedFirstThumbPage = true;
        }
        break;
    }

    final String progressKey =
        gid != null ? gid.toString() : (localPath ?? galleryUrl ?? sessionId);
    final String bookmarkKey = ReaderBookmarkService.canonicalKey(
      gid != null
          ? 'gid:$gid'
          : localPath != null
          ? 'local:$localPath'
          : 'url:${galleryUrl ?? sessionId}',
    );

    final (progress, bookmarks, nativeReadPrefs) = await (
      initialIndex == null
          ? _loadStoredReadIndex(progressKey)
          : Future.value(initialIndex),
      _loadBookmarks(bookmarkKey),
      _nativeReadPrefsLoader?.call() ?? Future<Map<String, bool>?>.value(null),
    ).wait;
    final lastReadIndex = totalPages > 0 ? progress.clamp(0, totalPages - 1) : 0;

    final NativeReaderSession session = NativeReaderSession(
      sessionId: sessionId,
      source: source,
      sourceDeviceId: sourceDeviceId,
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
    session.currentPageIndex = lastReadIndex;
    session.onlinePageHrefs.addAll(initialHrefs);
    if (loadedFirstThumbPage) {
      session.loadedThumbnailPages.add(0);
    }
    session.thumbnails.addAll(initialThumbnails);
    _sessions[sessionId] = session;

    return <String, dynamic>{
      'sessionId': session.sessionId,
      'source': session.source,
      'sourceDeviceId': session.sourceDeviceId,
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

  GalleryThumbnail? _readLaunchPreview(String href, Object? preview) {
    if (preview is! Map || preview['thumbUrl'] is! String) {
      return null;
    }
    final uri = Uri.tryParse(preview['thumbUrl'] as String);
    if (uri == null || uri.scheme != 'https' || uri.host.isEmpty || uri.userInfo.isNotEmpty) {
      return null;
    }
    final width = preview['thumbWidth'];
    final height = preview['thumbHeight'];
    final offset = preview['offset'];
    final isLarge = preview['isLarge'] == true;
    final validCrop = width is num && width.isFinite && width > 0 &&
        height is num && height.isFinite && height > 0 &&
        offset is num && offset.isFinite && offset >= 0;
    if (!isLarge && !validCrop) {
      return null;
    }
    return GalleryThumbnail(
      href: href,
      thumbUrl: uri.toString(),
      isLarge: isLarge,
      thumbWidth: width is num ? width.toDouble() : null,
      thumbHeight: height is num ? height.toDouble() : null,
      offSet: offset is num ? offset.toDouble() : null,
    );
  }

  Future<Map<String, dynamic>> getPageImage(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    if (pageIndex == null ||
        pageIndex < 0 ||
        (session.totalPages > 0 && pageIndex >= session.totalPages)) {
      throw PlatformException(
        code: 'OUT_OF_RANGE',
        message:
            'Invalid pageIndex: $pageIndex (totalPages: ${session.totalPages})',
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

    final bool zeroStorage = lanSharingRuntime.isMobileZeroStorageActive;
    Uint8List? inMemoryDisplayBytes;
    Uint8List? inMemorySourceBytes;
    String? translatedImageBase64;
    if (session.source == 'lan') {
      final cachedPath = session.loadedPagePaths[pageIndex];
      if (zeroStorage &&
          !forceRefresh &&
          session.memoryPageBytes.containsKey(pageIndex)) {
        inMemorySourceBytes = session.memoryPageBytes[pageIndex];
        resolvedPath = 'mem://reader/${session.sessionId}/$pageIndex/orig';
      } else if (!zeroStorage &&
          !forceRefresh &&
          cachedPath != null &&
          await File(cachedPath).exists()) {
        resolvedPath = cachedPath;
      } else if (zeroStorage) {
        final mem = await lanSharingRuntime.fetchCachedImageBytes(
          session.onlinePageHrefs[pageIndex] ?? '',
          galleryUrl: session.galleryUrl,
          pageIndex: pageIndex,
          sourceDeviceId: session.sourceDeviceId,
        );
        if (mem != null && mem.bytes.isNotEmpty) {
          _storeMemoryPageBytes(
            session,
            pageIndex,
            Uint8List.fromList(mem.bytes),
          );
          inMemorySourceBytes = session.memoryPageBytes[pageIndex];
          resolvedPath = 'mem://reader/${session.sessionId}/$pageIndex/orig';
          width = mem.image.width;
          height = mem.image.height;
        } else {
          throw PlatformException(code: 'LAN_PAGE_UNAVAILABLE');
        }
      } else {
        final image = await (lanPageLoader ??
            lanSharingRuntime.fetchCachedImage)(
          session.onlinePageHrefs[pageIndex] ?? '',
          galleryUrl: session.galleryUrl,
          pageIndex: pageIndex,
          sourceDeviceId: session.sourceDeviceId,
          returnLocalPath: true,
        );
        resolvedPath = image?.path;
        width = image?.width;
        height = image?.height;
        if (resolvedPath == null) {
          throw PlatformException(code: 'LAN_PAGE_UNAVAILABLE');
        }
      }
    } else if (session.source == 'local' || session.source == 'archive') {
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
        final String absPath =
            DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
              img.path!,
            );
        if (await File(absPath).exists()) {
          resolvedPath = absPath;
          imageUrl = img.url;
          width = img.width;
          height = img.height;
        }
      }
      if (resolvedPath == null && img != null && img.url.isNotEmpty) {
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
      final image = await _resolveOnlineImage(session, pageIndex, forceRefresh);
      resolvedPath = image.path!;
      imageUrl = image.url.isEmpty ? null : image.url;
      width = image.width;
      height = image.height;
      if (resolvedPath.startsWith('mem://')) {
        inMemorySourceBytes = session.memoryPageBytes[pageIndex];
      }
    }
    inMemoryDisplayBytes = inMemorySourceBytes;

    String finalPath = resolvedPath;
    bool isSuperResolved = false;
    String? superResolutionLabel;
    bool isTranslated = false;
    List<Map<String, dynamic>>? translatedBlocks;
    int? translatedImageWidth;
    int? translatedImageHeight;

    String? superResolutionError;
    if (preferSuperRes) {
      final ReadMode readMode = switch (session.source) {
        'downloaded' => ReadMode.downloaded,
        'archive' => ReadMode.archive,
        'local' => ReadMode.local,
        _ => ReadMode.online,
      };
      final ReaderPageSuperResolutionService pageSr =
          ReaderPageSuperResolutionService(
        sourceResolver: (_, __, ___) async => finalPath,
      );
      final bool localSrReady =
          engineRegistry.findSuperResolution('onnx-super-resolution')?.isReady ==
          true;
      final String preferredLanId =
          advancedSetting.lanPreferredServerDeviceId.value.trim();
      final bool hasPreferredLan =
          preferredLanId.isNotEmpty &&
          lanDeviceTrustService.connectionFor(preferredLanId).state ==
              LanPeerConnectionState.connected;
      final bool hasAnyConnectedLan = lanDeviceTrustService.trustedDevices.any(
        (TrustedLanDevice d) =>
            lanDeviceTrustService.connectionFor(d.deviceId).state ==
            LanPeerConnectionState.connected,
      );
      try {
        if (relativePathForOverlays != null) {
          final String srPath = superResolutionService
              .computeImageOutputAbsolutePath(relativePathForOverlays);
          if (await File(srPath).exists() && await File(srPath).length() > 0) {
            finalPath = srPath;
            isSuperResolved = true;
          }
        }
        if (!isSuperResolved &&
            !advancedSetting.lanServerMode.value &&
            (hasPreferredLan || (!localSrReady && hasAnyConnectedLan))) {
          if (zeroStorage) {
            final Uint8List? cachedSr =
                forceRefresh ? null : session.memorySrBytes[pageIndex];
            if (cachedSr != null && cachedSr.isNotEmpty) {
              inMemoryDisplayBytes = cachedSr;
              finalPath = 'mem://reader/${session.sessionId}/$pageIndex/sr';
              isSuperResolved = true;
            } else {
              final List<int> inputBytes =
                  inMemorySourceBytes ?? await File(finalPath).readAsBytes();
              final List<int>? upscaledBytes =
                  await lanSharingRuntime.trustService.requestRemoteSuperResolve(
                deviceId: hasPreferredLan ? preferredLanId : null,
                params: <String, dynamic>{
                  'imageBytes': inputBytes,
                  'modelId': superResolutionSetting.onnxModelId.value,
                },
              );
              if (upscaledBytes != null && upscaledBytes.isNotEmpty) {
                final Uint8List srData = Uint8List.fromList(upscaledBytes);
                _storeMemorySrBytes(session, pageIndex, srData);
                inMemoryDisplayBytes = srData;
                finalPath = 'mem://reader/${session.sessionId}/$pageIndex/sr';
                isSuperResolved = true;
              }
            }
          } else {
            final String remoteOutPath = pageSr.outputPathFor(
              galleryKey: '${session.bookmarkGalleryKey}|lan:${hasPreferredLan ? preferredLanId : 'auto'}',
              pageIndex: pageIndex,
              image: GalleryImage(url: imageUrl ?? '', path: finalPath),
            );
            final File remoteOutFile = File(remoteOutPath);
            if (await remoteOutFile.exists() &&
                await remoteOutFile.length() > 0) {
              finalPath = remoteOutFile.path;
              isSuperResolved = true;
            } else {
              final List<int> inputBytes = await File(finalPath).readAsBytes();
              final List<int>? upscaledBytes =
                  await lanSharingRuntime.trustService.requestRemoteSuperResolve(
                deviceId: hasPreferredLan ? preferredLanId : null,
                params: <String, dynamic>{
                  'imageBytes': inputBytes,
                  'modelId': superResolutionSetting.onnxModelId.value,
                },
              );
              if (upscaledBytes != null && upscaledBytes.isNotEmpty) {
                await remoteOutFile.parent.create(recursive: true);
                await remoteOutFile.writeAsBytes(upscaledBytes, flush: true);
                finalPath = remoteOutFile.path;
                isSuperResolved = true;
              }
            }
          }
        }
        if (!isSuperResolved && !zeroStorage) {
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
      } catch (error) {
        log.warning('Reader page super-resolution failed: $error');
      }
      if (isSuperResolved) {
        superResolutionLabel = _formatSuperResolutionBadge(
          superResolutionSetting.onnxModelId.value,
        );
      }
      if (!isSuperResolved) {
        superResolutionError =
            (!localSrReady && !hasPreferredLan && !hasAnyConnectedLan)
                ? 'SR_NOT_CONFIGURED'
                : 'SR_FAILED';
      }
    }

    String? translationError;
    String? translationErrorDetail;
    String? translatedImagePath;
    bool translationImageEmbedded = false;
    String? ocrText;
    if (!_isOpen(session)) {
      throw PlatformException(code: 'SESSION_NOT_FOUND');
    }
    session.loadedPagePaths[pageIndex] = resolvedPath;
    if (preferTranslation) {
      final input = finalPath;
      final request = ImageTranslationRequest(
        cacheKey:
            'native:${session.sessionId}:$pageIndex:${_translationService.configurationKey}:$input',
        imagePath: input,
        sourceUrl: imageUrl,
        imageBytes: inMemoryDisplayBytes,
      );
      Future<void> run() async {
        if (!_isOpen(session)) {
          return;
        }
        session.translationKeys.add(request.cacheKey);
        _translationOwner = session.sessionId;
        _activeTranslationKey = request.cacheKey;
        try {
          await _translationService.translate(request, force: forceRefresh);
          if (!_isOpen(session)) {
            return;
          }
          final tr = _translationService.resultFor(request.cacheKey);
          final String trimmedSource = tr.sourceText.trim();
          if (trimmedSource.isNotEmpty) {
            ocrText = trimmedSource;
          }
          if (tr.status != ImageTranslationStatus.success) {
            translationError = tr.errorMessage ?? 'TRANSLATION_FAILED';
            return;
          }
          translatedBlocks = normalizedTranslationBlocks(tr);
          if (translatedBlocks!.isEmpty) {
            translationError = 'NO_TEXT';
            return;
          }
          isTranslated = true;
          translatedImageWidth = tr.imageWidth;
          translatedImageHeight = tr.imageHeight;
          final mode = imageTranslationSetting.imageProcessingDisplayMode.value;
          if (mode ==
              ImageProcessingDisplayMode.repairedBackgroundEmbeddedText) {
            if (zeroStorage) {
              final Uint8List? inputBytes = inMemoryDisplayBytes;
              if (inputBytes != null && inputBytes.isNotEmpty) {
                final String sourceHash =
                    sha256.convert(inputBytes).toString();
                final ({List<int> bytes, bool embedded})? remoteRepair =
                    await lanSharingRuntime.requestRemoteInpaintEmbed(
                      imageBytes: inputBytes,
                      sourceHash: sourceHash,
                      translation: tr,
                      force: forceRefresh,
                    );
                if (remoteRepair != null && remoteRepair.bytes.isNotEmpty) {
                  translatedImagePath =
                      'mem://reader/${session.sessionId}/$pageIndex/translated';
                  translatedImageBase64 = base64Encode(remoteRepair.bytes);
                  translationImageEmbedded = remoteRepair.embedded;
                } else {
                  translationError = 'INPAINT_FALLBACK';
                }
              } else {
                translationError = 'INPAINT_FALLBACK';
              }
            } else {
              bool repairTimedOut = false;
              final repair = await _inpaintingService
                  .detectAndRepair(
                    requestKey: request.cacheKey,
                    sourcePath: input,
                    translation: tr,
                    force: forceRefresh,
                    isCancelled: () => repairTimedOut || !_isOpen(session),
                  )
                  .whenComplete(
                    () => _inpaintingService.forgetResult(request.cacheKey),
                  )
                  .timeout(
                    const Duration(minutes: 2),
                    onTimeout: () {
                      repairTimedOut = true;
                      _inpaintingService.cancel(request.cacheKey);
                      return const InpaintingResult(
                        status: InpaintingStatus.failed,
                        errorCode: 'timeout',
                      );
                    },
                  );
              if (!_isOpen(session)) {
                return;
              }
              final path = repair.translatedImagePath ?? repair.outputPath;
              if (repair.status == InpaintingStatus.success &&
                  path != null &&
                  await File(path).exists()) {
                translatedImagePath = path;
                translationImageEmbedded = repair.translatedImagePath != null;
                if (repair.fallbackToOverlay) {
                  translationError = 'INPAINT_FALLBACK';
                }
              } else {
                translationError = 'INPAINT_FALLBACK';
                translationErrorDetail = repair.errorCode;
              }
            }
          }
        } catch (error, stack) {
          translationError =
              isTranslated
                  ? 'INPAINT_FALLBACK'
                  : error is ImageTranslationException
                  ? error.code
                  : 'TRANSLATION_FAILED';
          translationErrorDetail = error.toString();
          _logTranslationFailure(
            isTranslated ? 'Native inpainting failed' : 'Native translation failed',
            error,
            stack,
          );
        } finally {
          _translationOwner = null;
          _activeTranslationKey = null;
          if (!_isOpen(session)) {
            _translationService.removeResult(request.cacheKey);
          }
        }
      }

      await _translationQueue.add(
        owner: session.sessionId,
        priority:
            () =>
                pageIndex == session.currentPageIndex
                    ? NativeTranslationPriority.interactive
                    : NativeTranslationPriority.background,
        run: run,
      );
    }
    if (!_isOpen(session)) {
      throw PlatformException(code: 'SESSION_NOT_FOUND');
    }
    return <String, dynamic>{
      'pageIndex': pageIndex,
      'filePath': finalPath,
      'width': width,
      'height': height,
      'imageUrl': imageUrl,
      'isSuperResolved': isSuperResolved,
      if (superResolutionLabel != null)
        'superResolutionLabel': superResolutionLabel,
      'isTranslated': isTranslated,
      'source': session.source,
      'mimeType':
          finalPath.startsWith('mem://')
              ? _guessMimeType(imageUrl ?? finalPath)
              : _guessMimeType(finalPath),
      if (inMemoryDisplayBytes != null)
        'imageBase64': base64Encode(inMemoryDisplayBytes),
      if (translatedImageBase64 != null)
        'translatedImageBase64': translatedImageBase64,
      if (translatedBlocks != null) 'translatedBlocks': translatedBlocks,
      if (ocrText != null) 'ocrText': ocrText,
      if (translationError != null) 'translationError': translationError,
      if (translationErrorDetail != null)
        'translationErrorDetail': translationErrorDetail,
      if (translatedImagePath != null)
        'translatedImagePath': translatedImagePath,
      if (translatedImagePath != null)
        'translationImageEmbedded': translationImageEmbedded,
      if (translatedImageWidth != null) 'imageWidth': translatedImageWidth,
      if (translatedImageHeight != null) 'imageHeight': translatedImageHeight,
      if (superResolutionError != null)
        'superResolutionError': superResolutionError,
    };
  }

  Future<Map<String, dynamic>> extractPageSpeechText(
    Map<String, dynamic> args,
  ) async {
    final NativeReaderSession session = _requireSession(args);
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    if (pageIndex == null ||
        pageIndex < 0 ||
        (session.totalPages > 0 && pageIndex >= session.totalPages)) {
      throw PlatformException(
        code: 'OUT_OF_RANGE',
        message:
            'Invalid pageIndex: $pageIndex (totalPages: ${session.totalPages})',
      );
    }
    final String textSource =
        args['textSource']?.toString().trim().isNotEmpty == true
            ? args['textSource'].toString().trim()
            : fishAudioSetting.textSource.value.name;

    String? imagePath = session.loadedPagePaths[pageIndex];
    Uint8List? memBytes = session.memoryPageBytes[pageIndex];
    final bool hasValidPath =
        imagePath != null &&
        ((imagePath.startsWith('mem://') && memBytes != null) ||
            await File(imagePath).exists());
    if (!hasValidPath) {
      final Map<String, dynamic> pageMap = await getPageImage(<String, dynamic>{
        'sessionId': session.sessionId,
        'pageIndex': pageIndex,
        'preferSuperResolution': false,
        'preferTranslation': false,
        'forceRefresh': false,
      });
      imagePath = pageMap['filePath']?.toString();
      memBytes = session.memoryPageBytes[pageIndex];
    }
    if (imagePath == null || imagePath.isEmpty) {
      return <String, dynamic>{
        'ok': true,
        'text': '',
        'source': 'none',
        'error': 'IMAGE_SOURCE_UNAVAILABLE',
      };
    }

    final ImageTranslationRequest request = ImageTranslationRequest(
      cacheKey:
          'native:${session.sessionId}:$pageIndex:${_translationService.configurationKey}:$imagePath',
      imagePath: imagePath,
      imageBytes: memBytes,
    );
    ImageTranslationResult existing = _translationService.resultFor(
      request.cacheKey,
    );
    if (existing.status != ImageTranslationStatus.success) {
      await _translationService.hydrateResult(request);
      existing = _translationService.resultFor(request.cacheKey);
    }
    if (existing.status == ImageTranslationStatus.success) {
      if (textSource == 'ocrOriginal' && existing.sourceText.trim().isNotEmpty) {
        return <String, dynamic>{
          'ok': true,
          'text': existing.sourceText.trim(),
          'source': 'ocr',
        };
      }
      if (textSource != 'ocrOriginal' &&
          existing.translatedText.trim().isNotEmpty) {
        return <String, dynamic>{
          'ok': true,
          'text': existing.translatedText.trim(),
          'source': 'translated',
        };
      }
    }

    String outText = '';
    String outSource = 'none';
    String? outError;
    bool ran = false;
    Future<void> run() async {
      ran = true;
      if (!_isOpen(session)) {
        outError = 'SESSION_NOT_FOUND';
        return;
      }
      session.translationKeys.add(request.cacheKey);
      _translationOwner = session.sessionId;
      _activeTranslationKey = request.cacheKey;
      bool abandoned = false;
      try {
        // A cancel from an earlier, closed session must not latch onto this one.
        if (!_translationService.isBatchTranslating) {
          _translationService.resetCancelFlag();
        }
        final RecognizedImage? recognized = await _translationService
            .recognizeImage(request, force: false);
        if (!_isOpen(session)) {
          outError = 'SESSION_NOT_FOUND';
          return;
        }
        if (recognized != null) {
          if (textSource == 'ocrOriginal') {
            // Only OCR was wanted: the result is still marked "translating",
            // which would block a later translation of this page.
            abandoned = true;
            outText = recognized.sourceText.trim();
            outSource = outText.isEmpty ? 'none' : 'ocr';
            return;
          }
          await _translationService.translateRecognizedText(
            request,
            recognized,
          );
          final ImageTranslationResult afterTr = _translationService.resultFor(
            request.cacheKey,
          );
          if (afterTr.translatedText.trim().isNotEmpty) {
            outText = afterTr.translatedText.trim();
            outSource = 'translated';
          } else if (recognized.sourceText.trim().isNotEmpty) {
            outText = recognized.sourceText.trim();
            outSource = 'ocr';
          } else {
            outError = afterTr.errorMessage ?? 'NO_TEXT';
          }
          return;
        }
        final ImageTranslationResult tr = _translationService.resultFor(
          request.cacheKey,
        );
        if (textSource == 'ocrOriginal' && tr.sourceText.trim().isNotEmpty) {
          outText = tr.sourceText.trim();
          outSource = 'ocr';
        } else if (tr.translatedText.trim().isNotEmpty) {
          outText = tr.translatedText.trim();
          outSource = 'translated';
        } else if (tr.sourceText.trim().isNotEmpty) {
          outText = tr.sourceText.trim();
          outSource = 'ocr';
        } else {
          outError = tr.errorMessage ?? 'NO_TEXT';
        }
      } catch (error, stack) {
        outError = error.toString();
        _logTranslationFailure('Native speech text failed', error, stack);
      } finally {
        _translationOwner = null;
        _activeTranslationKey = null;
        if (abandoned || !_isOpen(session)) {
          _translationService.removeResult(request.cacheKey);
        }
      }
    }

    await _translationQueue.add(
      owner: session.sessionId,
      priority: () => NativeTranslationPriority.interactive,
      run: run,
    );
    if (!ran) {
      outError = 'SESSION_NOT_FOUND';
    }
    return <String, dynamic>{
      'ok': true,
      'text': outText,
      'source': outSource,
      if (outError != null) 'error': outError,
    };
  }

  Future<GalleryImage> _resolveOnlineImage(
    NativeReaderSession session,
    int pageIndex,
    bool forceRefresh,
  ) async {
    final pending = session.onlineImageRequests[pageIndex];
    if (pending != null && (!forceRefresh || pending.refresh)) {
      return pending.future;
    }
    final future = () async {
      if (pending != null) {
        // A refresh gets its own attempt, including after a failed prefetch.
        try {
          await pending.future;
        } catch (_) {}
      }
      if (!_isOpen(session)) {
        throw PlatformException(code: 'SESSION_NOT_FOUND');
      }
      final cached = session.onlineImages[pageIndex];
      final bool zeroStorage = lanSharingRuntime.isMobileZeroStorageActive;
      if (!forceRefresh &&
          cached != null &&
          cached.path != null &&
          ((cached.path!.startsWith('mem://') &&
                  session.memoryPageBytes.containsKey(pageIndex)) ||
              await File(cached.path!).exists())) {
        return cached;
      }

      final href = await _resolveOnlinePageHref(session, pageIndex);
      if (zeroStorage && session.source == 'online') {
        final memHost = await _runtime.fetchCachedImageBytes(
          href,
          galleryUrl: session.galleryUrl,
          pageIndex: pageIndex,
        );
        if (!_isOpen(session)) {
          throw PlatformException(code: 'SESSION_NOT_FOUND');
        }
        if (memHost != null && memHost.bytes.isNotEmpty) {
          _storeMemoryPageBytes(
            session,
            pageIndex,
            Uint8List.fromList(memHost.bytes),
          );
          final memImage = memHost.image.copyWith(
            path: 'mem://reader/${session.sessionId}/$pageIndex/orig',
          );
          session.onlineImages[pageIndex] = memImage;
          return memImage;
        }
        final GalleryImage parsedImage = await _fetchOnlinePage(
          href,
          forceRefresh: forceRefresh,
          reloadKey: forceRefresh ? session.lastReloadKeys[pageIndex] : null,
        );
        final String? latestReloadKey = parsedImage.reloadKey?.trim();
        if (latestReloadKey != null && latestReloadKey.isNotEmpty) {
          session.lastReloadKeys[pageIndex] = latestReloadKey;
        }
        final NativeImageResolveResult resolved = await _imageResolver
            .resolveImagePath(
              url: parsedImage.url,
              galleryId: session.gid,
              pageIndex: pageIndex,
              forceRefresh: forceRefresh,
            );
        final String? b64 = resolved.imageBase64;
        if (b64 != null && b64.isNotEmpty) {
          final Uint8List bytes = base64Decode(b64);
          _storeMemoryPageBytes(session, pageIndex, bytes);
          final memImage = parsedImage.copyWith(
            path: 'mem://reader/${session.sessionId}/$pageIndex/orig',
          );
          session.onlineImages[pageIndex] = memImage;
          unawaited(_runtime.recordImagePage(href, parsedImage));
          return memImage;
        }
      }
      if (!forceRefresh) {
        final GalleryImage? localLanCached = await _runtime
            .lookupLocalCachedImage(href);
        if (localLanCached?.path != null &&
            await File(localLanCached!.path!).exists()) {
          session.onlineImages[pageIndex] = localLanCached;
          return localLanCached.copyWith(url: '');
        }
      }
      final hostImage =
          session.source == 'online'
              ? await _fetchOnlineLanImage(session, pageIndex, href)
              : null;
      if (!_isOpen(session)) {
        throw PlatformException(code: 'SESSION_NOT_FOUND');
      }
      if (hostImage?.path != null) {
        return hostImage!.copyWith(url: '');
      }

      const int maxAttempts = 3;
      for (int attempt = 0; ; attempt++) {
        if (!_isOpen(session)) {
          throw PlatformException(code: 'SESSION_NOT_FOUND');
        }
        final bool attemptForceRefresh = forceRefresh || attempt > 0;
        final bool isLastAttempt = attempt + 1 == maxAttempts;
        final GalleryImage parsedImage;
        final NativeImageResolveResult result;
        try {
          parsedImage = await _fetchOnlinePage(
            href,
            forceRefresh: attemptForceRefresh,
            reloadKey:
                attemptForceRefresh ? session.lastReloadKeys[pageIndex] : null,
          );
          if (!_isOpen(session)) {
            throw PlatformException(code: 'SESSION_NOT_FOUND');
          }
          final String? latestReloadKey = parsedImage.reloadKey?.trim();
          if (latestReloadKey != null && latestReloadKey.isNotEmpty) {
            session.lastReloadKeys[pageIndex] = latestReloadKey;
          }

          result = await _imageResolver.resolveImagePath(
            url: parsedImage.url,
            galleryId: session.gid,
            pageIndex: pageIndex,
            forceRefresh: attemptForceRefresh,
          );
        } catch (error) {
          if (!_isOpen(session)) {
            throw PlatformException(code: 'SESSION_NOT_FOUND');
          }
          if (isLastAttempt ||
              (error is PlatformException &&
                  (error.code == 'SESSION_NOT_FOUND' ||
                      error.code == 'LAN_GALLERY_UNAVAILABLE'))) {
            rethrow;
          }
          if (_retryDelay > Duration.zero) {
            await Future<void>.delayed(_retryDelay * (attempt + 1));
          }
          continue;
        }
        if (!_isOpen(session)) {
          throw PlatformException(code: 'SESSION_NOT_FOUND');
        }
        final image = parsedImage.copyWith(path: result.filePath);
        session.onlineImages[pageIndex] = image;
        unawaited(_runtime.recordImagePage(href, parsedImage));
        if (advancedSetting.enableLanSharing.value &&
            !advancedSetting.lanServerMode.value &&
            _runtime.trustService.hasConnectedDevice) {
          unawaited(
            () async {
              try {
                final File cacheFile = File(result.filePath);
                if (!await cacheFile.exists()) {
                  return;
                }
                final List<int> bytes = await cacheFile.readAsBytes();
                if (bytes.isEmpty) {
                  return;
                }
                await _runtime.trustService.pushIndexedCacheFileToServer(
                  key: normalizedImageCacheKey(
                    effectiveEHImageUrl(parsedImage.url),
                  ),
                  bytes: bytes,
                  imagePageHref: href,
                  image: parsedImage.toJson()..['path'] = null,
                );
              } on Object catch (error) {
                log.warning('Live LAN cache push failed: $error');
              }
            }(),
          );
        }
        return image;
      }
    }();
    session.onlineImageRequests[pageIndex] = (
      future: future,
      refresh: forceRefresh,
    );
    try {
      return await future;
    } finally {
      if (identical(session.onlineImageRequests[pageIndex]?.future, future)) {
        session.onlineImageRequests.remove(pageIndex);
      }
    }
  }

  Future<GalleryImage?> _fetchOnlineLanImage(
    NativeReaderSession session,
    int pageIndex,
    String href,
  ) async {
    if (!_isOpen(session) ||
        !advancedSetting.enableLanSharing.value ||
        advancedSetting.lanServerMode.value) {
      return null;
    }
    final cached = session.transientLanImages.remove(pageIndex);
    if (cached?.path != null && File(cached!.path!).existsSync()) {
      session.transientLanImages[pageIndex] = cached;
      return cached;
    }
    final host = _runtime.trustService.connectedOffloadPeer(
      permissions: {LanSharePermission.imageCache},
    );
    if (host == null) {
      return null;
    }
    return session.transientLanRequests.putIfAbsent(pageIndex, () async {
      bool timedOut = false;
      try {
        final request = _runtime
            .fetchCachedImage(
              href,
              galleryUrl: session.galleryUrl,
              pageIndex: pageIndex,
              sourceDeviceId: host.deviceId,
              returnLocalPath: true,
              transient: true,
            )
            .then((image) {
              final filePath = image?.path;
              if (filePath == null) {
                return null;
              }
              if (timedOut || !_isOpen(session)) {
                _deleteTransientImage(filePath);
                return null;
              }
              if (session.transientLanImages.length >= _maxTransientLanPages) {
                final oldest = session.transientLanImages.keys.first;
                final evicted = session.transientLanImages.remove(oldest)!;
                session.loadedPagePaths.remove(oldest);
                _deleteTransientImage(evicted.path!);
              }
              session.transientLanImages[pageIndex] = image!;
              return image;
            });
        return await request.timeout(
          _lanImageTimeout,
          onTimeout: () {
            timedOut = true;
            return null;
          },
        );
      } on Object catch (error) {
        log.warning('LAN reader image fetch failed: $error');
        return null;
      } finally {
        session.transientLanRequests.remove(pageIndex);
      }
    });
  }

  static const int _maxMemoryReaderPages = 12;

  void _storeMemoryPageBytes(
    NativeReaderSession session,
    int pageIndex,
    Uint8List bytes,
  ) {
    session.memoryPageBytes.remove(pageIndex);
    while (session.memoryPageBytes.length >= _maxMemoryReaderPages) {
      session.memoryPageBytes.remove(session.memoryPageBytes.keys.first);
    }
    session.memoryPageBytes[pageIndex] = bytes;
  }

  void _storeMemorySrBytes(
    NativeReaderSession session,
    int pageIndex,
    Uint8List bytes,
  ) {
    session.memorySrBytes.remove(pageIndex);
    while (session.memorySrBytes.length >= _maxMemoryReaderPages) {
      session.memorySrBytes.remove(session.memorySrBytes.keys.first);
    }
    session.memorySrBytes[pageIndex] = bytes;
  }

  void _deleteTransientImage(String filePath) {
    final file = File(filePath);
    try {
      if (file.existsSync()) {
        file.deleteSync();
      }
    } on FileSystemException catch (error) {
      log.warning('LAN reader temporary file cleanup failed: $error');
    }
  }

  Future<Map<String, dynamic>> prefetchPages(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final Object? rawIndices = args['pageIndices'];
    if (rawIndices is! List) {
      return <String, dynamic>{'scheduled': 0};
    }

    final bool preferSuperRes = args['preferSuperResolution'] == true;
    final requested = <int>{};
    for (final Object? raw in rawIndices) {
      if (raw is! num) {
        continue;
      }
      final int idx = raw.toInt();
      if (idx < 0 || (session.totalPages > 0 && idx >= session.totalPages)) {
        continue;
      }
      requested.add(idx);
    }
    // Replace queued work after a jump. Active jobs finish in the same cache
    // used by visible pages, which can join an already running download.
    session.pendingPrefetchPages
      ..clear()
      ..addEntries([
        for (final index in requested)
          if (!session.activePrefetchPages.contains(index) &&
              (preferSuperRes || !session.onlineImages.containsKey(index)))
            MapEntry(index, preferSuperRes),
      ]);
    _drainPrefetchPages(session);
    return <String, dynamic>{'scheduled': requested.length};
  }

  void _drainPrefetchPages(NativeReaderSession session) {
    while (_isOpen(session) &&
        session.activePrefetchPages.length < _maxConcurrentPrefetches &&
        session.pendingPrefetchPages.isNotEmpty) {
      final index = session.pendingPrefetchPages.keys.first;
      final preferSuperRes = session.pendingPrefetchPages.remove(index)!;
      session.activePrefetchPages.add(index);
      unawaited(getPageImage({
        'sessionId': session.sessionId,
        'pageIndex': index,
        'preferSuperResolution': preferSuperRes,
      }).then<void>((_) {}, onError: (Object _) {}).whenComplete(() {
        session.activePrefetchPages.remove(index);
        _drainPrefetchPages(session);
      }));
    }
  }

  Future<Map<String, dynamic>> saveProgress(Map<String, dynamic> args) async {
    final NativeReaderSession session = _requireSession(args);
    final int pageIndex = (args['pageIndex'] as num?)?.toInt() ?? 0;
    final int clamped = session.totalPages > 0
        ? pageIndex.clamp(0, session.totalPages - 1)
        : pageIndex;
    session.currentPageIndex = clamped;

    final Future<void> Function(String, int)? saver = _readProgressSaver;
    if (saver != null) {
      await saver(session.progressRecordKey, clamped);
    } else {
      await readProgressService.updateReadProgress(
        session.progressRecordKey,
        clamped,
      );
    }

    return <String, dynamic>{'ok': true, 'pageIndex': clamped};
  }

  Future<Map<String, dynamic>> removeBookmark(Map<String, dynamic> args) =>
      _editBookmark(args, removeOnly: true);

  Future<Map<String, dynamic>> toggleBookmark(Map<String, dynamic> args) =>
      _editBookmark(args, removeOnly: false);

  Future<Map<String, dynamic>> _editBookmark(
    Map<String, dynamic> args, {
    required bool removeOnly,
  }) async {
    final NativeReaderSession session = _requireSession(args);
    final int? pageIndex = (args['pageIndex'] as num?)?.toInt();
    if (pageIndex == null || pageIndex < 0 || pageIndex >= session.totalPages) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'Bookmark pageIndex is outside the reader session',
      );
    }

    final Future<({bool bookmarked, List<int> bookmarks})> Function(
      String,
      int,
    )? toggler = _bookmarkToggler;
    if (!removeOnly && toggler != null) {
      final result = await toggler(session.bookmarkGalleryKey, pageIndex);
      return <String, dynamic>{
        'pageIndex': pageIndex,
        'bookmarked': result.bookmarked,
        'bookmarks': result.bookmarks,
      };
    }

    if (removeOnly) {
      await readerBookmarkService.remove(
        galleryKey: session.bookmarkGalleryKey,
        pageIndex: pageIndex,
      );
      return <String, dynamic>{
        'pageIndex': pageIndex,
        'bookmarked': false,
        'bookmarks': await _loadBookmarks(session.bookmarkGalleryKey),
      };
    }

    await readerBookmarkService
        .rememberGallery(session.bookmarkGalleryKey, <String, dynamic>{
          'source': session.source,
          'sourceDeviceId': session.sourceDeviceId,
          'gid': session.gid,
          'token': session.token,
          'galleryUrl': session.galleryUrl,
          'localPath': session.localPath,
          'title': session.title,
          'pageCount': session.totalPages,
          'coverPath':
              session.localFilePaths?.firstOrNull ??
              session.loadedPagePaths[0] ??
              session.loadedPagePaths[pageIndex],
        });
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
    for (final image in removed.transientLanImages.values) {
      _deleteTransientImage(image.path!);
    }
    removed.transientLanImages.clear();
    removed.memoryPageBytes.clear();
    removed.memorySrBytes.clear();
    _translationQueue.drop(sessionId);
    if (_translationOwner == sessionId) {
      final key = _activeTranslationKey!;
      _translationService.cancelActiveRequest(key);
      _inpaintingService.cancel(key);
    }
    for (final key in removed.translationKeys) {
      if (key != _activeTranslationKey) {
        _translationService.removeResult(key);
      }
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

  /// Fetch only thumbnail metadata/local paths, never full remote reader images.
  Future<Map<String, dynamic>> getThumbnails(Map<String, dynamic> args) async {
    final session = _requireSession(args);
    final start = ((args['startIndex'] as num?)?.toInt() ?? 0).clamp(
      0,
      session.totalPages,
    );
    final count = ((args['count'] as num?)?.toInt() ?? 40).clamp(1, 120);
    final end = (start + count).clamp(0, session.totalPages);
    if (session.source == 'online' &&
        Iterable<int>.generate(end - start, (i) => start + i)
            .any((index) => !session.thumbnails.containsKey(index))) {
      // Calibrate account thumbnail page size before requesting adjacent pages.
      await _fetchThumbPage(session, 0);
      final lastPage = (end - 1) ~/ session.thumbnailsPerPage;
      for (
        int firstPage = start ~/ session.thumbnailsPerPage;
        firstPage <= lastPage;
        firstPage += 4
      ) {
        await Future.wait([
          for (
            int page = firstPage;
            page <= lastPage && page < firstPage + 4;
            page++
          )
            if (!session.loadedThumbnailPages.contains(page))
              _fetchThumbPage(session, page),
        ]);
      }
    }
    final thumbnails = <Map<String, dynamic>>[];
    for (int index = start; index < end; index++) {
      String? path;
      if (session.localFilePaths != null) {
        path = session.localFilePaths![index];
      } else if (session.source == 'downloaded' && session.gid != null) {
        final image = await galleryDownloadService
            .galleryDownloadInfos[session.gid!]
            ?.imageAt(index);
        if (image?.path?.isNotEmpty == true) {
          path =
              DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
                image!.path!,
              );
        }
      }
      if (session.source == 'lan') {
        path = session.loadedPagePaths[index];
      }
      final thumb = session.thumbnails[index];
      if (path != null || thumb != null) {
        thumbnails.add(<String, dynamic>{
          'pageIndex': index,
          'localPath': path,
          'thumbnail': thumb == null ? null : thumbnailToBridgeMap(thumb),
        });
      }
    }
    return <String, dynamic>{'thumbnails': thumbnails};
  }

  Future<Map<String, dynamic>> listBookmarks(Map<String, dynamic> args) async {
    final session = _requireSession(args);
    if (_bookmarkLoader != null) {
      return <String, dynamic>{
        'bookmarks':
            (await _loadBookmarks(
              session.bookmarkGalleryKey,
            )).map((i) => <String, dynamic>{'pageIndex': i}).toList(),
      };
    }
    final rows = await readerBookmarkService.load(session.bookmarkGalleryKey);
    return <String, dynamic>{
      'bookmarks':
          rows
              .map(
                (b) => <String, dynamic>{
                  'pageIndex': b.pageIndex,
                  'note': b.note,
                },
              )
              .toList(),
    };
  }

  Future<void> _fetchThumbPage(
    NativeReaderSession session,
    int thumbPageIndex,
  ) async {
    if (session.loadedThumbnailPages.contains(thumbPageIndex)) {
      return;
    }
    final pending = session.thumbnailRequests[thumbPageIndex];
    if (pending != null) {
      return pending;
    }
    final request = () async {
      final DetailPageInfo pageInfo =
          thumbnailPageLoader != null
              ? await thumbnailPageLoader!(session.galleryUrl!, thumbPageIndex)
              : await ehRequest.requestDetailPage(
                galleryUrl: session.galleryUrl!,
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
        session.thumbnails[absoluteIndex] = thumb;
        session.onlinePageHrefs[absoluteIndex] = thumb.replacedMPVHref(
          absoluteIndex + 1,
        );
      }
    }();
    session.thumbnailRequests[thumbPageIndex] = request;
    try {
      await request;
    } finally {
      session.thumbnailRequests.remove(thumbPageIndex);
    }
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

    final int initialThumbPage = pageIndex ~/ session.thumbnailsPerPage;
    await _fetchThumbPage(session, initialThumbPage);

    // A deep link can land on the wrong thumbnail page when the account
    // uses a different grid size. Page zero tells us the actual grid size.
    if (!session.onlinePageHrefs.containsKey(pageIndex)) {
      await _fetchThumbPage(session, 0);
      final int correctedThumbPage = pageIndex ~/ session.thumbnailsPerPage;
      if (correctedThumbPage != initialThumbPage) {
        await _fetchThumbPage(session, correctedThumbPage);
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

  Future<GalleryImage> _fetchOnlinePage(
    String href, {
    required bool forceRefresh,
    String? reloadKey,
  }) {
    final reloadAware = _onlineImagePageWithReloadLoader;
    if (reloadAware != null) {
      return reloadAware(href, forceRefresh, reloadKey);
    }
    final legacyLoader = _onlineImagePageLoader;
    if (legacyLoader != null) {
      return legacyLoader(href, forceRefresh);
    }
    return ehRequest.requestImagePage(
      href,
      reloadKey: reloadKey,
      useCacheIfAvailable:
          !forceRefresh && (reloadKey == null || reloadKey.isEmpty),
      parser: EHSpiderParser.imagePage2GalleryImage,
    );
  }

  Future<int> _loadStoredReadIndex(String recordKey) async {
    final int? gid = int.tryParse(recordKey);
    if (gid != null && gid.toString() == recordKey) {
      return _loadReadProgress(gid);
    }
    try {
      final String? stored = await localConfigService.read(
        configKey: ConfigEnum.readIndexRecord,
        subConfigKey: recordKey,
      );
      return int.tryParse(stored ?? '') ?? 0;
    } catch (_) {
      return 0;
    }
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
      final List<ReaderBookmark> list = await readerBookmarkService.load(
        galleryKey,
      );
      final List<int> indices = list.map((b) => b.pageIndex).toList()..sort();
      return indices;
    } catch (_) {
      return <int>[];
    }
  }

  static List<Map<String, dynamic>> normalizedTranslationBlocks(
    ImageTranslationResult tr,
  ) {
    final width = (tr.imageWidth ?? 0).toDouble();
    final height = (tr.imageHeight ?? 0).toDouble();
    if (width <= 0 || height <= 0) {
      return [];
    }
    return [
      for (final (rect, text) in translationBubbleEntries(tr, Size(width, height)))
        {
          'x': rect.left / width,
          'y': rect.top / height,
          'width': rect.width / width,
          'height': rect.height / height,
          'text': text,
        },
    ];
  }

  static String _formatSuperResolutionBadge(String modelId) {
    final String lower = modelId.toLowerCase();
    final int scale = OnnxModelStore.instance.superResolutionScaleFor(modelId);
    final String prefix;
    if (lower.contains('span')) {
      prefix = 'SPAN';
    } else if (lower.contains('realesr')) {
      prefix = 'RealESR';
    } else if (lower.contains('dat2')) {
      prefix = 'DAT2';
    } else if (lower.contains('dat')) {
      prefix = 'DAT';
    } else if (lower.contains('hat')) {
      prefix = 'HAT';
    } else if (lower.contains('plksr')) {
      prefix = 'PLKSR';
    } else if (lower.contains('janai')) {
      prefix = 'JaNai';
    } else {
      prefix = 'SR';
    }
    return '$prefix ×$scale';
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
