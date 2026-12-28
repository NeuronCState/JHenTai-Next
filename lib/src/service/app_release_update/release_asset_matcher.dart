/// Picks the release asset that matches the platform the app runs on.
///
/// Android picks an APK by device ABI, macOS a DMG, Windows a ZIP, Linux a
/// DEB for its architecture. iOS has no in-app download: updates for iOS are
/// distributed through the GitHub release page only.
library;

import 'dart:ffi' show Abi;
import 'dart:io' show Platform;

import 'package:jhentai/src/config/edition_config.dart';

import 'github_release.dart';

enum AppReleasePlatform { android, iOS, macOS, windows, linux, unknown }

enum AppReleaseEdition { full, lite }

AppReleaseEdition currentAppReleaseEdition() =>
    isLiteEdition ? AppReleaseEdition.lite : AppReleaseEdition.full;

/// Matches CI asset names such as `JHenTai-Next-1.2.5-Lite.dmg` or
/// `JHenTai-Next-1.2.5-Lite-arm64-v8a.apk` or `..._Lite.ipa`.
final RegExp _liteAssetPattern = RegExp(
  r'(^|[-_.])lite([-_.]|$)',
  caseSensitive: false,
);

bool isLiteAssetName(String name) => _liteAssetPattern.hasMatch(name);

AppReleasePlatform currentAppReleasePlatform() {
  if (Platform.isAndroid) {
    return AppReleasePlatform.android;
  }
  if (Platform.isIOS) {
    return AppReleasePlatform.iOS;
  }
  if (Platform.isMacOS) {
    return AppReleasePlatform.macOS;
  }
  if (Platform.isWindows) {
    return AppReleasePlatform.windows;
  }
  if (Platform.isLinux) {
    return AppReleasePlatform.linux;
  }
  return AppReleasePlatform.unknown;
}

/// The architecture of the current machine (`arm64` / `x64`), or null when
/// unknown. Mirrors `currentLlamaRuntimeArchitecture`.
String? currentDesktopArchitecture() => switch (Abi.current()) {
  Abi.macosArm64 || Abi.windowsArm64 || Abi.linuxArm64 => 'arm64',
  Abi.macosX64 || Abi.windowsX64 || Abi.linuxX64 => 'x64',
  _ => null,
};

/// Preference order when the device does not report its own ABI ranking.
const List<String> androidAbiPreference = <String>[
  'arm64-v8a',
  'armeabi-v7a',
  'x86_64',
];

/// Finds the asset to download for [platform], or null when none matches (in
/// particular always null for iOS). When [edition] is supplied, only assets
/// belonging to that edition (Full or Lite) are considered so the wrong build
/// is never downloaded by mistake. When [gpuBackend] is supplied (e.g. `cuda`,
/// `rocm`, `openvino`, `metal`), assets matching that backend tag are preferred.
GithubReleaseAsset? matchedPlatformAsset(
  List<GithubReleaseAsset> assets,
  AppReleasePlatform platform, {
  List<String> androidAbis = androidAbiPreference,
  String? desktopArchitecture,
  AppReleaseEdition? edition,
  String? gpuBackend,
}) {
  final List<GithubReleaseAsset> filtered =
      edition == null
          ? assets
          : assets
              .where(
                (GithubReleaseAsset asset) =>
                    edition == AppReleaseEdition.lite
                        ? isLiteAssetName(asset.name)
                        : !isLiteAssetName(asset.name),
              )
              .toList(growable: false);
  if (filtered.isEmpty) {
    return null;
  }
  final String preferredBackend = (gpuBackend ?? effectiveGpuBackend)
      .trim()
      .toLowerCase();
  switch (platform) {
    case AppReleasePlatform.iOS:
    case AppReleasePlatform.unknown:
      return null;
    case AppReleasePlatform.android:
      return _matchApk(filtered, androidAbis);
    case AppReleasePlatform.macOS:
      return _matchByExtension(
            filtered,
            '.zip',
            architecture: desktopArchitecture,
            gpuBackend: preferredBackend,
          ) ??
          _matchByExtension(
            filtered,
            '.dmg',
            architecture: desktopArchitecture,
            gpuBackend: preferredBackend,
          );
    case AppReleasePlatform.windows:
      return _matchByExtension(
        filtered,
        '.zip',
        architecture: desktopArchitecture,
        gpuBackend: preferredBackend,
      );
    case AppReleasePlatform.linux:
      return _matchDeb(
        filtered,
        desktopArchitecture,
        gpuBackend: preferredBackend,
      );
  }
}

