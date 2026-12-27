import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/pages/setting/about/app_release_page_logic.dart';
import 'package:jhentai/src/pages/setting/about/app_release_page_state.dart';
import 'package:jhentai/src/service/app_release_update/app_release_download.dart';
import 'package:jhentai/src/service/app_release_update/github_release.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:path/path.dart' as p;

GithubReleaseAsset asset(String name, {int sizeBytes = 3}) =>
    GithubReleaseAsset(
      name: name,
      sizeBytes: sizeBytes,
      downloadUrl: 'https://example.com/$name',
    );

/// Publishes a canned payload as the "downloaded" file.
class _FakeEngine implements DownloadEngine {
  _FakeEngine(this.payload);

  final List<int> payload;

  @override
  DownloadHandle start(DownloadRequest request) => _FakeHandle(() async {
    await request.targetFile.parent.create(recursive: true);
    await request.targetFile.writeAsBytes(payload);
    return request.targetFile;
  }());

  @override
  String get name => 'fake';
  @override
  Future<bool> isAvailable() async => true;
  @override
  bool supports(DownloadRequest request) => true;
  @override
  Future<int> partialBytes(File targetFile) async => 0;
  @override
  Future<void> discardPartial(File targetFile) async {}
  @override
  Future<void> dispose() async {}
}

class _FakeHandle implements DownloadHandle {
  _FakeHandle(this.result) {
    result.ignore();
  }

  @override
  final Future<File> result;
  @override
  Stream<DownloadProgress> get progress =>
      const Stream<DownloadProgress>.empty();
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<void> cancel({bool keepPartial = false}) async {}
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('jh-app-release-');
    appReleaseDownloadDirOverride = () => tempDir;
  });

  tearDown(() async {
    appReleaseDownloadDirOverride = null;
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('target file names carry a sanitized tag prefix', () {
    final File file = appReleaseTargetFile('v1.2.4', asset('app-arm64.apk'));
    expect(p.basename(file.path), 'v1.2.4-app-arm64.apk');

    final File weird = appReleaseTargetFile('release/v2: tag', asset('a.zip'));
    expect(p.basename(weird.path), 'release_v2__tag-a.zip');
    expect(p.dirname(weird.path), p.dirname(file.path));
  });

  test('isAppReleaseDownloaded verifies the file size', () async {
    final GithubReleaseAsset a = asset('app.apk', sizeBytes: 3);
    expect(await isAppReleaseDownloaded('v1', a), isFalse);

    final File file = appReleaseTargetFile('v1', a);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(<int>[1, 2, 3]);
    expect(await isAppReleaseDownloaded('v1', a), isTrue);

    await file.writeAsBytes(<int>[1, 2]);
    expect(await isAppReleaseDownloaded('v1', a), isFalse);
  });

  test('page logic downloads the matched asset through the engine', () async {
    final List<int> payload = <int>[1, 2, 3, 4, 5, 6, 7];
    final AppReleasePageLogic logic =
        AppReleasePageLogic()..engine = _FakeEngine(payload);

    logic.state.release = GithubRelease(
      tagName: 'v1.2.4',
      title: 'Stable',
      body: '',
      htmlUrl: 'https://example.com/tag/v1.2.4',
      isPrerelease: false,
      isDraft: false,
      assets: <GithubReleaseAsset>[asset('app.apk', sizeBytes: payload.length)],
    );
    logic.state.matchedAsset.value = logic.state.release!.assets.single;
    logic.state.totalBytes.value = payload.length;

    await logic.startDownload();

    expect(logic.state.downloadPhase.value, AppReleaseDownloadPhase.completed);
    expect(logic.state.downloaded.value, isTrue);
    expect(logic.state.receivedBytes.value, payload.length);
    expect(logic.state.downloadError.value, isNull);
    expect(
      await isAppReleaseDownloaded('v1.2.4', logic.state.matchedAsset.value!),
      isTrue,
    );
    expect(logic.downloadedFilePath(), isNotNull);
    expect(logic.downloadDirectoryPath(), tempDir.path);
  });

  test('a failed download surfaces the failure state', () async {
    final AppReleasePageLogic logic =
        AppReleasePageLogic()..engine = _BrokenEngine();

    logic.state.release = GithubRelease(
      tagName: 'v1.2.4',
      title: 'Stable',
      body: '',
      htmlUrl: '',
      isPrerelease: false,
      isDraft: false,
      assets: <GithubReleaseAsset>[asset('app.apk')],
    );
    logic.state.matchedAsset.value = logic.state.release!.assets.single;

    await logic.startDownload();

    expect(logic.state.downloadPhase.value, AppReleaseDownloadPhase.failed);
    expect(logic.state.downloadError.value, isNotNull);
    expect(logic.state.downloaded.value, isFalse);
  });
}

class _BrokenEngine implements DownloadEngine {
  @override
  DownloadHandle start(DownloadRequest request) => _FakeHandle(
    Future<File>.error(const DownloadNetworkException('offline')),
  );

  @override
  String get name => 'broken';
  @override
  Future<bool> isAvailable() async => true;
  @override
  bool supports(DownloadRequest request) => true;
  @override
  Future<int> partialBytes(File targetFile) async => 0;
  @override
  Future<void> discardPartial(File targetFile) async {}
  @override
  Future<void> dispose() async {}
}
