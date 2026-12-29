import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../setting/download_setting.dart';
import 'engine/aria2_downloader.dart';
import 'engine/download/app_download_proxy.dart';
import 'engine/download/download_engine.dart';
import 'engine/download/selecting_download_engine.dart';

final TorrentDownloadService torrentDownloadService = TorrentDownloadService();

class _TrackedTorrent {
  _TrackedTorrent({
    required this.gid,
    required this.title,
    required this.saveDir,
    this.torrentFilePath,
    this.magnetUrl,
    this.torrentUrl,
    this.galleryId,
  });

  final String gid;
  final String title;
  final String saveDir;
  final String? torrentFilePath;
  final String? magnetUrl;
  final String? torrentUrl;
  final int? galleryId;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'gid': gid,
        'title': title,
        'saveDir': saveDir,
        if (torrentFilePath != null) 'torrentFilePath': torrentFilePath,
        if (magnetUrl != null) 'magnetUrl': magnetUrl,
        if (torrentUrl != null) 'torrentUrl': torrentUrl,
        if (galleryId != null) 'galleryId': galleryId,
      };

  static _TrackedTorrent? fromJson(Map<String, dynamic> json) {
    final String gid = json['gid']?.toString().trim() ?? '';
    final String title = json['title']?.toString() ?? '';
    final String saveDir = json['saveDir']?.toString().trim() ?? '';
    if (gid.isEmpty || saveDir.isEmpty) {
      return null;
    }
    return _TrackedTorrent(
      gid: gid,
      title: title,
      saveDir: saveDir,
      torrentFilePath: json['torrentFilePath']?.toString(),
      magnetUrl: json['magnetUrl']?.toString(),
      torrentUrl: json['torrentUrl']?.toString(),
      galleryId: json['galleryId'] is num ? (json['galleryId'] as num).toInt() : null,
    );
  }
}

/// Manages `.torrent` file downloads (via [SelectingDownloadEngine], using
/// `aria2c` on desktop) and BitTorrent/magnet resource downloads (via desktop
/// `Aria2DownloadEngine`), with disk persistence across restarts.
class TorrentDownloadService {
  TorrentDownloadService({Directory Function()? torrentsRootDirProvider})
      : _torrentsRootDirProvider = torrentsRootDirProvider;

  static const String _tasksFileName = '.tasks.json';

  final Directory Function()? _torrentsRootDirProvider;
  final Map<String, _TrackedTorrent> _trackedTasks =
      <String, _TrackedTorrent>{};
  bool _loaded = false;

  @visibleForTesting
  void resetForTest() {
    _trackedTasks.clear();
    _loaded = false;
  }

  static String normalizeTorrentUrl(String rawUrl) {
    return rawUrl.trim().replaceFirst(
      'https://exhentai.org/torrent',
      'https://ehtracker.org/get',
    );
  }

