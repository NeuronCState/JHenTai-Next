import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/app_release_update/app_release_check_service.dart';

/// GitHub releases JSON with one stable release plus one prerelease.
Map<String, Object?> releaseJson(
  String tag, {
  bool prerelease = false,
  bool draft = false,
}) => <String, Object?>{
  'tag_name': tag,
  'name': 'Release $tag',
  'body': '- change',
  'html_url': 'https://example.com/releases/tag/$tag',
  'prerelease': prerelease,
  'draft': draft,
  'published_at': '2026-01-01T00:00:00Z',
  'assets': <Object>[
    <String, Object?>{
      'name': 'app.apk',
      'size': 7,
      'browser_download_url': 'https://example.com/app.apk',
    },
  ],
};

/// A local HTTP server serving a canned releases payload.
class _ReleasesTestServer {
  _ReleasesTestServer._(this._server, this.payload);

  static Future<_ReleasesTestServer> start(Object? payload) async {
    final _ReleasesTestServer server = _ReleasesTestServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      payload,
    );
    server._subscription = server._server.listen((HttpRequest request) async {
      server.requests++;
      request.response.statusCode = server.status;
      request.response.write(jsonEncode(server.payload));
      await request.response.close();
    });
    return server;
  }

  final HttpServer _server;
  StreamSubscription<HttpRequest>? _subscription;
  Object? payload;
  int status = HttpStatus.ok;

  int requests = 0;

  int get port => _server.port;

  Uri apiUri() => Uri.parse('http://127.0.0.1:$port/releases?per_page=30');

  Future<void> close() async {
    await _subscription?.cancel();
    await _server.close(force: true);
  }
}

/// Real HTTP GET against the local mock server.
Future<Object?> _httpFetch(Uri uri) async {
  final HttpClient client = HttpClient()..findProxy = (Uri _) => 'DIRECT';
  try {
    final HttpClientRequest request = await client.getUrl(uri);
    final HttpClientResponse response = await request.close();
    if (response.statusCode != HttpStatus.ok) {
      throw HttpException('HTTP ${response.statusCode}');
    }
    final String body = await response.transform(utf8.decoder).join();
    return jsonDecode(body);
  } finally {
    client.close(force: true);
  }
}

