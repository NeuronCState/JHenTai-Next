import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as p;

class NativeImageResolveResult {
  final String filePath;
  final bool cached;
  final String? mimeType;
  final String? imageBase64;

  const NativeImageResolveResult({
    required this.filePath,
    required this.cached,
    this.mimeType,
    this.imageBase64,
  });

  Map<String, dynamic> toMap() => <String, dynamic>{
        'filePath': filePath,
        'cached': cached,
        'mimeType': mimeType,
        if (imageBase64 != null) 'imageBase64': imageBase64,
      };
}

typedef NativeImageDownloadFn = Future<void> Function(
  String url,
  String targetPath,
  Map<String, String>? headers,
);

/// Resolves remote EH/EXHentai/local/downloaded image URLs into local cached
/// filesystem paths so native SwiftUI never hits EH URLs directly without
/// cookies, proxy, or domain-fronting.
class NativeImageResolver {
  final Future<Directory> Function() _cacheDirectoryProvider;
  final NativeImageDownloadFn _downloadFn;
  final Future<String?> Function(int galleryId, int pageIndex)?
      _downloadedImagePathLookup;
  final Future<({List<int> bytes, String? mimeType})?> Function(
    String url,
    bool forceRefresh,
  )? _lanUrlImageFetcher;
  final bool Function()? _isZeroStorageMode;

  final Map<String, Future<NativeImageResolveResult>> _inFlight =
      <String, Future<NativeImageResolveResult>>{};

  NativeImageResolver({
    Future<Directory> Function()? cacheDirectoryProvider,
    NativeImageDownloadFn? downloadFn,
    Future<String?> Function(int galleryId, int pageIndex)?
        downloadedImagePathLookup,
    Future<({List<int> bytes, String? mimeType})?> Function(
      String url,
      bool forceRefresh,
    )? lanUrlImageFetcher,
    bool Function()? isZeroStorageMode,
  })  : _cacheDirectoryProvider =
            cacheDirectoryProvider ?? _defaultCacheDirectory,
        _downloadFn = downloadFn ?? _defaultDownload,
        _downloadedImagePathLookup =
            downloadedImagePathLookup ?? _defaultDownloadedImagePathLookup,
        _lanUrlImageFetcher = lanUrlImageFetcher,
        _isZeroStorageMode = isZeroStorageMode;

