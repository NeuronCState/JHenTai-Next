import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/fish_audio_speech_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:path/path.dart' as p;

class _FakePlayback implements FishAudioPlayback {
  final List<String> played = <String>[];
  double? speed;
  double? volume;
  int stops = 0;
  Completer<void>? _current;

  bool get isPlaying => _current != null && !_current!.isCompleted;

  @override
  Future<void> play(
    File file, {
    required double speed,
    required double volume,
  }) {
    played.add(file.path);
    this.speed = speed;
    this.volume = volume;
    return (_current = Completer<void>()).future;
  }

  @override
  Future<void> stop() async {
    stops++;
    finish();
  }

  void finish() {
    if (isPlaying) {
      _current!.complete();
    }
  }
}

/// Synthesis requests that the test completes by hand.
class _FakeSynthesizer {
  final List<String> texts = <String>[];
  final List<Completer<List<int>>> requests = <Completer<List<int>>>[];
  final List<FishAudioCancelToken> tokens = <FishAudioCancelToken>[];

  Future<List<int>> call(String text, FishAudioCancelToken token) {
    texts.add(text);
    tokens.add(token);
    final Completer<List<int>> request = Completer<List<int>>();
    requests.add(request);
    return request.future;
  }

  Future<void> waitForRequests(int count) =>
      _waitUntil(() => requests.length >= count);
}

