import 'package:get/get.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';
import 'package:jhentai/src/service/app_release_update/app_release_download.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/app_release_update/release_asset_matcher.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

export 'package:jhentai/src/service/app_release_update/app_release_download.dart'
    show AppReleaseDownloadPhase;

class AppReleasePageState {
  /// Whether the newest release has been loaded (network or cache).
  LoadingState loadingState = LoadingState.idle;

  /// Newest release for the active channel, null when none is known.
  GithubRelease? release;

  /// Whether [release] is strictly newer than the running app.
  bool hasUpdate = false;

  /// Whether [release] came from the persisted cache instead of the network.
  bool isFromCache = false;

  /// `version+buildNumber` of the running app.
  String currentVersion = '';

  /// Error text of the last failed check.
  String? checkError;

  /// Active update channel (`stable` by default).
  Rx<AppReleaseChannel> selectedChannel = AppReleaseChannel.stable.obs;

  /// User-selected package edition (`full` or `lite`), defaulting to the
  /// running app's edition.
  Rx<AppReleaseEdition> selectedEdition = currentAppReleaseEdition().obs;

  /// Matched Full asset for the current platform, if present in the release.
  Rx<GithubReleaseAsset?> fullAsset = Rx<GithubReleaseAsset?>(null);

  /// Matched Lite asset for the current platform, if present in the release.
  Rx<GithubReleaseAsset?> liteAsset = Rx<GithubReleaseAsset?>(null);

  /// The asset matching the current platform and [selectedEdition], null when
  /// there is none (or on iOS, which never offers an in-app download).
  Rx<GithubReleaseAsset?> matchedAsset = Rx<GithubReleaseAsset?>(null);

  /// Whether the matched package is already fully on disk.
  RxBool downloaded = false.obs;

  /// Shared download state mirrored from [appReleaseDownloadService].
  Rx<AppReleaseDownloadPhase> downloadPhase = AppReleaseDownloadPhase.idle.obs;

  RxInt receivedBytes = 0.obs;

  RxInt totalBytes = 0.obs;

  RxDouble bytesPerSecond = 0.0.obs;

  /// Error text of the last failed download.
  RxnString downloadError = RxnString();
}
