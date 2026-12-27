import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;

import 'package:dio/dio.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/consts/jh_consts.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../jh_service.dart';
import 'github_release.dart';
import 'release_asset_matcher.dart';
import 'semver.dart';

/// Update track selected by the user. Defaults to [stable].
enum AppReleaseChannel {
  stable,
  prerelease;

  static AppReleaseChannel parse(String? raw) =>
      raw == 'prerelease'
          ? AppReleaseChannel.prerelease
          : AppReleaseChannel.stable;
}

/// Checks GitHub releases for a newer stable version of the app.
///
/// The GitHub anonymous API allows 60 requests per hour, so a silent check
/// runs at most once per app launch and never more often than
/// [AppReleaseCheckService.silentCheckMinInterval] since the last persisted
/// successful check. The newest stable release is cached in
/// [ConfigEnum.appReleaseCheckState] so the release page can render the last
/// known state while offline. Failures are swallowed: the user is never
/// bothered by a broken update check.
AppReleaseCheckService appReleaseCheckService = AppReleaseCheckService();

/// Outcome of one check call.
class AppReleaseCheckResult {
  const AppReleaseCheckResult({
    required this.currentVersion,
    this.latestRelease,
    required this.hasUpdate,
    this.channel = AppReleaseChannel.stable,
    this.fromCache = false,
    this.error,
  });

  /// `version+buildNumber` of the running app, when known.
  final String currentVersion;

  /// Newest release for the active channel, or null when the API returned none.
  final GithubRelease? latestRelease;
  final bool hasUpdate;
  final AppReleaseChannel channel;

  /// Whether [latestRelease] came from the persisted cache instead of the
  /// network.
  final bool fromCache;
  final String? error;

  bool get succeeded => error == null;
}

/// Fetches and decodes the JSON body of a GitHub releases API call.
typedef AppReleaseFetcher = Future<Object?> Function(Uri uri);

/// Reads / writes the persisted check state. Returns the stored JSON string,
/// or null when never checked.
typedef AppReleaseStateReader = Future<String?> Function();

typedef AppReleaseStateWriter = Future<void> Function(String value);

/// Supplies the running app version (`version` and `buildNumber`).
typedef AppVersionProvider =
    Future<({String version, String buildNumber})> Function();

/// Reads the dismissed release tag (see [AppReleaseCheckService.dismiss]).
typedef AppDismissedReader = Future<String?> Function();