({String version, String buildNumber}) _version(String version, int build) => (
  version: version,
  buildNumber: build.toString(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _ReleasesTestServer server;
  late HttpOverrides? savedHttpOverrides;

  setUp(() async {
    // The test binding answers 400 to every HTTP request; restore real
    // clients so the fetcher can reach the local mock server.
    savedHttpOverrides = HttpOverrides.current;
    HttpOverrides.global = null;
    server = await _ReleasesTestServer.start(<Object>[
      releaseJson('v2.0.0', prerelease: true),
      releaseJson('v1.2.4'),
      releaseJson('v1.2.3-draft', draft: true),
    ]);
  });

  tearDown(() {
    HttpOverrides.global = savedHttpOverrides;
    return server.close();
  });

  AppReleaseCheckService buildService({
    DateTime Function()? now,
    AppReleaseStateReader? stateReader,
    AppReleaseStateWriter? stateWriter,
    Future<String?> Function()? dismissedReader,
    Future<({String version, String buildNumber})> Function()? versionProvider,
  }) {
    // A fixed clock after the persisted timestamps used below, so checks in
    // the same hour stay inside the rate-limit interval. Persistence and the
    // dismissed-version lookup default to in-memory fakes so no database is
    // needed.
    return AppReleaseCheckService(
      fetcher: _httpFetch,
      apiUri: server.apiUri,
      now: now ?? (() => DateTime(2026, 1, 1, 3)),
      stateReader: stateReader ?? () async => null,
      stateWriter: stateWriter ?? (String value) async {},
      dismissedReader: dismissedReader ?? () async => null,
      versionProvider: versionProvider ?? () async => _version('1.2.3', 5),
    );
  }

  test('picks the newest stable release and reports the update', () async {
    final AppReleaseCheckResult result = await buildService().checkNow();

    expect(result.succeeded, isTrue);
    expect(result.fromCache, isFalse);
    expect(result.latestRelease!.tagName, 'v1.2.4');
    expect(result.hasUpdate, isTrue);
    expect(result.currentVersion, '1.2.3+5');
    expect(server.requests, 1);
  });

  test('a prerelease app is never told to downgrade', () async {
    final AppReleaseCheckService service = buildService(
      versionProvider: () async => _version('2.0.0-pre.1', 1),
    );
    final AppReleaseCheckResult result = await service.checkNow();

    // The newest release (v2.0.0-pre.1) is filtered out as a prerelease and
    // v1.2.4 is far below the running 2.0.0-pre.1.
    expect(result.latestRelease!.tagName, 'v1.2.4');
    expect(result.hasUpdate, isFalse);
  });

  test('an equal version is not an update, a higher build number is', () async {
    expect(
      (await buildService(
            versionProvider: () async => _version('1.2.4', 3),
          ).checkNow())
          .hasUpdate,
      isFalse,
    );
    expect(
      (await buildService(
            versionProvider: () async => _version('1.2.3', 4),
          ).checkNow())
          .hasUpdate,
      isTrue,
    );
  });

  test('an unparseable current version never counts as an update', () async {
    final AppReleaseCheckResult result =
        await buildService(
          versionProvider: () async => _version('dev', 0),
        ).checkNow();
    expect(result.hasUpdate, isFalse);
  });

  test('a failed check is silent and keeps hasUpdate false', () async {
    server.status = HttpStatus.forbidden;
    final AppReleaseCheckResult result = await buildService().checkNow();

    expect(result.succeeded, isFalse);
    expect(result.error, isNotNull);
    expect(result.hasUpdate, isFalse);
  });

  test(
    'a forced check always hits the network and refreshes the cache',
    () async {
      final List<String> written = <String>[];
      final AppReleaseCheckService service = buildService(
        stateWriter: (String value) async => written.add(value),
      );

      await service.checkNow();
      final AppReleaseCheckResult cached = await service.checkNow();
      expect(cached.fromCache, isTrue);
      expect(server.requests, 1);

      final AppReleaseCheckResult forced = await service.checkNow(force: true);
      expect(forced.fromCache, isFalse);
      expect(server.requests, 2);
      expect(written, hasLength(2));
      expect(jsonDecode(written.last)['latest']['tag_name'], 'v1.2.4');
    },
  );

  test('the silent check runs at most once per launch', () async {
    final AppReleaseCheckService service = buildService(
      now: () => DateTime(2026, 1, 1),
    );

    await service.silentCheck();
    await service.silentCheck();
    expect(server.requests, 1);
  });

  test('the silent check prompts once when an update exists', () async {
    final AppReleaseCheckService service = buildService(
      now: () => DateTime(2026, 1, 1),
      dismissedReader: () async => null,
    );

    await service.silentCheck();
    expect(service.promptedThisLaunch, isTrue);
    expect(server.requests, 1);
  });

  test('the silent check skips a version the user dismissed', () async {
    final AppReleaseCheckService service = buildService(
      now: () => DateTime(2026, 1, 1),
      dismissedReader: () async => 'v1.2.4',
    );

    await service.silentCheck();
    expect(service.promptedThisLaunch, isFalse);
  });

  test(
    'the silent check stays quiet within the persisted minimum interval',
    () async {
      final String state = jsonEncode(<String, dynamic>{
        'lastCheckedAt': DateTime(2026, 1, 1, 0, 30).toIso8601String(),
        'latest': releaseJson('v1.2.4'),
        'currentVersion': '1.2.3+5',
      });
      final AppReleaseCheckService service = buildService(
        now: () => DateTime(2026, 1, 1, 1, 0),
        stateReader: () async => state,
      );
      // Loads the persisted state like the real app does at startup.
      await service.doAfterBeanReady();

      await service.silentCheck();
      expect(server.requests, 0);
      expect(service.promptedThisLaunch, isFalse);
    },
  );

  test(
    'the silent check runs again after the persisted interval elapsed',
    () async {
      final String state = jsonEncode(<String, dynamic>{
        'lastCheckedAt': DateTime(2026, 1, 1, 0, 0).toIso8601String(),
        'latest': releaseJson('v1.2.4'),
        'currentVersion': '1.2.3+5',
      });
      final AppReleaseCheckService service = buildService(
        now: () => DateTime(2026, 1, 1, 2, 0),
        stateReader: () async => state,
        dismissedReader: () async => null,
      );

      await service.silentCheck();
      expect(server.requests, 1);
      expect(service.promptedThisLaunch, isTrue);
    },
  );

  test(
    'a persisted cache with an older app version yields a cached update',
    () async {
      final String state = jsonEncode(<String, dynamic>{
        'lastCheckedAt': DateTime(2026, 1, 1, 0, 30).toIso8601String(),
        'latest': releaseJson('v1.2.4'),
        'currentVersion': '1.2.3+5',
      });
      final AppReleaseCheckService service = buildService(
        now: () => DateTime(2026, 1, 1, 1, 0),
        stateReader: () async => state,
      );
      await service.doAfterBeanReady();

      final AppReleaseCheckResult result = await service.checkNow();
      expect(result.fromCache, isTrue);
      expect(result.latestRelease!.tagName, 'v1.2.4');
      expect(result.hasUpdate, isTrue);
      expect(result.currentVersion, '1.2.3+5');
      expect(server.requests, 0);
    },
  );

  test(
    'the service is a JHLifeCircleBean with a silent startup hook',
    () async {
      final AppReleaseCheckService service = buildService();
      // initBean must not throw even though the dependencies are fakes.
      await service.initBean();
      // The startup timer fired silently without any persisted state.
      expect(service.silentCheckDoneThisLaunch, isFalse);
    },
  );

  test(
    'defaults to stable channel and switches to prerelease cleanly',
    () async {
      final List<String> written = <String>[];
      final AppReleaseCheckService service = buildService(
        stateWriter: (String value) async => written.add(value),
      );
      expect(service.channel.value, AppReleaseChannel.stable);

      final AppReleaseCheckResult stable = await service.checkNow(force: true);
      expect(stable.channel, AppReleaseChannel.stable);
      expect(stable.latestRelease!.tagName, 'v1.2.4');
      expect(service.availableUpdate.value?.tagName, 'v1.2.4');

      final AppReleaseCheckResult pre = await service.setChannel(
        AppReleaseChannel.prerelease,
      );
      expect(pre.channel, AppReleaseChannel.prerelease);
      expect(pre.latestRelease!.tagName, 'v2.0.0');
      expect(service.availableUpdate.value?.tagName, 'v2.0.0');
      expect(jsonDecode(written.last)['channel'], 'prerelease');
    },
  );

  test('buildFeedbackUrl includes repository new-issue endpoint and context', () {
    final AppReleaseCheckService service = buildService();
    final String url = service.buildFeedbackUrl(releaseTag: 'v1.2.5-pre.2');
    final Uri uri = Uri.parse(url);
    expect(uri.host, 'github.com');
    expect(uri.path, '/NeuronCState/JHenTai-Next/issues/new');
    expect(uri.queryParameters['body'], contains('v1.2.5-pre.2'));
    expect(uri.queryParameters['body'], contains('Update channel: stable'));
  });
}
