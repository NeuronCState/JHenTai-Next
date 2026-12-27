import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:get/get.dart';
import 'package:jhentai/src/service/engine/download/app_download_proxy.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/engine/download/selecting_download_engine.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:path/path.dart' as p;

import 'github_release.dart';

/// Phases of the release package download.
enum AppReleaseDownloadPhase { idle, running, paused, completed, failed }

/// Replaced by tests to keep downloads out of the real data directory.
@visibleForTesting
Directory Function()? appReleaseDownloadDirOverride;

/// Where release packages are stored: inside the app's visible data root, so
/// the files survive in a place the user can reach with a file manager (the
/// visible directory on Android) or a desktop file browser.
Directory appReleaseDownloadDir() {
  return appReleaseDownloadDirOverride?.call() ??
      Directory(p.join(pathService.getVisibleDir().path, 'JHTData', 'updates'));
}

/// The target file for [asset] of release [tagName]. The tag prefixes the
/// asset name so consecutive versions never collide.
File appReleaseTargetFile(String tagName, GithubReleaseAsset asset) {
  final String safeTag = tagName.replaceAll(RegExp(r'[^0-9A-Za-z._-]'), '_');
  return File(p.join(appReleaseDownloadDir().path, '$safeTag-${asset.name}'));
}

/// Whether the package for [tagName] / [asset] is already fully downloaded.
Future<bool> isAppReleaseDownloaded(
  String tagName,
  GithubReleaseAsset asset,
) async {
  final File file = appReleaseTargetFile(tagName, asset);
  if (asset.sizeBytes > 0 && await file.exists()) {
    return await file.length() == asset.sizeBytes;
  }
  return await file.exists();
}

/// Human-friendly relative path for Android where users need to locate the APK
/// in a file manager.
String readableDownloadPath(String filePath) {
  final String normalized = filePath.replaceAll('\\', '/');
  const String marker = 'JHTData/updates/';
  final int index = normalized.indexOf(marker);
  if (index >= 0) {
    return normalized.substring(index);
  }
  return filePath;
}

/// Reveals [filePath] in the desktop file browser (Finder / Explorer / the
/// freedesktop file manager). A no-op on other platforms.
Future<void> openContainingFolder(String filePath) async {
  try {
    if (Platform.isMacOS) {
      await Process.run('open', <String>['-R', filePath]);
    } else if (Platform.isWindows) {
      // Explorer often reports a non-zero exit code even on success.
      await Process.run('explorer.exe', <String>['/select', filePath]);
    } else if (Platform.isLinux) {
      await Process.run('xdg-open', <String>[p.dirname(filePath)]);
    }
  } on Object catch (e, s) {
    log.error('openContainingFolder failed for $filePath', e, s);
  }
}

/// Singleton download manager that owns the active release package download so
/// leaving the release page (or closing the native sheet) never cancels it.
final AppReleaseDownloadService appReleaseDownloadService =
    AppReleaseDownloadService();

class AppReleaseDownloadService {
  final Rx<AppReleaseDownloadPhase> phase = AppReleaseDownloadPhase.idle.obs;
  final RxInt receivedBytes = 0.obs;
  final RxInt totalBytes = 0.obs;
  final RxDouble bytesPerSecond = 0.0.obs;
  final RxnString error = RxnString();
  final RxnString activeTagName = RxnString();
  final RxnString activeAssetName = RxnString();
  final RxnString activeFilePath = RxnString();

  DownloadHandle? _handle;
  StreamSubscription<DownloadProgress>? _subscription;

  bool isActiveFor(String tagName, String assetName) =>
      activeTagName.value == tagName && activeAssetName.value == assetName;

  bool get isBusy =>
      phase.value == AppReleaseDownloadPhase.running ||
      phase.value == AppReleaseDownloadPhase.paused;