  static Future<Directory> _defaultCacheDirectory() async {
    final Directory dir = Directory(
      p.join(pathService.tempDir.path, PathService.smartCacheFolderName),
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  static Future<void> _defaultDownload(
    String url,
    String targetPath,
    Map<String, String>? headers,
  ) async {
    await ehRequest.download(
      url: url,
      path: targetPath,
      deleteOnError: true,
    );
  }

  static Future<String?> _defaultDownloadedImagePathLookup(
    int galleryId,
    int pageIndex,
  ) async {
    final GalleryDownloadInfo? info =
        galleryDownloadService.galleryDownloadInfos[galleryId];
    if (info == null) {
      return null;
    }

    final image = pageIndex == 0 ? info.coverImage : await info.imageAt(pageIndex);
    final String? relPath = image?.path;
    if (relPath == null || relPath.isEmpty) {
      return null;
    }
    final String absPath =
        DownloadPathResolver.computeImageDownloadAbsolutePathFromRelativePath(
      relPath,
    );
    final File file = File(absPath);
    if (await file.exists() && await file.length() > 0) {
      return absPath;
    }
    return null;
  }

  Future<NativeImageResolveResult> resolveImagePath({
    required String url,
    Map<String, String>? headers,
    int? galleryId,
    int? pageIndex,
    bool forceRefresh = false,
  }) async {
    final String trimmed = url.trim();

    // 1. Check downloaded gallery image first when galleryId & pageIndex provided.
    final Future<String?> Function(int, int)? lookup =
        _downloadedImagePathLookup;
    if (!forceRefresh &&
        galleryId != null &&
        pageIndex != null &&
        lookup != null) {
      final String? downloadedPath = await lookup(galleryId, pageIndex);
      if (downloadedPath != null) {
        return NativeImageResolveResult(
          filePath: downloadedPath,
          cached: true,
          mimeType: _guessMimeType(downloadedPath),
        );
      }
    }

    // 2. Local file path or file:// URI.
    final String? localPath = _extractLocalFilePath(trimmed);
    if (localPath != null) {
      final File localFile = File(localPath);
      if (await localFile.exists()) {
        return NativeImageResolveResult(
          filePath: localFile.path,
          cached: true,
          mimeType: _guessMimeType(localFile.path),
        );
      }
      throw FileSystemException('Local image file does not exist', localPath);
    }

    if (trimmed.isEmpty) {
      throw ArgumentError('Image url cannot be empty');
    }

    // 3. Apply EH host rewrite (`s.exhentai.org` -> `ehgt.org`).
    final String effectiveUrl = effectiveEHImageUrl(trimmed);
    final String cacheKey = normalizedImageCacheKey(effectiveUrl);

    // 3a. Mobile zero-storage mode: fetch via LAN host and return base64 in RAM
    //     without persisting any image file to mobile flash storage.
    final bool zeroStorage =
        _isZeroStorageMode?.call() ?? lanSharingRuntime.isMobileZeroStorageActive;
    if (zeroStorage) {
      final Future<NativeImageResolveResult>? existingFuture =
          _inFlight[cacheKey];
      if (existingFuture != null && !forceRefresh) {
        return existingFuture;
      }
      final Future<NativeImageResolveResult> remoteFuture =
          _resolveZeroStorage(
            effectiveUrl: effectiveUrl,
            cacheKey: cacheKey,
            headers: headers,
            forceRefresh: forceRefresh,
          );
      _inFlight[cacheKey] = remoteFuture;
      try {
        return await remoteFuture;
      } finally {
        if (identical(_inFlight[cacheKey], remoteFuture)) {
          _inFlight.remove(cacheKey);
        }
      }
    }

    final Directory cacheDir = await _cacheDirectoryProvider();
    if (!await cacheDir.exists()) {
      await cacheDir.create(recursive: true);
    }

    if (!forceRefresh) {
      final File? existing = await findCompatibleImageCacheFile(
        directory: cacheDir.path,
        url: effectiveUrl,
      );
      if (existing != null && await existing.length() > 0) {
        return NativeImageResolveResult(
          filePath: existing.path,
          cached: true,
          mimeType: _guessMimeType(effectiveUrl),
        );
      }
    }

    // 4. Deduplicate concurrent downloads for the same cache key.
    final Future<NativeImageResolveResult>? existingFuture = _inFlight[cacheKey];
    if (existingFuture != null && !forceRefresh) {
      return existingFuture;
    }

    final Future<NativeImageResolveResult> downloadFuture = _downloadToCache(
      effectiveUrl: effectiveUrl,
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      headers: headers,
    );

    _inFlight[cacheKey] = downloadFuture;
    try {
      return await downloadFuture;
    } finally {
      if (identical(_inFlight[cacheKey], downloadFuture)) {
        _inFlight.remove(cacheKey);
      }
    }
  }

  Future<NativeImageResolveResult> _resolveZeroStorage({
    required String effectiveUrl,
    required String cacheKey,
    Map<String, String>? headers,
    required bool forceRefresh,
  }) async {
    final fetcher = _lanUrlImageFetcher ??
        ((String url, bool refresh) =>
            lanSharingRuntime.fetchUrlImageBytes(
              url: url,
              forceRefresh: refresh,
            ));
    final ({List<int> bytes, String? mimeType})? remote = await fetcher(
      effectiveUrl,
      forceRefresh,
    );
    if (remote != null && remote.bytes.isNotEmpty) {
      return NativeImageResolveResult(
        filePath: '',
        cached: true,
        mimeType: remote.mimeType ?? _guessMimeType(effectiveUrl),
        imageBase64: base64Encode(remote.bytes),
      );
    }

    // Fallback when host couldn't reach EH: fetch into a short-lived temp file,
    // read bytes into RAM, immediately delete the temp file, and push to host.
    final Directory tempDir = await Directory.systemTemp.createTemp(
      'jh-lan-img-',
    );
    final String tempPath = p.join(tempDir.path, 'img');
    try {
      await _downloadFn(effectiveUrl, tempPath, headers);
      final File tempFile = File(tempPath);
      if (!await tempFile.exists() || await tempFile.length() == 0) {
        throw const FileSystemException('Downloaded image file is empty');
      }
      final List<int> bytes = await tempFile.readAsBytes();
      unawaited(
        lanSharingRuntime.trustService.pushCacheFileToServer(cacheKey, bytes),
      );
      return NativeImageResolveResult(
        filePath: '',
        cached: false,
        mimeType: _guessMimeType(effectiveUrl),
        imageBase64: base64Encode(bytes),
      );
    } finally {
      try {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      } on Object {
        // Best-effort cleanup.
      }
    }
  }

  Future<NativeImageResolveResult> _downloadToCache({
    required String effectiveUrl,
    required Directory cacheDir,
    required String cacheKey,
    Map<String, String>? headers,
  }) async {
    final String finalPath = p.join(cacheDir.path, cacheKey);
    final String tempPath =
        '$finalPath.tmp.${DateTime.now().microsecondsSinceEpoch}';

    try {
      await _downloadFn(effectiveUrl, tempPath, headers);
      final File tempFile = File(tempPath);
      if (!await tempFile.exists() || await tempFile.length() == 0) {
        throw const FileSystemException('Downloaded image file is empty');
      }
      await tempFile.rename(finalPath);
      return NativeImageResolveResult(
        filePath: finalPath,
        cached: false,
        mimeType: _guessMimeType(effectiveUrl),
      );
    } catch (_) {
      final File tempFile = File(tempPath);
      if (await tempFile.exists()) {
        await tempFile.delete().catchError((_) => tempFile);
      }
      rethrow;
    }
  }

  String? _extractLocalFilePath(String raw) {
    if (raw.startsWith('file://')) {
      return Uri.tryParse(raw)?.toFilePath();
    }
    if (raw.startsWith('/')) {
      return raw;
    }
    return null;
  }

  String? _guessMimeType(String pathOrUrl) {
    final String lower = pathOrUrl.toLowerCase();
    if (lower.contains('.png')) {
      return 'image/png';
    }
    if (lower.contains('.webp')) {
      return 'image/webp';
    }
    if (lower.contains('.gif')) {
      return 'image/gif';
    }
    if (lower.contains('.avif')) {
      return 'image/avif';
    }
    if (lower.contains('.jpg') || lower.contains('.jpeg')) {
      return 'image/jpeg';
    }
    return null;
  }
}