/// Resolves both Full and Lite assets for [platform] so the release page can
/// let the user choose either edition manually.
({GithubReleaseAsset? full, GithubReleaseAsset? lite}) matchedEditionAssets(
  List<GithubReleaseAsset> assets,
  AppReleasePlatform platform, {
  List<String> androidAbis = androidAbiPreference,
  String? desktopArchitecture,
  String? gpuBackend,
}) => (
  full: matchedPlatformAsset(
    assets,
    platform,
    androidAbis: androidAbis,
    desktopArchitecture: desktopArchitecture,
    edition: AppReleaseEdition.full,
    gpuBackend: gpuBackend,
  ),
  lite: matchedPlatformAsset(
    assets,
    platform,
    androidAbis: androidAbis,
    desktopArchitecture: desktopArchitecture,
    edition: AppReleaseEdition.lite,
    gpuBackend: gpuBackend,
  ),
);

GithubReleaseAsset? _matchApk(
  List<GithubReleaseAsset> assets,
  List<String> abis,
) {
  final List<GithubReleaseAsset> apks = _withExtension(assets, '.apk');
  if (apks.isEmpty) {
    return null;
  }
  for (final String abi in abis) {
    for (final GithubReleaseAsset apk in apks) {
      if (_apkMatchesAbi(apk.name, abi)) {
        return apk;
      }
    }
  }
  return apks.first;
}

bool _apkMatchesAbi(String name, String abi) {
  final String lower = name.toLowerCase();
  final String lowerAbi = abi.toLowerCase();
  if (lower.contains(lowerAbi)) {
    return true;
  }
  // CI names Android x86_64 APKs as `*-x64.apk` / `*-Lite-x64.apk`.
  if (lowerAbi == 'x86_64') {
    return lower.contains('x64');
  }
  return false;
}

GithubReleaseAsset? _matchDeb(
  List<GithubReleaseAsset> assets,
  String? architecture, {
  String gpuBackend = '',
}) {
  final List<GithubReleaseAsset> debs = _withExtension(assets, '.deb');
  if (debs.isEmpty) {
    return null;
  }
  final String? token = _archToken(architecture);
  List<GithubReleaseAsset> scoped = debs;
  if (token != null) {
    final List<GithubReleaseAsset> archMatched =
        debs.where((GithubReleaseAsset deb) => _nameMatchesArch(deb.name, token)).toList();
    if (archMatched.isNotEmpty) {
      scoped = archMatched;
    } else {
      final List<GithubReleaseAsset> unmarked =
          debs.where((GithubReleaseAsset deb) => !_nameMentionsAnyArch(deb.name)).toList();
      if (unmarked.isNotEmpty) {
        scoped = unmarked;
      }
    }
  }
  return _preferBackend(scoped, gpuBackend);
}

GithubReleaseAsset? _matchByExtension(
  List<GithubReleaseAsset> assets,
  String extension, {
  String? architecture,
  String gpuBackend = '',
}) {
  final List<GithubReleaseAsset> candidates = _withExtension(assets, extension);
  if (candidates.isEmpty) {
    return null;
  }
  final String? token = _archToken(architecture);
  List<GithubReleaseAsset> scoped = candidates;
  if (token != null) {
    final List<GithubReleaseAsset> archMatched =
        candidates.where((GithubReleaseAsset c) => _nameMatchesArch(c.name, token)).toList();
    if (archMatched.isNotEmpty) {
      scoped = archMatched;
    }
  }
  return _preferBackend(scoped, gpuBackend);
}

GithubReleaseAsset _preferBackend(
  List<GithubReleaseAsset> candidates,
  String gpuBackend,
) {
  if (gpuBackend.isNotEmpty && gpuBackend != 'lite') {
    for (final GithubReleaseAsset candidate in candidates) {
      if (candidate.name.toLowerCase().contains(gpuBackend)) {
        return candidate;
      }
    }
  }
  return candidates.first;
}

List<GithubReleaseAsset> _withExtension(
  List<GithubReleaseAsset> assets,
  String extension,
) =>
    assets
        .where(
          (GithubReleaseAsset asset) =>
              asset.name.toLowerCase().endsWith(extension),
        )
        .toList();

String? _archToken(String? architecture) => switch (architecture) {
  'arm64' => 'arm64',
  'x64' => 'x86',
  _ => null,
};

/// `arm64` matches arm64/aarch64 names, `x86` matches x86_64/x64/amd64.
bool _nameMatchesArch(String name, String token) {
  final String lower = name.toLowerCase();
  if (token == 'arm64') {
    return lower.contains('arm64') || lower.contains('aarch64');
  }
  return lower.contains('x86_64') ||
      lower.contains('x86-64') ||
      lower.contains('amd64') ||
      RegExp(r'x64|win64').hasMatch(lower);
}

bool _nameMentionsAnyArch(String name) {
  final String lower = name.toLowerCase();
  return _nameMatchesArch(lower, 'arm64') || _nameMatchesArch(lower, 'x86');
}
