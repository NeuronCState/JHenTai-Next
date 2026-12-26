import 'dart:async';
import 'dart:io';

import '../aria2_downloader.dart';
import 'dart_download_engine.dart';
import 'download_engine.dart';
import 'download_job.dart';

/// Prefers [native] (aria2) and falls back to [fallback] (Dart).
///
/// The two keep partial data under different names, so switching engines
/// restarts from that engine's own data and can never mix formats.
class SelectingDownloadEngine implements DownloadEngine {
  SelectingDownloadEngine({
    required this.native,
    required this.fallback,
  });

  /// One engine for the whole app, so there is only one aria2c process.
  static final SelectingDownloadEngine shared = SelectingDownloadEngine(
    native: Aria2DownloadEngine(),
    fallback: DartDownloadEngine(),
  );

  final DownloadEngine native;
  final DownloadEngine fallback;

  final Set<String> _activeTargets = <String>{};

  @override
  String get name => 'auto';

  @override
  Future<bool> isAvailable() async => true;

  @override
  bool supports(DownloadRequest request) => fallback.supports(request);

  @override
  DownloadHandle start(DownloadRequest request) {
    final String key = request.targetFile.absolute.path;
    if (!_activeTargets.add(key)) {
      throw StateError('A download for this file is already running.');
    }
    final _SelectingHandle handle = _SelectingHandle(this, request);
    handle.result
        .then<void>((_) {}, onError: (Object _) {})
        .whenComplete(() => _activeTargets.remove(key));
    return handle;
  }

  Future<DownloadEngine> _choose(DownloadRequest request) async {
    // Data already fetched by the Dart engine is worth more than aria2.
    if (native.supports(request) &&
        await fallback.partialBytes(request.targetFile) == 0 &&
        await native.isAvailable()) {
      return native;
    }
    return fallback;
  }

  @override
  Future<int> partialBytes(File targetFile) async {
    final int bytes = await fallback.partialBytes(targetFile);
    return bytes > 0 ? bytes : native.partialBytes(targetFile);
  }

  @override
  Future<void> discardPartial(File targetFile) async {
    await native.discardPartial(targetFile);
    await fallback.discardPartial(targetFile);
  }

  @override
  Future<void> dispose() async {
    await native.dispose();
    await fallback.dispose();
  }
}

class _SelectingHandle implements DownloadHandle {
  _SelectingHandle(this.engine, this.request) {
    _result.future.ignore();
    unawaited(_run());
  }

  final SelectingDownloadEngine engine;
  final DownloadRequest request;

  final StreamController<DownloadProgress> _progress =
      StreamController<DownloadProgress>.broadcast();
  final Completer<File> _result = Completer<File>();
  DownloadHandle? _inner;
  bool _paused = false;
  bool _cancelled = false;
  bool _keepPartial = false;

  @override
  Stream<DownloadProgress> get progress => _progress.stream;

  @override
  Future<File> get result => _result.future;

  Future<void> _run() async {
    try {
      DownloadEngine selected = await engine._choose(request);
      while (true) {
        if (_cancelled) {
          if (!_keepPartial) {
            await engine.discardPartial(request.targetFile);
          }
          throw const DownloadCancelledException();
        }
        final DownloadEngine other =
            identical(selected, engine.native)
                ? engine.fallback
                : engine.native;
        await other.discardPartial(request.targetFile);
        try {
          final DownloadHandle inner = _inner = selected.start(request);
          final StreamSubscription<DownloadProgress> forward = inner.progress
              .listen(_progress.add);
          if (_paused) {
            await inner.pause();
          }
          if (_cancelled) {
            await inner.cancel(keepPartial: _keepPartial);
          }
          try {
            await inner.result;
          } finally {
            await forward.cancel();
          }
          if (!_keepPartial) {
            await other.discardPartial(request.targetFile);
          }
          break;
        } on DownloadUnsupportedException {
          if (!identical(selected, engine.native)) {
            rethrow;
          }
          // aria2 could not be started or refused the job.
          selected = engine.fallback;
        }
      }
      _result.complete(request.targetFile);
    } on Object catch (error, stack) {
      _result.completeError(mapDownloadError(error), stack);
    } finally {
      unawaited(_progress.close());
    }
  }

  @override
  Future<void> pause() async {
    _paused = true;
    await _inner?.pause();
  }

  @override
  Future<void> resume() async {
    _paused = false;
    await _inner?.resume();
  }

  @override
  Future<void> cancel({bool keepPartial = false}) async {
    if (_result.isCompleted) {
      return;
    }
    _cancelled = true;
    _keepPartial = keepPartial;
    await _inner?.cancel(keepPartial: keepPartial);
    try {
      await _result.future;
    } on Object {
      // The outcome is delivered through [result].
    }
  }
}
