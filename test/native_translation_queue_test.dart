import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/bridge/native_reader_session_manager.dart';
import 'package:jhentai/src/bridge/native_translation_queue.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/path_service.dart';

/// Records the order in which pages reach the engine; page `index` blocks
/// until its gate completes.
class _RecordingTranslation extends ImageTranslationService {
  final List<String> order = <String>[];
  final Map<String, Completer<void>> gates = <String, Completer<void>>{};
  final Map<String, Completer<void>> entered = <String, Completer<void>>{};
  Object? failure;

  Completer<void> gate(String page) => gates[page] = Completer<void>();
  Future<void> started(String page) =>
      (entered[page] ??= Completer<void>()).future;

  Future<void> _visit(String tag, ImageTranslationRequest request) async {
    final String page = request.imagePath!.split('/').last;
    order.add('$tag:$page');
    (entered[page] ??= Completer<void>()).complete();
    await gates[page]?.future;
  }

  @override
  String get configurationKey => 'fixture';

  @override
  Future<bool> hydrateResult(ImageTranslationRequest request) async => false;

  @override
  Future<void> translate(
    ImageTranslationRequest request, {
    bool force = false,
  }) async {
    await _visit('page', request);
    if (failure case final Object error) {
      throw error;
    }
  }

  @override
  Future<RecognizedImage?> recognizeImage(
    ImageTranslationRequest request, {
    bool force = false,
  }) async {
    await _visit('speech', request);
    return null;
  }
}

void main() {
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('jh-translation-queue');
    pathService.tempDir = temp;
    for (int i = 1; i <= 4; i++) {
      await File('${temp.path}/$i.jpg').writeAsString('page $i');
    }
  });

  tearDown(() => temp.delete(recursive: true));

  Future<(NativeReaderSessionManager, String)> open(
    _RecordingTranslation translation,
  ) async {
    final NativeReaderSessionManager manager = NativeReaderSessionManager(
      imageResolver: NativeImageResolver(
        cacheDirectoryProvider: () async => temp,
      ),
      translationService: translation,
      readProgressSaver: (_, _) async {},
      readProgressLoader: (_) async => 0,
      bookmarkLoader: (_) async => <int>[],
    );
    final Map<String, dynamic> opened = await manager.openSession(
      <String, dynamic>{'source': 'local', 'localPath': temp.path},
    );
    return (manager, opened['sessionId'] as String);
  }

  Map<String, dynamic> translatePage(String session, int index) =>
      <String, dynamic>{
        'sessionId': session,
        'pageIndex': index,
        'preferTranslation': true,
      };

  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 50));

  test('queue is one-at-a-time, by priority, FIFO, and survives failures', () async {
    final NativeTranslationQueue queue = NativeTranslationQueue();
    final List<String> ran = <String>[];
    int active = 0;
    Future<void> add(
      String name,
      NativeTranslationPriority priority, {
      bool fail = false,
      String owner = 'a',
    }) => queue.add(
      owner: owner,
      priority: () => priority,
      run: () async {
        expect(++active, 1);
        await Future<void>.delayed(Duration.zero);
        active--;
        ran.add(name);
        if (fail) throw StateError(name);
      },
    );
    const NativeTranslationPriority high = NativeTranslationPriority.interactive;
    const NativeTranslationPriority low = NativeTranslationPriority.background;

    final Future<void> first = add('running', low);
    await Future<void>.delayed(Duration.zero);
    final Future<void> failing = add('high-1', high, fail: true);
    final Future<void> failed = expectLater(failing, throwsStateError);
    final List<Future<void>> rest = <Future<void>>[
      add('low-1', low),
      add('dropped', high, owner: 'b'),
      add('low-2', low),
      add('high-2', high),
    ];
    queue.drop('b');
    await Future.wait(<Future<void>>[first, failed, ...rest]);

    expect(ran, <String>['running', 'high-1', 'high-2', 'low-1', 'low-2']);
  });

  test('speech and the current page overtake queued batch pages', () async {
    final _RecordingTranslation translation = _RecordingTranslation();
    final (NativeReaderSessionManager manager, String session) = await open(
      translation,
    );
    final Completer<void> running = translation.gate('2.jpg');
    final List<Future<Object?>> jobs = <Future<Object?>>[
      manager.getPageImage(translatePage(session, 1)),
    ];
    await translation.started('2.jpg');
    jobs.add(manager.getPageImage(translatePage(session, 2)));
    jobs.add(manager.getPageImage(translatePage(session, 3)));
    await settle();
    jobs.add(
      manager.extractPageSpeechText(<String, dynamic>{
        'sessionId': session,
        'pageIndex': 0,
      }),
    );
    await settle();
    // The reader jumps to page 4 while it is still queued.
    await manager.saveProgress(<String, dynamic>{
      'sessionId': session,
      'pageIndex': 3,
    });
    running.complete();
    await Future.wait(jobs);

    // Page 4 and speech are both interactive (FIFO); page 3 is last.
    expect(translation.order, <String>[
      'page:2.jpg',
      'page:4.jpg',
      'speech:1.jpg',
      'page:3.jpg',
    ]);
  });

  test('closing a session drops its queued jobs', () async {
    final _RecordingTranslation translation = _RecordingTranslation();
    final (NativeReaderSessionManager manager, String session) = await open(
      translation,
    );
    final Completer<void> running = translation.gate('1.jpg');
    final Future<void> first = expectLater(
      manager.getPageImage(translatePage(session, 0)),
      throwsA(anything),
    );
    await translation.started('1.jpg');
    final Future<void> queuedPage = expectLater(
      manager.getPageImage(translatePage(session, 1)),
      throwsA(anything),
    );
    await settle();
    final Future<Map<String, dynamic>> speech = manager.extractPageSpeechText(
      <String, dynamic>{'sessionId': session, 'pageIndex': 2},
    );
    await settle();

    manager.closeSession(<String, dynamic>{'sessionId': session});
    // Queued callers are released without waiting for the running job.
    await queuedPage;
    expect((await speech)['error'], 'SESSION_NOT_FOUND');
    running.complete();
    await first;

    expect(translation.order, <String>['page:1.jpg']);
  });

  test('a thrown failure reports its reason and keeps the fallback', () async {
    final _RecordingTranslation translation =
        _RecordingTranslation()..failure = StateError('model file is corrupt');
    final (NativeReaderSessionManager manager, String session) = await open(
      translation,
    );

    final Map<String, dynamic> page = await manager.getPageImage(
      translatePage(session, 0),
    );
    expect(page['filePath'], '${temp.path}/1.jpg');
    expect(page['translationError'], 'TRANSLATION_FAILED');
    expect(page['translationErrorDetail'], contains('model file is corrupt'));

    translation.failure = const ImageTranslationException('ENGINE_NOT_READY');
    final Map<String, dynamic> next = await manager.getPageImage(
      translatePage(session, 1),
    );
    expect(next['translationError'], 'ENGINE_NOT_READY');
  });
}