class AppReleaseCheckService
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  AppReleaseCheckService({
    AppReleaseFetcher? fetcher,
    AppReleaseStateReader? stateReader,
    AppReleaseStateWriter? stateWriter,
    AppVersionProvider? versionProvider,
    AppDismissedReader? dismissedReader,
    DateTime Function()? now,
    Uri Function()? apiUri,
  }) : _fetcher = fetcher ?? _defaultFetcher,
       _stateReader = stateReader ?? _defaultStateReader,
       _stateWriter = stateWriter ?? _defaultStateWriter,
       _versionProvider = versionProvider ?? _defaultVersionProvider,
       _dismissedReader = dismissedReader ?? _defaultDismissedReader,
       _now = now ?? DateTime.now,
       _apiUri = apiUri ?? _defaultApiUri;

  /// Silent checks never hit the API more often than this, to stay well
  /// below the 60 requests/hour anonymous limit.
  static const Duration silentCheckMinInterval = Duration(hours: 1);

  /// The startup check is postponed so it never competes with app boot.
  static const Duration startupCheckDelay = Duration(seconds: 5);

  final AppReleaseFetcher _fetcher;
  final AppReleaseStateReader _stateReader;
  final AppReleaseStateWriter _stateWriter;
  final AppVersionProvider _versionProvider;
  final AppDismissedReader _dismissedReader;
  final DateTime Function() _now;
  final Uri Function() _apiUri;

  /// At most one silent check per launch.
  bool silentCheckDoneThisLaunch = false;

  /// The update prompt is shown at most once per launch.
  bool _promptedThisLaunch = false;

  /// Active update channel; defaults to [AppReleaseChannel.stable].
  final Rx<AppReleaseChannel> channel = AppReleaseChannel.stable.obs;

  /// Non-null when a newer version is available for the active channel and has
  /// not been dismissed. Observed by settings and about pages.
  final Rxn<GithubRelease> availableUpdate = Rxn<GithubRelease>();

  /// Latest release known for the active channel (even if already installed).
  final Rxn<GithubRelease> latestReleaseRx = Rxn<GithubRelease>();

  GithubRelease? _cachedLatestStable;
  GithubRelease? _cachedLatestPrerelease;
  DateTime? _lastCheckedAt;
  String? _cachedCurrentVersion;
  String? _cachedDismissedTag;

  GithubRelease? get cachedLatestRelease => _cachedReleaseFor(channel.value);

  GithubRelease? _cachedReleaseFor(AppReleaseChannel target) =>
      target == AppReleaseChannel.prerelease
          ? _cachedLatestPrerelease
          : _cachedLatestStable;

  DateTime? get lastCheckedAt => _lastCheckedAt;

  /// Whether the silent check already surfaced an update prompt.
  bool get promptedThisLaunch => _promptedThisLaunch;

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..addAll([localConfigService]);

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    await _loadPersistedState();
    _cachedDismissedTag = await _dismissedReader();
    await _refreshCurrentVersionIfMissing();
    _syncReactiveState();
    Timer(startupCheckDelay, silentCheck);
  }

  /// Switches between stable and prerelease update channels and persists it.
  Future<AppReleaseCheckResult> setChannel(
    AppReleaseChannel next, {
    bool fetchIfMissing = true,
  }) async {
    if (channel.value != next) {
      channel.value = next;
      await _persistState();
    }
    _syncReactiveState();
    if (_cachedReleaseFor(next) == null && fetchIfMissing) {
      return checkNow(force: true, channelOverride: next);
    }
    return _buildCachedResult(channelOverride: next);
  }

  /// The once-per-launch, fail-silent background check.
  Future<void> silentCheck() async {
    if (silentCheckDoneThisLaunch ||
        !advancedSetting.enableCheckUpdate.value ||
        _promptedThisLaunch) {
      return;
    }
    silentCheckDoneThisLaunch = true;

    final DateTime last =
        _lastCheckedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
    if (_now().difference(last) < silentCheckMinInterval) {
      return;
    }

    try {
      final AppReleaseCheckResult result = await checkNow();
      final GithubRelease? latest = result.latestRelease;
      if (!result.succeeded || !result.hasUpdate || latest == null) {
        return;
      }
      if (await _isDismissed(latest.tagName)) {
        return;
      }
      _promptUpdate(result.currentVersion, latest.tagName);
    } catch (e, s) {
      log.error('AppReleaseCheckService silentCheck failed', e, s);
    }
  }

  /// Runs a check. Without [force] the call reuses the once-per-launch flag,
  /// the persisted minimum interval and the cache; a forced call always goes
  /// to the network and refreshes the cache.
  Future<AppReleaseCheckResult> checkNow({
    bool force = false,
    AppReleaseChannel? channelOverride,
  }) async {
    final AppReleaseChannel activeChannel = channelOverride ?? channel.value;
    if (channelOverride != null && channel.value != channelOverride) {
      channel.value = channelOverride;
      await _persistState();
      _syncReactiveState();
    }

    final GithubRelease? cachedForActive = _cachedReleaseFor(activeChannel);
    if (!force) {
      final DateTime last =
          _lastCheckedAt ?? DateTime.fromMillisecondsSinceEpoch(0);
      final bool cachedOnly =
          silentCheckDoneThisLaunch ||
          _now().difference(last) < silentCheckMinInterval;
      if (cachedOnly && cachedForActive != null) {
        return _buildCachedResult(channelOverride: activeChannel);
      }
    }

    try {
      final Object? json = await _fetcher(_apiUri());
      final List<GithubRelease> releases = GithubRelease.parseReleases(json);
      _cachedLatestStable = GithubRelease.latestForChannel(
        releases,
        includePrerelease: false,
      );
      _cachedLatestPrerelease = GithubRelease.latestForChannel(
        releases,
        includePrerelease: true,
      );
      final ({String version, String buildNumber}) package =
          await _versionProvider();
      final String currentVersion = '${package.version}+${package.buildNumber}';
      _lastCheckedAt = _now();
      _cachedCurrentVersion = currentVersion;
      _cachedDismissedTag = await _dismissedReader();
      await _persistState();
      _syncReactiveState();

      final GithubRelease? latest = _cachedReleaseFor(activeChannel);
      final bool hasUpdate = isNewerVersion(latest?.tagName, currentVersion);
      return AppReleaseCheckResult(
        currentVersion: currentVersion,
        latestRelease: latest,
        hasUpdate: hasUpdate,
        channel: activeChannel,
      );
    } catch (e, s) {
      log.error('AppReleaseCheckService checkNow failed', e, s);
      return _buildCachedResult(
        channelOverride: activeChannel,
        error: e.toString(),
      );
    }
  }

  /// Marks [tagName] as dismissed so the silent check stops prompting for it.
  /// Reuses the key the update dialog writes.
  Future<void> dismiss(String tagName) async {
    _cachedDismissedTag = tagName;
    if (availableUpdate.value?.tagName == tagName) {
      availableUpdate.value = null;
    }
    await localConfigService.write(
      configKey: ConfigEnum.dismissVersion,
      value: tagName,
    );
  }

  /// Builds a GitHub new-issue URL pre-filled with version, edition, channel
  /// and platform diagnostics.
  String buildFeedbackUrl({String? releaseTag}) {
    final String edition = currentAppReleaseEdition().name;
    final String version =
        _cachedCurrentVersion?.isNotEmpty == true
            ? _cachedCurrentVersion!
            : 'unknown';
    final String target = releaseTag ?? latestReleaseRx.value?.tagName ?? '';
    final String body = <String>[
      '- App version: $version ($edition)',
      '- Update channel: ${channel.value.name}',
      if (target.isNotEmpty) '- Target release: $target',
      '- Platform: ${Platform.operatingSystem}',
      '',
      '### Description',
      '',
    ].join('\n');
    return Uri.parse(JHConsts.newIssueUrl)
        .replace(
          queryParameters: <String, String>{'body': body},
        )
        .toString();
  }

  Future<bool> _isDismissed(String tagName) async {
    final String? dismissed = await _dismissedReader();
    _cachedDismissedTag = dismissed;
    return dismissed == tagName;
  }

  Future<void> _refreshCurrentVersionIfMissing() async {
    if (_cachedCurrentVersion != null && _cachedCurrentVersion!.isNotEmpty) {
      return;
    }
    try {
      final ({String version, String buildNumber}) package =
          await _versionProvider();
      _cachedCurrentVersion = '${package.version}+${package.buildNumber}';
    } on Object {
      // Tests or headless environments may not provide PackageInfo.
    }
  }

  void _syncReactiveState() {
    final GithubRelease? latest = _cachedReleaseFor(channel.value);
    latestReleaseRx.value = latest;
    final String currentVersion = _cachedCurrentVersion ?? '';
    final bool hasUpdate =
        latest != null && isNewerVersion(latest.tagName, currentVersion);
    final bool dismissed =
        latest != null && _cachedDismissedTag == latest.tagName;
    availableUpdate.value = hasUpdate && !dismissed ? latest : null;
  }

  AppReleaseCheckResult _buildCachedResult({
    AppReleaseChannel? channelOverride,
    String? error,
  }) {
    final AppReleaseChannel activeChannel = channelOverride ?? channel.value;
    final GithubRelease? latest = _cachedReleaseFor(activeChannel);
    final String currentVersion = _cachedCurrentVersion ?? '';
    return AppReleaseCheckResult(
      currentVersion: currentVersion,
      latestRelease: latest,
      hasUpdate:
          latest == null
              ? false
              : isNewerVersion(latest.tagName, currentVersion),
      channel: activeChannel,
      fromCache: true,
      error: error,
    );
  }

  void _promptUpdate(String currentVersion, String latestVersion) {
    _promptedThisLaunch = true;
    log.info('App update available: $currentVersion -> $latestVersion');
    final bool isNative = nativeBridgeService.isNativeMode;
    snack(
      'newVersionAvailable'.tr,
      '$currentVersion -> $latestVersion',
      isShort: false,
      onPressed: isNative ? null : () => toRoute(Routes.appRelease),
    );
  }

  /// Whether [tagName] is strictly newer than the running app. An unparseable
  /// tag or current version never counts as an update, so a prerelease app is
  /// never told to "downgrade" to an older stable.
  static bool isNewerVersion(String? tagName, String currentVersion) {
    final SemVer? latest = tagName == null ? null : SemVer.tryParse(tagName);
    final SemVer? current = SemVer.tryParse(currentVersion);
    if (latest == null || current == null) {
      return false;
    }
    return latest.compareTo(current) > 0;
  }

  Future<void> _loadPersistedState() async {
    try {
      final String? json = await _stateReader();
      if (json == null || json.isEmpty) {
        return;
      }
      final Object? decoded = jsonDecode(json);
      if (decoded is! Map) {
        return;
      }
      final Object? lastChecked = decoded['lastCheckedAt'];
      if (lastChecked is String) {
        _lastCheckedAt = DateTime.tryParse(lastChecked);
      }
      channel.value = AppReleaseChannel.parse(
        decoded['channel'] is String ? decoded['channel'] as String : null,
      );
      _cachedLatestStable =
          GithubRelease.tryFromJson(decoded['latestStable']) ??
          GithubRelease.tryFromJson(decoded['latest']);
      _cachedLatestPrerelease = GithubRelease.tryFromJson(
        decoded['latestPrerelease'],
      );
      _cachedCurrentVersion =
          decoded['currentVersion'] is String
              ? decoded['currentVersion'] as String
              : null;
    } catch (e, s) {
      log.error('AppReleaseCheckService load state failed', e, s);
    }
  }

  Future<void> _persistState() async {
    final String json = jsonEncode(<String, dynamic>{
      'channel': channel.value.name,
      'lastCheckedAt': _lastCheckedAt?.toIso8601String(),
      'latest': _cachedLatestStable?.toJson(),
      'latestStable': _cachedLatestStable?.toJson(),
      'latestPrerelease': _cachedLatestPrerelease?.toJson(),
      'currentVersion': _cachedCurrentVersion,
    });
    await _stateWriter(json);
  }

  // ---------------------------------------------------------------------------
  // Default implementations (replaced by tests through the constructor).
  // ---------------------------------------------------------------------------

  static Future<Object?> _defaultFetcher(Uri uri) {
    return ehRequest.get<Object>(
      url: uri.toString(),
      options: Options(responseType: ResponseType.plain),
      parser: _decodeJsonBody,
    );
  }

  /// Runs inside the parser isolate: plain-text response to decoded JSON.
  static Object _decodeJsonBody(Headers headers, dynamic data) =>
      data is String && data.isNotEmpty ? jsonDecode(data) : const <dynamic>[];

  static Uri _defaultApiUri() =>
      Uri.parse('${JHConsts.releasesApi}?per_page=30');

  static Future<String?> _defaultStateReader() =>
      localConfigService.read(configKey: ConfigEnum.appReleaseCheckState);

  static Future<void> _defaultStateWriter(String value) => localConfigService
      .write(configKey: ConfigEnum.appReleaseCheckState, value: value);

  static Future<String?> _defaultDismissedReader() =>
      localConfigService.read(configKey: ConfigEnum.dismissVersion);

  static Future<({String version, String buildNumber})>
  _defaultVersionProvider() async {
    final PackageInfo info = await PackageInfo.fromPlatform();
    return (version: info.version, buildNumber: info.buildNumber);
  }
}