  Future<void> start({
    required String tagName,
    required GithubReleaseAsset asset,
    DownloadEngine? engineOverride,
  }) async {
    if (isBusy) {
      return;
    }
    final DownloadEngine engine =
        engineOverride ?? SelectingDownloadEngine.shared;
    await appReleaseDownloadDir().create(recursive: true);
    final File targetFile = appReleaseTargetFile(tagName, asset);
    final Uri uri = Uri.parse(asset.downloadUrl);

    try {
      final DownloadHandle handle = engine.start(
        DownloadRequest(
          uris: <Uri>[uri],
          targetFile: targetFile,
          proxy: appDownloadProxyFor(uri),
          expectedSize: asset.sizeBytes > 0 ? asset.sizeBytes : null,
        ),
      );
      _handle = handle;
      activeTagName.value = tagName;
      activeAssetName.value = asset.name;
      activeFilePath.value = targetFile.path;
      error.value = null;
      phase.value = AppReleaseDownloadPhase.running;
      totalBytes.value = asset.sizeBytes;
      receivedBytes.value = await engine.partialBytes(targetFile);
      bytesPerSecond.value = 0;

      await _subscription?.cancel();
      _subscription = handle.progress.listen(
        _onProgress,
        onDone: () => _subscription = null,
      );

      await handle.result;
      phase.value = AppReleaseDownloadPhase.completed;
      if (asset.sizeBytes > 0) {
        receivedBytes.value = asset.sizeBytes;
      }
      if (Platform.isAndroid) {
        toast('updateDownloadCompleted'.tr);
      }
    } on DownloadCancelledException {
      if (phase.value != AppReleaseDownloadPhase.completed) {
        phase.value = AppReleaseDownloadPhase.idle;
      }
    } on DownloadException catch (e) {
      phase.value = AppReleaseDownloadPhase.failed;
      error.value = e.message;
    } on Object catch (e, s) {
      log.error('AppReleaseDownloadService download failed', e, s);
      phase.value = AppReleaseDownloadPhase.failed;
      error.value = e.toString();
    } finally {
      _handle = null;
    }
  }

  void _onProgress(DownloadProgress progress) {
    phase.value = switch (progress.status) {
      DownloadStatus.running => AppReleaseDownloadPhase.running,
      DownloadStatus.paused => AppReleaseDownloadPhase.paused,
      DownloadStatus.verifying => AppReleaseDownloadPhase.running,
      DownloadStatus.completed => AppReleaseDownloadPhase.completed,
      DownloadStatus.failed => AppReleaseDownloadPhase.failed,
      DownloadStatus.cancelled => AppReleaseDownloadPhase.idle,
    };
    receivedBytes.value = progress.receivedBytes;
    if (progress.totalBytes != null) {
      totalBytes.value = progress.totalBytes!;
    }
    bytesPerSecond.value = progress.bytesPerSecond;
  }

  Future<void> pause() async {
    if (phase.value != AppReleaseDownloadPhase.running) {
      return;
    }
    await _handle?.pause();
    phase.value = AppReleaseDownloadPhase.paused;
  }

  Future<void> resume() async {
    if (phase.value != AppReleaseDownloadPhase.paused) {
      return;
    }
    await _handle?.resume();
    phase.value = AppReleaseDownloadPhase.running;
  }

  Future<void> cancel() async {
    await _handle?.cancel(keepPartial: true);
    if (phase.value != AppReleaseDownloadPhase.completed) {
      phase.value = AppReleaseDownloadPhase.idle;
    }
  }

  Future<void> deletePackage({
    required String tagName,
    required GithubReleaseAsset asset,
  }) async {
    if (isBusy && isActiveFor(tagName, asset.name)) {
      await cancel();
    }
    final File file = appReleaseTargetFile(tagName, asset);
    if (await file.exists()) {
      await file.delete();
    }
    if (isActiveFor(tagName, asset.name)) {
      phase.value = AppReleaseDownloadPhase.idle;
      receivedBytes.value = 0;
      totalBytes.value = 0;
      bytesPerSecond.value = 0;
      error.value = null;
    }
  }

  Map<String, dynamic> statusJson({
    String? tagName,
    String? assetName,
  }) {
    final bool matches =
        tagName == null ||
        assetName == null ||
        isActiveFor(tagName, assetName);
    return <String, dynamic>{
      'phase':
          matches ? phase.value.name : AppReleaseDownloadPhase.idle.name,
      'receivedBytes': matches ? receivedBytes.value : 0,
      'totalBytes': matches ? totalBytes.value : 0,
      'bytesPerSecond': matches ? bytesPerSecond.value : 0.0,
      'error': matches ? error.value : null,
      'tagName': activeTagName.value,
      'assetName': activeAssetName.value,
      'filePath': activeFilePath.value,
    };
  }
}
