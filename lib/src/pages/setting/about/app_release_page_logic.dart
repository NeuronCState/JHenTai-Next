import 'dart:async';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/service/app_release_update/app_release_download.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/app_release_update/release_asset_matcher.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/engine/download/selecting_download_engine.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart' as p;

import 'app_release_page_state.dart';

/// Drives the in-app update release page: check, channel/edition switch,
/// render, and download delegated to [appReleaseDownloadService] so leaving the
/// page never interrupts an active download.
class AppReleasePageLogic extends GetxController {
  final AppReleasePageState state = AppReleasePageState();

  /// Replaced by tests to run the page logic without the shared engine.
  DownloadEngine engine = SelectingDownloadEngine.shared;

  final List<Worker> _workers = <Worker>[];

  @override
  void onInit() {
    super.onInit();
    state.selectedChannel.value = appReleaseCheckService.channel.value;
    state.selectedEdition.value = currentAppReleaseEdition();
    _workers.addAll(<Worker>[
      ever(appReleaseDownloadService.phase, (_) => _syncDownloadState()),
      ever(appReleaseDownloadService.receivedBytes, (_) => _syncDownloadState()),
      ever(appReleaseDownloadService.totalBytes, (_) => _syncDownloadState()),
      ever(
        appReleaseDownloadService.bytesPerSecond,
        (_) => _syncDownloadState(),
      ),
      ever(appReleaseDownloadService.error, (_) => _syncDownloadState()),
      ever(
        appReleaseDownloadService.activeAssetName,
        (_) => _syncDownloadState(),
      ),
    ]);
    refreshCheck(force: false);
  }

  @override
  void onClose() {
    for (final Worker worker in _workers) {
      worker.dispose();
    }
    _workers.clear();
    // Intentionally do NOT cancel appReleaseDownloadService here so downloads
    // keep running after navigating away.
    super.onClose();
  }

  /// Re-runs the release check. A manual tap goes to the network.
  Future<void> refreshCheck({required bool force}) async {
    if (state.loadingState == LoadingState.loading) {
      return;
    }
    state.loadingState = LoadingState.loading;
    update();

    final AppReleaseCheckResult result = await appReleaseCheckService.checkNow(
      force: force,
    );
    await _applyCheckResult(result);
  }

  /// Switches between stable and prerelease update channels.
  Future<void> selectChannel(AppReleaseChannel channel) async {
    state.selectedChannel.value = channel;
    state.loadingState = LoadingState.loading;
    update();

    final AppReleaseCheckResult result = await appReleaseCheckService
        .setChannel(channel);
    await _applyCheckResult(result);
  }

  /// Switches between Full and Lite packages for the current release.
  Future<void> selectEdition(AppReleaseEdition edition) async {
    if (state.selectedEdition.value == edition) {
      return;
    }
    state.selectedEdition.value = edition;
    await _applySelectedAsset();
    update();
  }

  Future<void> _applyCheckResult(AppReleaseCheckResult result) async {
    state.currentVersion = result.currentVersion;
    state.checkError = result.error;
    state.isFromCache = result.fromCache;
    state.hasUpdate = result.hasUpdate;
    state.selectedChannel.value = result.channel;
    state.release = result.latestRelease;
    // Show cached release notes with an offline banner instead of an error screen.
    state.loadingState =
        result.latestRelease != null || result.succeeded
            ? LoadingState.success
            : LoadingState.error;
    await _resolveMatchedAssets(result.latestRelease);
    update();
  }

  /// Picks both Full and Lite download assets for the platform the app runs on.
  Future<void> _resolveMatchedAssets(GithubRelease? release) async {
    state.downloaded.value = false;
    if (release == null) {
      state.fullAsset.value = null;
      state.liteAsset.value = null;
      state.matchedAsset.value = null;
      return;
    }

    final AppReleasePlatform platform = currentAppReleasePlatform();
    final List<String> abis =
        platform == AppReleasePlatform.android
            ? await _deviceAbis()
            : androidAbiPreference;
    final ({GithubReleaseAsset? full, GithubReleaseAsset? lite}) pair =
        matchedEditionAssets(
          release.assets,
          platform,
          androidAbis: abis,
          desktopArchitecture: currentDesktopArchitecture(),
        );
    state.fullAsset.value = pair.full;
    state.liteAsset.value = pair.lite;
    await _applySelectedAsset();
  }

