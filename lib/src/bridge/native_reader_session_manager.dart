import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/model/detail_page_info.dart';
import 'package:jhentai/src/model/gallery_detail.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_thumbnail.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/read_page_info.dart';
import 'package:jhentai/src/model/reader_bookmark.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/archive_download_service.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/image_inpainting_service.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';
import 'package:jhentai/src/service/read_progress_service.dart';
import 'package:jhentai/src/model/read_action.dart';
import 'package:jhentai/src/setting/keyboard_shortcut_setting.dart';
import 'package:jhentai/src/service/reader_bookmark_service.dart';
import 'package:jhentai/src/service/reader_page_super_resolution_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/eh_setting.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/read_setting.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/file_util.dart';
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
  final Map<int, String> lastReloadKeys = <int, String>{};
  final Map<int, GalleryThumbnail> thumbnails = {};
  final Map<int, String> loadedPagePaths = {};
  final Map<int, GalleryImage> transientLanImages = {};
  final Map<int, Future<GalleryImage?>> transientLanRequests = {};
  final Map<int, Future<void>> thumbnailRequests = {};
  int thumbnailsPerPage = 40;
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

/// Manages headless Dart reader sessions backing the native SwiftUI Reader.
class NativeReaderSessionManager {
  static const int _maxTransientLanPages = 32;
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
      'enableTappingToTurnPage':
          nativeReadPrefs?['enableTappingToTurnPage'] ?? true,
      'reverseTurnPageDirection':
          nativeReadPrefs?['reverseTurnPageDirection'] ?? false,
      'enableKeyboardNavigation':
          nativeReadPrefs?['enableKeyboardNavigation'] ?? true,
    };
  }

  Future<void> _translationTail = Future<void>.value();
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
    session.onlinePageHrefs.addAll(initialHrefs);
    if (loadedFirstThumbPage) {
      session.loadedThumbnailPages.add(0);
    }
    session.thumbnails.addAll(initialThumbnails);
    _sessions[sessionId] = session;

    final Map<String, bool>? nativeReadPrefs =
        _nativeReadPrefsLoader != null ? await _nativeReadPrefsLoader() : null;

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

    if (session.source == 'lan') {
      final cachedPath = session.loadedPagePaths[pageIndex];
      if (!forceRefresh &&
          cachedPath != null &&
          await File(cachedPath).exists()) {
        resolvedPath = cachedPath;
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
      final String href = await _resolveOnlinePageHref(session, pageIndex);
      final GalleryImage? hostImage =
          session.source == 'online'
              ? await _fetchOnlineLanImage(session, pageIndex, href)
              : null;
      if (!_isOpen(session)) {
        throw PlatformException(code: 'SESSION_NOT_FOUND');
      }
      final hostPath = hostImage?.path;
      if (hostPath != null) {
        resolvedPath = hostPath;
        width = hostImage?.width;
        height = hostImage?.height;
      } else {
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
          resolvedPath = result.filePath;
          imageUrl = parsedImage.url;
          width = parsedImage.width;
          height = parsedImage.height;
          await _runtime.recordImagePage(href, parsedImage);
          break;
        }
      }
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

    String? translationError;
    String? translatedImagePath;
    bool translationImageEmbedded = false;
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
      );
      final next = _translationTail.then((_) async {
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
            bool repairTimedOut = false;
            final repair = await _inpaintingService
                .detectAndRepair(
                  requestKey: request.cacheKey,
                  sourcePath: input,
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
            } else {
              translationError = 'INPAINT_FALLBACK';
            }
          }
        } catch (_) {
          translationError =
              isTranslated ? 'INPAINT_FALLBACK' : 'TRANSLATION_FAILED';
        } finally {
          _translationOwner = null;
          _activeTranslationKey = null;
          if (!_isOpen(session)) {
            _translationService.removeResult(request.cacheKey);
          }
        }
      });
      _translationTail = next.then<void>(
        (_) {},
        onError: (Object _, StackTrace __) {},
      );
      await next;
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
      'isTranslated': isTranslated,
      'source': session.source,
      'mimeType': _guessMimeType(finalPath),
      if (translatedBlocks != null) 'translatedBlocks': translatedBlocks,
      if (translationError != null) 'translationError': translationError,
      if (translatedImagePath != null)
        'translatedImagePath': translatedImagePath,
      if (translatedImagePath != null)
        'translationImageEmbedded': translationImageEmbedded,
      if (translatedImageWidth != null) 'imageWidth': translatedImageWidth,
      if (translatedImageHeight != null) 'imageHeight': translatedImageHeight,
    };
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
    if (session.source == 'online' && start < end) {
      // Calibrate account thumbnail page size before requesting adjacent pages.
      await _fetchThumbPage(session, 0);
      for (
        int page = start ~/ session.thumbnailsPerPage;
        page <= (end - 1) ~/ session.thumbnailsPerPage;
        page++
      ) {
        await _fetchThumbPage(session, page);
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

    // If the user's EH account uses a different thumbnails-per-page count
    // (e.g. 20 instead of 40), `initialThumbPage` may have recalibrated
    // `session.thumbnailsPerPage`; fetch the corrected page once.
    if (!session.onlinePageHrefs.containsKey(pageIndex) &&
        session.thumbnailsPerPage > 0) {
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
    final groups = translationTextGroups(
      tr.blocks,
      merge: tr.mergeTextBlocks,
      containers: tr.containers,
    );
    final lines = tr.translatedText.split('\n');
    return [
      for (int i = 0; i < groups.length; i++)
        if (_normalizedBlock(tr, groups[i], i, lines, width, height)
            case final block?)
          block,
    ];
  }

  static Map<String, dynamic>? _normalizedBlock(
    ImageTranslationResult tr,
    RecognizedTextGroup group,
    int index,
    List<String> lines,
    double width,
    double height,
  ) {
    final bounds =
        explicitRenderBoundsForRecognizedTextGroup(group, tr.containers) ??
        renderBoundsForRecognizedTextGroup(group, tr.blocks);
    final groupedText =
        index < tr.translatedGroups.length
            ? tr.translatedGroups[index].trim()
            : '';
    final text =
        groupedText.isNotEmpty
            ? groupedText
            : group.blockIndices
                .where((i) => i < lines.length)
                .map((i) => lines[i].trim())
                .where((line) => line.isNotEmpty)
                .join(' ');
    final left = ((bounds.left - 4) / width).clamp(0.0, 1.0);
    final top = ((bounds.top - 3) / height).clamp(0.0, 1.0);
    final right = ((bounds.right + 4) / width).clamp(0.0, 1.0);
    final bottom = ((bounds.bottom + 3) / height).clamp(0.0, 1.0);
    if (text.isEmpty || right <= left || bottom <= top) {
      return null;
    }
    return {
      'x': left,
      'y': top,
      'width': right - left,
      'height': bottom - top,
      'text': text,
    };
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
