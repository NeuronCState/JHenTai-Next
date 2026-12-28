import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/app_release_update/release_asset_matcher.dart';
import 'package:jhentai/src/service/app_release_update/semver.dart';

void main() {
  group('SemVer', () {
    test('parses plain, v-prefixed, prerelease and build variants', () {
      expect(SemVer.tryParse('1.2.3'), isNotNull);
      final SemVer? withPrerelease = SemVer.tryParse('v2.0.0-pre.1+1');
      expect(withPrerelease, isNotNull);
      expect(withPrerelease!.major, 2);
      expect(withPrerelease.minor, 0);
      expect(withPrerelease.patch, 0);
      expect(withPrerelease.prerelease, <String>['pre', '1']);
      expect(withPrerelease.buildNumber, 1);

      expect(SemVer.tryParse('1.2'), isNull);
      expect(SemVer.tryParse('release-1.2.3'), isNull);
      expect(SemVer.tryParse(''), isNull);
    });

    test('orders by core numbers', () {
      expect(
        SemVer.tryParse('1.2.3')!.compareTo(SemVer.tryParse('1.2.4')!),
        lessThan(0),
      );
      expect(
        SemVer.tryParse('1.2.3')!.compareTo(SemVer.tryParse('1.10.0')!),
        lessThan(0),
      );
      expect(
        SemVer.tryParse('2.0.0')!.compareTo(SemVer.tryParse('1.99.99')!),
        greaterThan(0),
      );
      expect(SemVer.tryParse('1.2.3')!.compareTo(SemVer.tryParse('1.2.3')!), 0);
    });

    test('a stable release beats its own prereleases', () {
      expect(
        SemVer.tryParse('2.0.0')!.compareTo(SemVer.tryParse('2.0.0-pre.1')!),
        greaterThan(0),
      );
      expect(
        SemVer.tryParse(
          '2.0.0-pre.2',
        )!.compareTo(SemVer.tryParse('2.0.0-pre.1')!),
        greaterThan(0),
      );
      // Longer prerelease list wins over its own prefix.
      expect(
        SemVer.tryParse(
          '1.0.0-alpha',
        )!.compareTo(SemVer.tryParse('1.0.0-alpha.1')!),
        lessThan(0),
      );
    });

    test('a prerelease is still newer than an older stable', () {
      // The app itself can be a prerelease: it must never be asked to
      // "downgrade" to an older stable.
      expect(
        SemVer.tryParse('2.0.0-pre.1+1')!.compareTo(SemVer.tryParse('1.2.4')!),
        greaterThan(0),
      );
      expect(
        SemVer.tryParse('1.2.5-pre.2+1')!.compareTo(SemVer.tryParse('1.2.4')!),
        greaterThan(0),
      );
    });

    test('numeric identifiers rank below alphanumeric ones', () {
      expect(
        SemVer.tryParse('1.0.0-1')!.compareTo(SemVer.tryParse('1.0.0-alpha')!),
        lessThan(0),
      );
      expect(
        SemVer.tryParse(
          '1.0.0-alpha',
        )!.compareTo(SemVer.tryParse('1.0.0-beta')!),
        lessThan(0),
      );
    });

    test('the numeric build number breaks remaining ties', () {
      expect(
        SemVer.tryParse('1.2.3+1')!.compareTo(SemVer.tryParse('1.2.3')!),
        greaterThan(0),
      );
      expect(
        SemVer.tryParse('1.2.3+2')!.compareTo(SemVer.tryParse('1.2.3+1')!),
        greaterThan(0),
      );
      // A build number never overrides a newer core / prerelease.
      expect(
        SemVer.tryParse('1.2.3+999')!.compareTo(SemVer.tryParse('1.3.0')!),
        lessThan(0),
      );
    });
  });

  group('GithubRelease', () {
    final List<Object> payload = <Object>[
      <String, Object?>{
        'tag_name': 'v1.2.4',
        'name': 'Stable',
        'body': '### Notes\n- fix a',
        'html_url': 'https://github.com/o/r/releases/tag/v1.2.4',
        'prerelease': false,
        'draft': false,
        'published_at': '2026-01-02T00:00:00Z',
        'assets': <Object>[
          <String, Object?>{
            'name': 'app-arm64-v8a.apk',
            'size': 1024,
            'browser_download_url': 'https://example.com/app-arm64-v8a.apk',
          },
        ],
      },
      // Newest overall, but a prerelease and therefore ignored.
      <String, Object?>{
        'tag_name': 'v2.0.0-pre.1',
        'name': 'Preview',
        'body': 'preview',
        'html_url': 'https://github.com/o/r/releases/tag/v2.0.0-pre.1',
        'prerelease': true,
        'draft': false,
        'assets': <Object>[],
      },
      // Drafts are ignored too.
      <String, Object?>{
        'tag_name': 'v2.0.0',
        'name': 'Unpublished',
        'body': '',
        'html_url': '',
        'prerelease': false,
        'draft': true,
        'assets': <Object>[],
      },
      // A malformed entry must not break the parser.
      <String, Object?>{'nope': true},
    ];

    test('parses every well-formed entry', () {
      final List<GithubRelease> releases = GithubRelease.parseReleases(
        jsonDecode(jsonEncode(payload)),
      );
      expect(releases, hasLength(3));
      expect(releases.first.tagName, 'v1.2.4');
      expect(releases.first.assets.single.name, 'app-arm64-v8a.apk');
      expect(releases.first.assets.single.sizeBytes, 1024);
      expect(releases.first.publishedAt, '2026-01-02T00:00:00Z');
    });

    test(
      'latestStable picks the newest non-draft, non-prerelease by semver',
      () {
        final List<GithubRelease> releases = GithubRelease.parseReleases(
          jsonDecode(jsonEncode(payload)),
        );
        final GithubRelease? latest = GithubRelease.latestStable(releases);
        expect(latest, isNotNull);
        expect(latest!.tagName, 'v1.2.4');
      },
    );

    test('latestStable orders by version, not by list position', () {
      const GithubRelease old = GithubRelease(
        tagName: 'v1.0.0',
        title: 'old',
        body: '',
        htmlUrl: '',
        isPrerelease: false,
        isDraft: false,
        assets: <GithubReleaseAsset>[],
      );
      const GithubRelease newRelease = GithubRelease(
        tagName: 'v1.3.0',
        title: 'new',
        body: '',
        htmlUrl: '',
        isPrerelease: false,
        isDraft: false,
        assets: <GithubReleaseAsset>[],
      );
      final GithubRelease? latest = GithubRelease.latestStable(<GithubRelease>[
        old,
        newRelease,
      ]);
      expect(latest!.tagName, 'v1.3.0');
    });

    test('latestStable returns null without a usable stable release', () {
      expect(
        GithubRelease.latestStable(GithubRelease.parseReleases(<Object>[])),
        isNull,
      );
      const GithubRelease unparseable = GithubRelease(
        tagName: 'not-a-version',
        title: 'x',
        body: '',
        htmlUrl: '',
        isPrerelease: false,
        isDraft: false,
        assets: <GithubReleaseAsset>[],
      );
      expect(GithubRelease.latestStable(<GithubRelease>[unparseable]), isNull);
    });

    test('JSON round trip keeps the fields the cache needs', () {
      const GithubRelease release = GithubRelease(
        tagName: 'v1.2.4',
        title: 'Stable',
        body: 'notes',
        htmlUrl: 'https://example.com/tag/v1.2.4',
        isPrerelease: false,
        isDraft: false,
        assets: <GithubReleaseAsset>[
          GithubReleaseAsset(name: 'a.zip', sizeBytes: 5, downloadUrl: 'u'),
        ],
        publishedAt: '2026-01-02T00:00:00Z',
      );
      final GithubRelease? restored = GithubRelease.tryFromJson(
        jsonDecode(jsonEncode(release.toJson())),
      );
      expect(restored!.tagName, release.tagName);
      expect(restored.title, release.title);
      expect(restored.body, release.body);
      expect(restored.htmlUrl, release.htmlUrl);
      expect(restored.publishedAt, release.publishedAt);
      expect(restored.assets.single.name, 'a.zip');
      expect(restored.version!.compareTo(release.version!), 0);
    });

    test('tolerates a non-list body', () {
      expect(GithubRelease.parseReleases('nope'), isEmpty);
      expect(GithubRelease.parseReleases(null), isEmpty);
    });
  });

  group('matchedPlatformAsset', () {
    GithubReleaseAsset asset(String name) => GithubReleaseAsset(
      name: name,
      sizeBytes: 1,
      downloadUrl: 'https://example.com/$name',
    );

    test('iOS never offers an in-app download', () {
      expect(
        matchedPlatformAsset(<GithubReleaseAsset>[
          asset('app.ipa'),
          asset('app.apk'),
        ], AppReleasePlatform.iOS),
        isNull,
      );
      expect(
        matchedPlatformAsset(<GithubReleaseAsset>[
          asset('app.apk'),
        ], AppReleasePlatform.unknown),
        isNull,
      );
    });

    test('Android picks the APK matching the first usable device ABI', () {
      final List<GithubReleaseAsset> assets = <GithubReleaseAsset>[
        asset('JHenTai-1.2.4-x86_64.apk'),
        asset('JHenTai-1.2.4-armeabi-v7a.apk'),
        asset('JHenTai-1.2.4-arm64-v8a.apk'),
      ];
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.android,
          androidAbis: const <String>['arm64-v8a', 'armeabi-v7a'],
        )!.name,
        'JHenTai-1.2.4-arm64-v8a.apk',
      );
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.android,
          androidAbis: const <String>['armeabi-v7a', 'arm64-v8a'],
        )!.name,
        'JHenTai-1.2.4-armeabi-v7a.apk',
      );
      // Device without a matching ABI falls back to the first APK.
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.android,
          androidAbis: const <String>['mips'],
        )!.name,
        'JHenTai-1.2.4-x86_64.apk',
      );
    });

    test('Android finds nothing without an APK', () {
      expect(
        matchedPlatformAsset(<GithubReleaseAsset>[
          asset('app.zip'),
        ], AppReleasePlatform.android),
        isNull,
      );
    });

    test('macOS prefers the DMG for the running architecture', () {
      final List<GithubReleaseAsset> assets = <GithubReleaseAsset>[
        asset('app-1.2.4-x86_64.dmg'),
        asset('app-1.2.4-arm64.dmg'),
      ];
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.macOS,
          desktopArchitecture: 'arm64',
        )!.name,
        'app-1.2.4-arm64.dmg',
      );
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.macOS,
          desktopArchitecture: 'x64',
        )!.name,
        'app-1.2.4-x86_64.dmg',
      );
      // Unknown architecture takes the first DMG.
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.macOS,
          desktopArchitecture: null,
        )!.name,
        'app-1.2.4-x86_64.dmg',
      );
    });

    test('Windows picks the ZIP for the running architecture', () {
      final List<GithubReleaseAsset> assets = <GithubReleaseAsset>[
        asset('app-1.2.4-win-x64.zip'),
        asset('app-1.2.4-win-arm64.zip'),
        asset('app-1.2.4-win-x64.msi'),
      ];
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.windows,
          desktopArchitecture: 'x64',
        )!.name,
        'app-1.2.4-win-x64.zip',
      );
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.windows,
          desktopArchitecture: 'arm64',
        )!.name,
        'app-1.2.4-win-arm64.zip',
      );
    });

    test('Linux picks the DEB for the running architecture', () {
      final List<GithubReleaseAsset> assets = <GithubReleaseAsset>[
        asset('app-1.2.4-amd64.deb'),
        asset('app-1.2.4-arm64.deb'),
        asset('app-1.2.4-win-x64.zip'),
      ];
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.linux,
          desktopArchitecture: 'x64',
        )!.name,
        'app-1.2.4-amd64.deb',
      );
      expect(
        matchedPlatformAsset(
          assets,
          AppReleasePlatform.linux,
          desktopArchitecture: 'arm64',
        )!.name,
        'app-1.2.4-arm64.deb',
      );
      // A DEB without an architecture marker fits every machine.
      expect(
        matchedPlatformAsset(
          <GithubReleaseAsset>[asset('app-1.2.4.deb')],
          AppReleasePlatform.linux,
          desktopArchitecture: 'arm64',
        )!.name,
        'app-1.2.4.deb',
      );
    });

    test('latestForChannel includes prereleases only when requested', () {
      const GithubRelease stable = GithubRelease(
        tagName: 'v1.2.4',
        title: 'Stable',
        body: '',
        htmlUrl: '',
        isPrerelease: false,
        isDraft: false,
        assets: <GithubReleaseAsset>[],
      );
      const GithubRelease pre = GithubRelease(
        tagName: 'v1.2.5-pre.2',
        title: 'Pre',
        body: '',
        htmlUrl: '',
        isPrerelease: true,
        isDraft: false,
        assets: <GithubReleaseAsset>[],
      );
      const GithubRelease draft = GithubRelease(
        tagName: 'v2.0.0',
        title: 'Draft',
        body: '',
        htmlUrl: '',
        isPrerelease: false,
        isDraft: true,
        assets: <GithubReleaseAsset>[],
      );
      expect(
        GithubRelease.latestForChannel(
          const <GithubRelease>[stable, pre, draft],
          includePrerelease: false,
        )?.tagName,
        'v1.2.4',
      );
      expect(
        GithubRelease.latestForChannel(
          const <GithubRelease>[stable, pre, draft],
          includePrerelease: true,
        )?.tagName,
        'v1.2.5-pre.2',
      );
    });

    test('matches Full and Lite assets separately and supports x64 APK', () {
      final List<GithubReleaseAsset> assets = <GithubReleaseAsset>[
        asset('JHenTai-Next-1.2.5-arm64-v8a.apk'),
        asset('JHenTai-Next-1.2.5-Lite-arm64-v8a.apk'),
        asset('JHenTai-Next-1.2.5-x64.apk'),
        asset('JHenTai-Next-1.2.5-Lite-x64.apk'),
        asset('JHenTai-Next-1.2.5.dmg'),
        asset('JHenTai-Next-1.2.5-Lite.dmg'),
      ];
      final pair = matchedEditionAssets(
        assets,
        AppReleasePlatform.android,
        androidAbis: const <String>['x86_64'],
      );
      expect(pair.full?.name, 'JHenTai-Next-1.2.5-x64.apk');
      expect(pair.lite?.name, 'JHenTai-Next-1.2.5-Lite-x64.apk');

      final macPair = matchedEditionAssets(
        assets,
        AppReleasePlatform.macOS,
        desktopArchitecture: 'arm64',
      );
      expect(macPair.full?.name, 'JHenTai-Next-1.2.5.dmg');
      expect(macPair.lite?.name, 'JHenTai-Next-1.2.5-Lite.dmg');

      expect(
        matchedPlatformAsset(
          <GithubReleaseAsset>[asset('JHenTai-Next-1.2.5.dmg')],
          AppReleasePlatform.macOS,
          edition: AppReleaseEdition.lite,
        ),
        isNull,
      );
    });

    test('prefers macOS .app.zip over .dmg and matches Windows/Linux GPU backend tags', () {
      final List<GithubReleaseAsset> macAssets = <GithubReleaseAsset>[
        asset('JHenTai-Next-2.0.0-pre.2+1.dmg'),
        asset('JHenTai-Next-2.0.0-pre.2+1-Metal.app.zip'),
        asset('JHenTai-Next-2.0.0-pre.2+1-Lite.app.zip'),
      ];
      final macPair = matchedEditionAssets(
        macAssets,
        AppReleasePlatform.macOS,
        desktopArchitecture: 'arm64',
        gpuBackend: 'metal',
      );
      expect(macPair.full?.name, 'JHenTai-Next-2.0.0-pre.2+1-Metal.app.zip');
      expect(macPair.lite?.name, 'JHenTai-Next-2.0.0-pre.2+1-Lite.app.zip');

      final List<GithubReleaseAsset> winAssets = <GithubReleaseAsset>[
        asset('JHenTai-Next_2.0.0-pre.2+1_Windows_Full_CUDA.zip'),
        asset('JHenTai-Next_2.0.0-pre.2+1_Windows_Full_ROCm.zip'),
        asset('JHenTai-Next_2.0.0-pre.2+1_Windows_Full_OpenVINO.zip'),
        asset('JHenTai-Next_2.0.0-pre.2+1_Windows_Lite.zip'),
      ];
      expect(
        matchedPlatformAsset(
          winAssets,
          AppReleasePlatform.windows,
          desktopArchitecture: 'x64',
          edition: AppReleaseEdition.full,
          gpuBackend: 'rocm',
        )?.name,
        'JHenTai-Next_2.0.0-pre.2+1_Windows_Full_ROCm.zip',
      );
      expect(
        matchedPlatformAsset(
          winAssets,
          AppReleasePlatform.windows,
          desktopArchitecture: 'x64',
          edition: AppReleaseEdition.full,
          gpuBackend: 'openvino',
        )?.name,
        'JHenTai-Next_2.0.0-pre.2+1_Windows_Full_OpenVINO.zip',
      );
      expect(
        matchedPlatformAsset(
          winAssets,
          AppReleasePlatform.windows,
          desktopArchitecture: 'x64',
          edition: AppReleaseEdition.lite,
        )?.name,
        'JHenTai-Next_2.0.0-pre.2+1_Windows_Lite.zip',
      );
    });
  });
}