  Future<void> _applySelectedAsset() async {
    final GithubRelease? release = state.release;
    if (release == null) {
      state.matchedAsset.value = null;
      state.downloaded.value = false;
      _syncDownloadState();
      return;
    }

    final AppReleaseEdition edition = state.selectedEdition.value;
    GithubReleaseAsset? asset =
        edition == AppReleaseEdition.lite
            ? state.liteAsset.value
            : state.fullAsset.value;
    state.matchedAsset.value = asset;
    state.downloaded.value =
        asset != null && await isAppReleaseDownloaded(release.tagName, asset);
    _syncDownloadState();
  }

  void _syncDownloadState() {
    final GithubRelease? release = state.release;
    final GithubReleaseAsset? asset = state.matchedAsset.value;
    if (release != null &&
        asset != null &&
        appReleaseDownloadService.isActiveFor(release.tagName, asset.name)) {
      state.downloadPhase.value = appReleaseDownloadService.phase.value;
      state.receivedBytes.value = appReleaseDownloadService.receivedBytes.value;
      state.totalBytes.value = appReleaseDownloadService.totalBytes.value;
      state.bytesPerSecond.value =
          appReleaseDownloadService.bytesPerSecond.value;
      state.downloadError.value = appReleaseDownloadService.error.value;
      if (state.downloadPhase.value == AppReleaseDownloadPhase.completed) {
        state.downloaded.value = true;
      }
    } else if (state.downloaded.value) {
      state.downloadPhase.value = AppReleaseDownloadPhase.completed;
      state.downloadError.value = null;
    } else {
      state.downloadPhase.value = AppReleaseDownloadPhase.idle;
      state.receivedBytes.value = 0;
      state.totalBytes.value = 0;
      state.bytesPerSecond.value = 0;
      state.downloadError.value = null;
    }
    update();
  }

  /// The device's ABI preference order, e.g. `[arm64-v8a, armeabi-v7a]`.
  Future<List<String>> _deviceAbis() async {
    if (!Platform.isAndroid) {
      return androidAbiPreference;
    }
    try {
      final AndroidDeviceInfo info = await DeviceInfoPlugin().androidInfo;
      if (info.supportedAbis.isNotEmpty) {
        return info.supportedAbis;
      }
    } on Object catch (e, s) {
      log.error('AppReleasePageLogic read ABIs failed', e, s);
    }
    return androidAbiPreference;
  }

  /// Starts (or restarts) the release package download.
  Future<void> startDownload() async {
    final GithubRelease? release = state.release;
    final GithubReleaseAsset? asset = state.matchedAsset.value;
    if (release == null || asset == null) {
      return;
    }
    await appReleaseDownloadService.start(
      tagName: release.tagName,
      asset: asset,
      engineOverride: engine,
    );
    _syncDownloadState();
  }

  Future<void> pauseDownload() async {
    await appReleaseDownloadService.pause();
    _syncDownloadState();
  }

  Future<void> resumeDownload() async {
    await appReleaseDownloadService.resume();
    _syncDownloadState();
  }

  /// Cancels the download. Partial data is kept so the next attempt resumes.
  Future<void> cancelDownload() async {
    await appReleaseDownloadService.cancel();
    _syncDownloadState();
  }

  /// Deletes the downloaded package (e.g. to fetch a rebuilt release).
  Future<void> deleteDownloadedPackage() async {
    final GithubRelease? release = state.release;
    final GithubReleaseAsset? asset = state.matchedAsset.value;
    if (release == null || asset == null) {
      return;
    }
    await appReleaseDownloadService.deletePackage(
      tagName: release.tagName,
      asset: asset,
    );
    state.downloaded.value = false;
    _syncDownloadState();
  }

  /// Absolute path of the downloaded package, for display and for revealing
  /// it in the desktop file browser.
  String? downloadedFilePath() {
    final GithubRelease? release = state.release;
    final GithubReleaseAsset? asset = state.matchedAsset.value;
    if (release == null || asset == null) {
      return null;
    }
    return appReleaseTargetFile(release.tagName, asset).path;
  }

  /// The folder the downloaded package lives in (shown under the buttons).
  String? downloadDirectoryPath() {
    final String? filePath = downloadedFilePath();
    return filePath == null ? null : p.dirname(filePath);
  }

  /// Marks the current release as dismissed so the silent check stops
  /// prompting for it.
  Future<void> dismissCurrentRelease() async {
    final GithubRelease? release = state.release;
    if (release != null) {
      await appReleaseCheckService.dismiss(release.tagName);
    }
  }
}