Future<void> _waitUntil(bool Function() condition) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 5)) {
      fail('condition not met in time');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

List<int> _wav([int size = 100]) => List<int>.filled(size, 1);

final Matcher _throwsCancelled = throwsA(isA<FishAudioCancelledException>());

void main() {
  late Directory cache;
  late _FakePlayback playback;
  late _FakeSynthesizer synthesizer;
  late FishAudioSpeechService service;

  setUp(() async {
    fishAudioSetting.applyBeanConfig('{}');
    cache = await Directory.systemTemp.createTemp('fish_speech_test_');
    playback = _FakePlayback();
    synthesizer = _FakeSynthesizer();
    service = FishAudioSpeechService(
      playback: playback,
      cacheDirectory: cache,
      synthesizer: synthesizer.call,
    );
  });

  tearDown(() async {
    await service.stop();
    await cache.delete(recursive: true);
  });

  test('local synthesis finds the relative reference audio path', () async {
    pathService.jhDataDir = Directory(p.join(cache.path, 'data'));
    pathService.jhFishAudioModelDir = Directory(p.join(cache.path, 'models'));
    final File reference = File(
      p.join(pathService.jhDataDir.path, 'voice_refs', 'ref.wav'),
    );
    await reference.create(recursive: true);
    await reference.writeAsBytes(<int>[1, 2, 3]);

    Map<String, dynamic>? body;
    final HttpServer server = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    addTearDown(() => server.close(force: true));
    server.listen((HttpRequest request) async {
      body =
          jsonDecode(await utf8.decodeStream(request)) as Map<String, dynamic>;
      request.response.add(<int>[9]);
      await request.response.close();
    });
    fishAudioSetting.applyBeanConfig(
      jsonEncode(<String, dynamic>{
        'endpointUrl': 'http://127.0.0.1:${server.port}',
        'referenceAudioPath': p.join('voice_refs', 'ref.wav'),
      }),
    );

    expect(await service.synthesizeAudioBytes(text: 'hello'), <int>[9]);
    expect(body!['reference_audio'], reference.path);
    expect((body!['references'] as List).single['audio'], 'AQID');
  });

  group('cancellation', () {
    test('stop() cancels synthesizeToFile and leaves no error', () async {
      final Future<File> result = service.synthesizeToFile(
        pageIndex: 0,
        text: 'first page',
      );
      final Future<void> expectation = expectLater(result, _throwsCancelled);
      await synthesizer.waitForRequests(1);
      await service.stop();
      await expectation;

      expect(synthesizer.tokens.single.isCancelled, isTrue);
      expect(service.status, FishAudioSpeechState.idle);
      expect(service.lastError, isNull);

      // The late result must not be cached or change state.
      synthesizer.requests.single.complete(_wav());
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.status, FishAudioSpeechState.idle);
      expect(cache.listSync(), isEmpty);
    });

    test('a newer request wins and a stale failure is ignored', () async {
      final Future<List<int>> first = service.synthesizeToBytes(
        pageIndex: 0,
        text: 'first page',
      );
      final Future<void> firstCancelled = expectLater(first, _throwsCancelled);
      await synthesizer.waitForRequests(1);
      final Future<List<int>> second = service.synthesizeToBytes(
        pageIndex: 1,
        text: 'second page',
      );
      await firstCancelled;
      await synthesizer.waitForRequests(2);

      synthesizer.requests.first.completeError(StateError('stale failure'));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(service.status, FishAudioSpeechState.synthesizing);
      expect(service.activePageIndex, 1);
      expect(service.lastError, isNull);

      synthesizer.requests.last.complete(_wav());
      expect(await second, hasLength(100));
      expect(service.status, FishAudioSpeechState.idle);
    });

    test('a superseded speakText returns without playing', () async {
      final Future<void> first = service.speakText(
        pageIndex: 0,
        text: 'first page',
      );
      await synthesizer.waitForRequests(1);
      final Future<void> second = service.speakText(
        pageIndex: 1,
        text: 'second page',
      );
      await first;
      synthesizer.requests.first.complete(_wav());
      await synthesizer.waitForRequests(2);
      synthesizer.requests.last.complete(_wav());
      await _waitUntil(() => playback.isPlaying);

      expect(playback.played, hasLength(1));
      expect(service.activePageIndex, 1);
      expect(service.isPlaying, isTrue);
      playback.finish();
      await second;
      expect(service.status, FishAudioSpeechState.idle);
    });

    test('playback gets speed and volume, and stop() stops it', () async {
      fishAudioSetting.speechSpeed.value = 1.5;
      fishAudioSetting.speechVolume.value = 0.25;
      final Future<void> speaking = service.speakText(
        pageIndex: 0,
        text: 'hello',
      );
      await synthesizer.waitForRequests(1);
      synthesizer.requests.single.complete(_wav());
      await _waitUntil(() => playback.isPlaying);

      expect(playback.speed, 1.5);
      expect(playback.volume, 0.25);
      await service.stop();
      await speaking;
      expect(playback.isPlaying, isFalse);
      expect(service.status, FishAudioSpeechState.idle);
    });
  });

  group('prefetch', () {
    test('fills the cache without changing visible state', () async {
      final Future<void> prefetch = service.prefetch(text: 'next page');
      await synthesizer.waitForRequests(1);
      expect(service.status, FishAudioSpeechState.idle);
      expect(service.activePageIndex, isNull);
      synthesizer.requests.single.complete(_wav());
      await prefetch;

      await service.synthesizeToFile(pageIndex: 1, text: 'next page');
      expect(synthesizer.requests, hasLength(1));
    });

    test('is joined by a foreground request for the same text', () async {
      unawaited(service.prefetch(text: 'next page'));
      await synthesizer.waitForRequests(1);
      final Future<File> foreground = service.synthesizeToFile(
        pageIndex: 1,
        text: 'next page',
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      synthesizer.requests.single.complete(_wav());
      expect((await foreground).existsSync(), isTrue);
      expect(synthesizer.requests, hasLength(1));
      expect(synthesizer.tokens.single.isCancelled, isFalse);
    });

    test('is cancelled by a foreground request for other text', () async {
      unawaited(service.prefetch(text: 'next page'));
      await synthesizer.waitForRequests(1);
      final Future<File> foreground = service.synthesizeToFile(
        pageIndex: 3,
        text: 'another page',
      );
      await synthesizer.waitForRequests(2);
      expect(synthesizer.tokens.first.isCancelled, isTrue);
      synthesizer.requests.last.complete(_wav());
      await foreground;
    });

    test('waits for the current page before starting', () async {
      final Future<File> foreground = service.synthesizeToFile(
        pageIndex: 0,
        text: 'current page',
      );
      await synthesizer.waitForRequests(1);
      final Future<void> prefetch = service.prefetch(text: 'next page');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(synthesizer.requests, hasLength(1));

      synthesizer.requests.first.complete(_wav());
      await foreground;
      await synthesizer.waitForRequests(2);
      synthesizer.requests.last.complete(_wav());
      await prefetch;
    });

    test('does nothing when disabled', () async {
      fishAudioSetting.prefetchNextPage.value = false;
      await service.prefetch(text: 'next page');
      expect(synthesizer.requests, isEmpty);
    });
  });

  group('cache', () {
    File entry(String name, {required int ageMinutes, int size = 100}) {
      final File file = File(p.join(cache.path, name))
        ..writeAsBytesSync(_wav(size));
      file.setLastModifiedSync(
        DateTime.now().subtract(Duration(minutes: ageMinutes)),
      );
      return file;
    }

    FishAudioSpeechService bounded(int bytes) => FishAudioSpeechService(
      playback: playback,
      cacheDirectory: cache,
      synthesizer: synthesizer.call,
      maxCacheBytes: bytes,
    );

    test('defaults to 512 MB', () {
      expect(service.maxCacheBytes, 512 * 1024 * 1024);
    });

    test('evicts the least recently used files first', () async {
      final File oldest = entry('a.wav', ageMinutes: 30);
      final File middle = entry('b.wav', ageMinutes: 20);
      final File newest = entry('c.wav', ageMinutes: 10);

      await bounded(200).trimCache();

      expect(oldest.existsSync(), isFalse);
      expect(middle.existsSync(), isTrue);
      expect(newest.existsSync(), isTrue);
    });

    test('never deletes the file being played', () async {
      service = bounded(150);
      final Future<void> speaking = service.speakText(
        pageIndex: 0,
        text: 'hello',
      );
      await synthesizer.waitForRequests(1);
      synthesizer.requests.single.complete(_wav());
      await _waitUntil(() => playback.isPlaying);
      final File playing = File(playback.played.single)
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 2)),
        );
      final File other = entry('other.wav', ageMinutes: 1);

      await service.trimCache();
      expect(playing.existsSync(), isTrue);
      expect(other.existsSync(), isFalse);

      expect(await service.clearCache(), 0);
      expect(playing.existsSync(), isTrue);
      playback.finish();
      await speaking;
    });
  });

  group('LAN host synthesis', () {
    test('is not cancelled by local stop() or a local request', () async {
      final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
      final Completer<void> release = Completer<void>();
      final List<HttpRequest> received = <HttpRequest>[];
      server.listen((HttpRequest request) async {
        received.add(request);
        await release.future;
        request.response.add(_wav());
        await request.response.close();
      });
      addTearDown(() => server.close(force: true));
      fishAudioSetting.endpointUrl.value = 'http://127.0.0.1:${server.port}';
      fishAudioSetting.enableAudioCache.value = false;

      final Future<List<int>> forPeer = service.synthesizeAudioBytesCached(
        text: 'peer text',
      );
      await _waitUntil(() => received.length == 1);
      final Future<File> local = service.synthesizeToFile(
        pageIndex: 0,
        text: 'local text',
      );
      final Future<void> localCancelled = expectLater(local, _throwsCancelled);
      await synthesizer.waitForRequests(1);
      await service.stop();
      await localCancelled;
      release.complete();

      expect(await forPeer, hasLength(100));
    });
  });

  group('local server ownership', () {
    test('a tracked server is stopped when its settings change', () async {
      final Process process = await Process.start('sleep', <String>['30']);
      addTearDown(process.kill);
      service.trackLocalServer(process);

      fishAudioSetting.endpointUrl.value = 'http://127.0.0.1:9999';

      expect(
        await process.exitCode.timeout(const Duration(seconds: 5)),
        isNot(0),
      );
    }, skip: Platform.isWindows);
  });
}
