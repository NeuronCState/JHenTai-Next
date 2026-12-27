import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/gallery_download/download_path_resolver.dart';
import 'package:jhentai/src/service/gallery_download/gallery_download_service.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/smart_cache_service.dart';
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
  final bool Function()? _canAskLanHost;
  final void Function(String key)? _onCacheHit;

  /// How long the LAN host may take before this device also downloads.
  final Duration _hostHeadStart;

  /// How long the host is skipped after a direct download was faster.
  final Duration _hostBackoff;

  /// Host budget when nothing may be stored here.
  final Duration _zeroStorageHostTimeout;
  DateTime? _hostSlowUntil;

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
    bool Function()? canAskLanHost,
    void Function(String key)? onCacheHit,
    Duration hostHeadStart = const Duration(seconds: 1),
    Duration hostBackoff = const Duration(seconds: 30),
    Duration zeroStorageHostTimeout = const Duration(seconds: 8),
  })  : _cacheDirectoryProvider =
            cacheDirectoryProvider ?? _defaultCacheDirectory,
        _downloadFn = downloadFn ?? _defaultDownload,
        _downloadedImagePathLookup =
            downloadedImagePathLookup ?? _defaultDownloadedImagePathLookup,
        _lanUrlImageFetcher = lanUrlImageFetcher,
        _isZeroStorageMode = isZeroStorageMode,
        _canAskLanHost = canAskLanHost,
        _onCacheHit = onCacheHit ??
            (cacheDirectoryProvider == null
                ? smartCacheService.recordImageAccess
                : null),
        _hostHeadStart = hostHeadStart,
        _hostBackoff = hostBackoff,
        _zeroStorageHostTimeout = zeroStorageHostTimeout;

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
      useAllRoutes: true,
      hedgeAfter: const Duration(milliseconds: 2500),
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

    // 3a. An image already on this device never needs the network or the host.
    final Directory cacheDir = await _cacheDirectoryProvider();
    if (!forceRefresh) {
      final File? existing = await findCompatibleImageCacheFile(
        directory: cacheDir.path,
        url: effectiveUrl,
      );
      if (existing != null && await existing.length() > 0) {
        _onCacheHit?.call(p.basename(existing.path));
        return NativeImageResolveResult(
          filePath: existing.path,
          cached: true,
          mimeType: _guessMimeType(effectiveUrl),
        );
      }
    }

    // 3b. Mobile zero-storage mode: fetch via LAN host and return base64 in RAM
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

    // 4. Deduplicate concurrent downloads for the same cache key.
    final Future<NativeImageResolveResult>? existingFuture = _inFlight[cacheKey];
    if (existingFuture != null && !forceRefresh) {
      return existingFuture;
    }

    final Future<NativeImageResolveResult> downloadFuture = _fetchToCache(
      effectiveUrl: effectiveUrl,
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      headers: headers,
      forceRefresh: forceRefresh,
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
    final LanRequestCancellation cancellation = LanRequestCancellation();
    final ({List<int> bytes, String? mimeType})? remote =
        await _fetchFromHost(effectiveUrl, forceRefresh, cancellation).timeout(
          _zeroStorageHostTimeout,
          onTimeout: () {
            cancellation.cancel();
            return null;
          },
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
      try {
        await _downloadFn(effectiveUrl, tempPath, headers);
      } on Object {
        // This device may only reach the site through the host: wait for it.
        final ({List<int> bytes, String? mimeType})? fromHost =
            await _fetchFromHost(
              effectiveUrl,
              forceRefresh,
              LanRequestCancellation(),
            );
        if (fromHost == null || fromHost.bytes.isEmpty) {
          rethrow;
        }
        return NativeImageResolveResult(
          filePath: '',
          cached: true,
          mimeType: fromHost.mimeType ?? _guessMimeType(effectiveUrl),
          imageBase64: base64Encode(fromHost.bytes),
        );
      }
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

  /// Asks the LAN host; never throws, null means it has no answer.
  Future<({List<int> bytes, String? mimeType})?> _fetchFromHost(
    String url,
    bool forceRefresh,
    LanRequestCancellation cancellation,
  ) async {
    final fetcher = _lanUrlImageFetcher ??
        ((String url, bool refresh) =>
            lanSharingRuntime.fetchUrlImageBytes(
              url: url,
              forceRefresh: refresh,
            ));
    try {
      return await LanRequestOptions(
        priority: LanRequestOptions.current.priority,
        cancellation: cancellation,
      ).run(() => fetcher(url, forceRefresh));
    } on Object {
      return null;
    }
  }

  Future<NativeImageResolveResult?> _hostToCache({
    required String effectiveUrl,
    required Directory cacheDir,
    required String cacheKey,
    required bool forceRefresh,
    required LanRequestCancellation cancellation,
  }) async {
    final ({List<int> bytes, String? mimeType})? remote = await _fetchFromHost(
      effectiveUrl,
      forceRefresh,
      cancellation,
    );
    if (remote == null || remote.bytes.isEmpty || cancellation.isCancelled) {
      return null;
    }
    final String finalPath = p.join(cacheDir.path, cacheKey);
    final File temp = File(
      '$finalPath.lan-${DateTime.now().microsecondsSinceEpoch}',
    );
    try {
      await cacheDir.create(recursive: true);
      await temp.writeAsBytes(remote.bytes, flush: true);
      await temp.rename(finalPath);
      return NativeImageResolveResult(
        filePath: finalPath,
        cached: false,
        mimeType: remote.mimeType ?? _guessMimeType(effectiveUrl),
      );
    } on FileSystemException {
      try {
        await temp.delete();
      } on FileSystemException {
        // Never created, or already renamed.
      }
      return null;
    }
  }

  /// Fills the cache from the LAN host or the site, whichever answers first.
  /// The host gets a short head start; when it loses, it is skipped for a
  /// while so a busy or sleeping computer cannot slow down every image.
  Future<NativeImageResolveResult> _fetchToCache({
    required String effectiveUrl,
    required Directory cacheDir,
    required String cacheKey,
    Map<String, String>? headers,
    required bool forceRefresh,
  }) async {
    final LanRequestCancellation cancellation = LanRequestCancellation();
    Future<NativeImageResolveResult> direct() => _downloadToCache(
      effectiveUrl: effectiveUrl,
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      headers: headers,
    );
    Future<NativeImageResolveResult?> host() => _hostToCache(
      effectiveUrl: effectiveUrl,
      cacheDir: cacheDir,
      cacheKey: cacheKey,
      forceRefresh: forceRefresh,
      cancellation: cancellation,
    );

    if (!(_canAskLanHost?.call() ?? lanSharingRuntime.isMobileOffloadActive)) {
      return direct();
    }
    if (_hostSlowUntil?.isAfter(DateTime.now()) ?? false) {
      try {
        return await direct();
      } on Object {
        final NativeImageResolveResult? fromHost = await host();
        if (fromHost == null) {
          rethrow;
        }
        return fromHost;
      }
    }

    bool hostDone = false;
    final Future<NativeImageResolveResult?> hostResult = host().whenComplete(
      () => hostDone = true,
    );
    final NativeImageResolveResult? early = await hostResult.timeout(
      _hostHeadStart,
      onTimeout: () => null,
    );
    if (early != null) {
      return early;
    }
    if (hostDone) {
      return direct();
    }
    final Completer<NativeImageResolveResult> winner =
        Completer<NativeImageResolveResult>();
    unawaited(
      hostResult.then((NativeImageResolveResult? result) {
        if (result != null && !winner.isCompleted) {
          winner.complete(result);
        }
      }),
    );
    unawaited(
      direct().then(
        (NativeImageResolveResult result) {
          if (!winner.isCompleted) {
            _hostSlowUntil = DateTime.now().add(_hostBackoff);
            winner.complete(result);
          }
          cancellation.cancel();
        },
        onError: (Object error, StackTrace stack) async {
          // The host may still deliver; it completes [winner] itself then.
          final NativeImageResolveResult? fromHost = await hostResult;
          if (fromHost == null && !winner.isCompleted) {
            winner.completeError(error, stack);
          }
        },
      ),
    );
    return winner.future;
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
      if (!await cacheDir.exists()) {
        await cacheDir.create(recursive: true);
      }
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