  static String sanitizeFileName(String raw, {String fallback = 'gallery'}) {
    final String cleaned = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|\r\n]'), '_')
        .trim();
    if (cleaned.isEmpty) {
      return fallback;
    }
    return cleaned.length > 120 ? cleaned.substring(0, 120) : cleaned;
  }

  bool get isDesktop => !Platform.isIOS && !Platform.isAndroid;

  Aria2DownloadEngine? get _aria2Engine =>
      SelectingDownloadEngine.shared.native is Aria2DownloadEngine
          ? SelectingDownloadEngine.shared.native as Aria2DownloadEngine
          : null;

  Future<bool> isAria2Available() async =>
      isDesktop && (_aria2Engine != null) && await _aria2Engine!.isAvailable();

  Future<Directory> _torrentsRootDir() async {
    final Directory dir = _torrentsRootDirProvider?.call() ??
        Directory(p.join(downloadSetting.downloadPath.value, 'torrents'));
    await dir.create(recursive: true);
    return dir;
  }

  Future<File> _tasksFile() async {
    final Directory root = await _torrentsRootDir();
    return File(p.join(root.path, _tasksFileName));
  }

  Future<void> _ensureLoaded() async {
    if (_loaded) {
      return;
    }
    _loaded = true;
    try {
      final File file = await _tasksFile();
      if (!await file.exists()) {
        return;
      }
      final Object? decoded = jsonDecode(await file.readAsString());
      if (decoded is List) {
        for (final Object? raw in decoded) {
          if (raw is Map) {
            final _TrackedTorrent? item = _TrackedTorrent.fromJson(
              Map<String, dynamic>.from(raw),
            );
            if (item != null) {
              _trackedTasks[item.gid] = item;
            }
          }
        }
      }
    } catch (_) {
      // Corrupt or unreadable task manifest: start fresh rather than crashing.
    }
  }

  Future<void> _saveTrackedTasks() async {
    try {
      final File file = await _tasksFile();
      final File tmp = File('${file.path}.tmp');
      final String encoded = jsonEncode(
        _trackedTasks.values.map((t) => t.toJson()).toList(),
      );
      await tmp.writeAsString(encoded, flush: true);
      await tmp.rename(file.path);
    } catch (_) {
      // Best-effort persistence.
    }
  }

  @visibleForTesting
  Future<void> recordTaskForTest({
    required String gid,
    required String title,
    required String saveDir,
    String? torrentFilePath,
    String? magnetUrl,
    String? torrentUrl,
    int? galleryId,
  }) async {
    await _ensureLoaded();
    _trackedTasks[gid] = _TrackedTorrent(
      gid: gid,
      title: title,
      saveDir: saveDir,
      torrentFilePath: torrentFilePath,
      magnetUrl: magnetUrl,
      torrentUrl: torrentUrl,
      galleryId: galleryId,
    );
    await _saveTrackedTasks();
  }

  @visibleForTesting
  Future<List<Map<String, dynamic>>> readPersistedTasksForTest() async {
    await _ensureLoaded();
    return _trackedTasks.values.map((t) => t.toJson()).toList();
  }

  Future<String> downloadTorrentFile({
    required String torrentUrl,
    required String title,
    int? galleryId,
  }) async {
    final String normalized = normalizeTorrentUrl(torrentUrl);
    final Uri uri = Uri.parse(normalized);
    final Directory root = await _torrentsRootDir();
    final String base = sanitizeFileName(
      galleryId != null ? '${galleryId}_$title' : title,
    );
    final String fileName = base.toLowerCase().endsWith('.torrent')
        ? base
        : '$base.torrent';
    final File targetFile = File(p.join(root.path, fileName));

    final DownloadHandle handle = SelectingDownloadEngine.shared.start(
      DownloadRequest(
        uris: <Uri>[uri],
        targetFile: targetFile,
        proxy: appDownloadProxyFor(uri),
      ),
    );
    await handle.result;
    return targetFile.path;
  }

  Future<Aria2TorrentTaskStatus> startTorrentContentDownload({
    required String title,
    String? torrentUrl,
    String? magnetUrl,
    int? galleryId,
  }) async {
    if (!isDesktop) {
      throw PlatformException(
        code: 'UNSUPPORTED_PLATFORM',
        message: 'Aria2 torrent download is only supported on desktop',
      );
    }
    final Aria2DownloadEngine? engine = _aria2Engine;
    if (engine == null || !await engine.isAvailable()) {
      throw PlatformException(
        code: 'ARIA2_UNAVAILABLE',
        message: 'aria2c binary is not available',
      );
    }
    await _ensureLoaded();

    final Directory root = await _torrentsRootDir();
    final String folder = sanitizeFileName(
      galleryId != null ? '${galleryId}_$title' : title,
    );
    final Directory saveDir = Directory(p.join(root.path, folder));
    await saveDir.create(recursive: true);

    final String trimmedTorrent = torrentUrl?.trim() ?? '';
    final String trimmedMagnet = magnetUrl?.trim() ?? '';
    if (trimmedTorrent.isEmpty && trimmedMagnet.isEmpty) {
      throw PlatformException(
        code: 'INVALID_ARGS',
        message: 'Either torrentUrl or magnetUrl is required',
      );
    }

    final Uri proxyTarget = Uri.parse(
      trimmedTorrent.isNotEmpty
          ? normalizeTorrentUrl(trimmedTorrent)
          : 'https://ehtracker.org/',
    );
    final DownloadProxy proxy = appDownloadProxyFor(proxyTarget);

    String gid;
    String? savedTorrentFilePath;
    if (trimmedTorrent.isNotEmpty) {
      try {
        final String filePath = await downloadTorrentFile(
          torrentUrl: trimmedTorrent,
          title: title,
          galleryId: galleryId,
        );
        savedTorrentFilePath = filePath;
        final Uint8List bytes = await File(filePath).readAsBytes();
        gid = await engine.addTorrentBytes(
          torrentBytes: bytes,
          saveDir: saveDir,
          proxy: proxy,
        );
      } catch (_) {
        if (trimmedMagnet.isEmpty) {
          rethrow;
        }
        gid = await engine.addMagnetUri(
          magnetUri: trimmedMagnet,
          saveDir: saveDir,
          proxy: proxy,
        );
      }
    } else {
      gid = await engine.addMagnetUri(
        magnetUri: trimmedMagnet,
        saveDir: saveDir,
        proxy: proxy,
      );
    }

    _trackedTasks[gid] = _TrackedTorrent(
      gid: gid,
      title: title,
      saveDir: saveDir.path,
      torrentFilePath: savedTorrentFilePath,
      magnetUrl: trimmedMagnet.isEmpty ? null : trimmedMagnet,
      torrentUrl: trimmedTorrent.isEmpty ? null : trimmedTorrent,
      galleryId: galleryId,
    );
    await _saveTrackedTasks();
    return engine.tellTorrentStatus(gid, fallbackTitle: title);
  }

  Future<Aria2TorrentTaskStatus> _synthesizeOfflineStatus(
    _TrackedTorrent entry,
  ) async {
    final List<String> files = <String>[];
    bool hasAria2Control = false;
    int totalExistingBytes = 0;
    try {
      final Directory dir = Directory(entry.saveDir);
      if (await dir.exists()) {
        await for (final FileSystemEntity entity in dir.list(recursive: true)) {
          if (entity is File) {
            if (entity.path.endsWith('.aria2')) {
              hasAria2Control = true;
            } else {
              files.add(entity.path);
              totalExistingBytes += await entity.length();
            }
          }
        }
      }
    } catch (_) {
      // Directory inspection is best-effort.
    }

    final bool complete = files.isNotEmpty && !hasAria2Control;
    return Aria2TorrentTaskStatus(
      gid: entry.gid,
      title: entry.title,
      status: complete ? 'complete' : 'paused',
      completedBytes: complete ? totalExistingBytes : 0,
      totalBytes: complete ? totalExistingBytes : 0,
      downloadSpeed: 0,
      saveDir: entry.saveDir,
      files: files,
    );
  }

  Future<List<Aria2TorrentTaskStatus>> listTasks() async {
    await _ensureLoaded();
    if (_trackedTasks.isEmpty) {
      return const <Aria2TorrentTaskStatus>[];
    }
    final bool hasAria2 = await isAria2Available();
    final Aria2DownloadEngine? engine = hasAria2 ? _aria2Engine : null;
    final List<Aria2TorrentTaskStatus> results = <Aria2TorrentTaskStatus>[];
    for (final _TrackedTorrent entry in _trackedTasks.values.toList().reversed) {
      if (engine != null) {
        try {
          results.add(
            await engine.tellTorrentStatus(
              entry.gid,
              fallbackTitle: entry.title,
            ),
          );
          continue;
        } catch (_) {
          // aria2c likely restarted; fall back to disk-backed paused/complete status.
        }
      }
      results.add(await _synthesizeOfflineStatus(entry));
    }
    return results;
  }

  Future<void> controlTask(String gid, String action) async {
    await _ensureLoaded();
    final Aria2DownloadEngine? engine = _aria2Engine;
    if (action == 'remove') {
      if (engine != null && await engine.isAvailable()) {
        try {
          await engine.removeGid(gid);
        } catch (_) {
          // Task may already be gone from aria2c memory after restart.
        }
      }
      _trackedTasks.remove(gid);
      await _saveTrackedTasks();
      return;
    }

    if (engine == null || !await engine.isAvailable()) {
      throw PlatformException(
        code: 'ARIA2_UNAVAILABLE',
        message: 'aria2c binary is not available',
      );
    }
    switch (action) {
      case 'pause':
        await engine.pauseGid(gid);
        break;
      case 'resume':
        try {
          await engine.unpauseGid(gid);
        } catch (_) {
          final _TrackedTorrent? entry = _trackedTasks[gid];
          if (entry == null) {
            rethrow;
          }
          final Directory saveDir = Directory(entry.saveDir);
          await saveDir.create(recursive: true);
          final Uri proxyTarget = Uri.parse(
            (entry.torrentUrl != null && entry.torrentUrl!.isNotEmpty)
                ? normalizeTorrentUrl(entry.torrentUrl!)
                : 'https://ehtracker.org/',
          );
          final DownloadProxy proxy = appDownloadProxyFor(proxyTarget);

          String newGid;
          if (entry.torrentFilePath != null &&
              await File(entry.torrentFilePath!).exists()) {
            final Uint8List bytes =
                await File(entry.torrentFilePath!).readAsBytes();
            newGid = await engine.addTorrentBytes(
              torrentBytes: bytes,
              saveDir: saveDir,
              proxy: proxy,
            );
          } else if (entry.magnetUrl != null && entry.magnetUrl!.isNotEmpty) {
            newGid = await engine.addMagnetUri(
              magnetUri: entry.magnetUrl!,
              saveDir: saveDir,
              proxy: proxy,
            );
          } else {
            rethrow;
          }
          _trackedTasks.remove(gid);
          _trackedTasks[newGid] = _TrackedTorrent(
            gid: newGid,
            title: entry.title,
            saveDir: entry.saveDir,
            torrentFilePath: entry.torrentFilePath,
            magnetUrl: entry.magnetUrl,
            torrentUrl: entry.torrentUrl,
            galleryId: entry.galleryId,
          );
          await _saveTrackedTasks();
        }
        break;
      default:
        throw PlatformException(
          code: 'INVALID_ARGS',
          message: 'Unsupported torrent task action: $action',
        );
    }
  }
}
