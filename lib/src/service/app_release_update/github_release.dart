/// Models and parsing for GitHub release API objects.
///
/// Only the fields the in-app update flow needs are kept; everything else is
/// ignored so newer API additions cannot break the parser.
library;

import 'semver.dart';

class GithubReleaseAsset {
  const GithubReleaseAsset({
    required this.name,
    required this.sizeBytes,
    required this.downloadUrl,
  });

  final String name;
  final int sizeBytes;
  final String downloadUrl;
}

class GithubRelease {
  const GithubRelease({
    required this.tagName,
    required this.title,
    required this.body,
    required this.htmlUrl,
    required this.isPrerelease,
    required this.isDraft,
    required this.assets,
    this.publishedAt,
  });

  final String tagName;
  final String title;

  /// Markdown release notes.
  final String body;

  /// The human-readable release page on github.com.
  final String htmlUrl;
  final bool isPrerelease;
  final bool isDraft;
  final List<GithubReleaseAsset> assets;

  /// ISO-8601 publish time of the release, when the API provides it.
  final String? publishedAt;

  SemVer? get version => SemVer.tryParse(tagName);

  Map<String, dynamic> toJson() => <String, dynamic>{
    'tag_name': tagName,
    'name': title,
    'body': body,
    'html_url': htmlUrl,
    'prerelease': isPrerelease,
    'draft': isDraft,
    if (publishedAt != null) 'published_at': publishedAt,
    'assets': <Map<String, dynamic>>[
      for (final GithubReleaseAsset asset in assets)
        <String, dynamic>{
          'name': asset.name,
          'size': asset.sizeBytes,
          'browser_download_url': asset.downloadUrl,
        },
    ],
  };

  static GithubRelease? tryFromJson(Object? json) => tryParseJson(json);

  static GithubRelease? tryParseJson(Object? json) {
    if (json is! Map) {
      return null;
    }
    final Object? tag = json['tag_name'];
    if (tag is! String || tag.isEmpty) {
      return null;
    }
    final Object? assetsJson = json['assets'];
    final List<GithubReleaseAsset> assets =
        assetsJson is List
            ? assetsJson
                .map(_parseAsset)
                .whereType<GithubReleaseAsset>()
                .toList()
            : const <GithubReleaseAsset>[];
    return GithubRelease(
      tagName: tag,
      title: json['name'] is String ? json['name'] as String : tag,
      body: json['body'] is String ? json['body'] as String : '',
      htmlUrl: json['html_url'] is String ? json['html_url'] as String : '',
      isPrerelease: json['prerelease'] == true,
      isDraft: json['draft'] == true,
      assets: assets,
      publishedAt:
          json['published_at'] is String
              ? json['published_at'] as String
              : null,
    );
  }

  static GithubReleaseAsset? _parseAsset(Object? json) {
    if (json is! Map) {
      return null;
    }
    final Object? name = json['name'];
    final Object? url = json['browser_download_url'];
    if (name is! String || name.isEmpty || url is! String || url.isEmpty) {
      return null;
    }
    return GithubReleaseAsset(
      name: name,
      sizeBytes: json['size'] is int ? json['size'] as int : 0,
      downloadUrl: url,
    );
  }

  /// Parses the body of a `GET /repos/{owner}/{repo}/releases` response.
  /// Entries that are not objects are skipped.
  static List<GithubRelease> parseReleases(Object? json) {
    if (json is! List) {
      return const <GithubRelease>[];
    }
    return json
        .map(tryParseJson)
        .whereType<GithubRelease>()
        .toList(growable: false);
  }

  /// The newest release for the selected channel, ordered by semver tag.
  /// Drafts are always skipped. Returns null when no entry qualifies or
  /// carries a tag the parser understands.
  static GithubRelease? latestForChannel(
    Iterable<GithubRelease> releases, {
    required bool includePrerelease,
  }) {
    GithubRelease? latest;
    SemVer? latestVersion;
    for (final GithubRelease release in releases) {
      if (release.isDraft || (!includePrerelease && release.isPrerelease)) {
        continue;
      }
      final SemVer? version = release.version;
      if (version == null) {
        continue;
      }
      if (latestVersion == null || version.compareTo(latestVersion) > 0) {
        latest = release;
        latestVersion = version;
      }
    }
    return latest;
  }

  /// The newest release that is neither a draft nor a prerelease, ordered by
  /// its semver tag. Returns null when no entry qualifies or carries a tag the
  /// parser understands.
  static GithubRelease? latestStable(Iterable<GithubRelease> releases) =>
      latestForChannel(releases, includePrerelease: false);
}
