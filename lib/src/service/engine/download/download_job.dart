import 'dart:async';
import 'dart:io';

import 'download_engine.dart';

/// Thrown inside an attempt when pause or cancel interrupts it.
class DownloadInterrupted implements Exception {
  const DownloadInterrupted();
}

class AbortSignal {
  final Completer<void> _completer = Completer<void>();
  final Set<void Function()> _callbacks = <void Function()>{};

  bool get aborted => _completer.isCompleted;

  void check() {
    if (aborted) {
      throw const DownloadInterrupted();
    }
  }

  /// Returns a function that removes the callback again.
  void Function() onAbort(void Function() callback) {
    if (aborted) {
      callback();
      return () {};
    }
    _callbacks.add(callback);
    return () => _callbacks.remove(callback);
  }

  void abort() {
    if (aborted) {
      return;
    }
    _completer.complete();
    for (final void Function() callback in _callbacks.toList()) {
      callback();
    }
    _callbacks.clear();
  }

  /// [future], unless aborted first. A value arriving late goes to [onLate].
  Future<T> race<T>(Future<T> future, {void Function(T value)? onLate}) {
    if (aborted) {
      future.then((T value) => onLate?.call(value)).ignore();
      return Future<T>.error(const DownloadInterrupted());
    }
    final Completer<T> result = Completer<T>();
    final void Function() remove = onAbort(() {
      if (!result.isCompleted) {
        result.completeError(const DownloadInterrupted());
      }
    });
    future.then(
      (T value) {
        remove();
        if (result.isCompleted) {
          onLate?.call(value);
        } else {
          result.complete(value);
        }
      },
      onError: (Object error, StackTrace stack) {
        remove();
        if (!result.isCompleted) {
          result.completeError(error, stack);
        }
      },
    );
    return result.future;
  }

  Future<void> delay(Duration duration) async {
    final Completer<void> done = Completer<void>();
    final Timer timer = Timer(duration, () {
      if (!done.isCompleted) {
        done.complete();
      }
    });
    final void Function() remove = onAbort(() {
      timer.cancel();
      if (!done.isCompleted) {
        done.complete();
      }
    });
    await done.future;
    remove();
    check();
  }
}

/// The pause / resume / cancel state machine shared by the engines.
abstract class DownloadJob implements DownloadHandle {
  DownloadJob(this.request) {
    _result.future.ignore();
  }

  final DownloadRequest request;

  final StreamController<DownloadProgress> _progress =
      StreamController<DownloadProgress>.broadcast();
  final Completer<File> _result = Completer<File>();
  AbortSignal? _abort;
  Completer<void>? _idle;
  Completer<void>? _resume;
  bool _paused = false;
  bool _cancelled = false;
  bool _keepPartial = false;
  int _received = 0;
  int? _total;

  /// Downloads, verifies and publishes [DownloadRequest.targetFile].
  Future<void> attempt(AbortSignal abort);

  Future<void> discardPartial();

  /// Called once, after the job has finished in any way.
  void onFinished() {}

  @override
  Stream<DownloadProgress> get progress => _progress.stream;

  @override
  Future<File> get result => _result.future;

  void report(
    int received,
    int? total, {
    double bytesPerSecond = 0,
    int connections = 0,
    DownloadStatus status = DownloadStatus.running,
  }) {
    _received = received;
    _total = total;
    if (!_progress.isClosed) {
      _progress.add(
        DownloadProgress(
          status: status,
          receivedBytes: received,
          totalBytes: total,
          bytesPerSecond: bytesPerSecond,
          connections: connections,
        ),
      );
    }
  }

  void run() => unawaited(_drive());

  Future<void> _drive() async {
    // Let the caller subscribe to [progress] first.
    await null;
    try {
      while (true) {
        if (_cancelled) {
          if (!_keepPartial) {
            await discardPartial();
          }
          throw const DownloadCancelledException();
        }
        if (_paused) {
          report(_received, _total, status: DownloadStatus.paused);
          _resume = Completer<void>();
          await _resume!.future;
          continue;
        }
        final AbortSignal abort = _abort = AbortSignal();
        final Completer<void> idle = _idle = Completer<void>();
        try {
          await attempt(abort);
          break;
        } on Object catch (error) {
          if (abort.aborted) {
            continue;
          }
          throw mapDownloadError(error);
        } finally {
          _abort = null;
          idle.complete();
        }
      }
      report(_received, _total, status: DownloadStatus.completed);
      _result.complete(request.targetFile);
    } on Object catch (error, stack) {
      report(
        _received,
        _total,
        status:
            error is DownloadCancelledException
                ? DownloadStatus.cancelled
                : DownloadStatus.failed,
      );
      _result.completeError(mapDownloadError(error), stack);
    } finally {
      onFinished();
      unawaited(_progress.close());
    }
  }

  @override
  Future<void> pause() async {
    if (_result.isCompleted || _cancelled) {
      return;
    }
    _paused = true;
    _abort?.abort();
    await _idle?.future;
  }

  @override
  Future<void> resume() async {
    _paused = false;
    if (_resume?.isCompleted == false) {
      _resume!.complete();
    }
  }

  @override
  Future<void> cancel({bool keepPartial = false}) async {
    if (_result.isCompleted) {
      return;
    }
    _cancelled = true;
    _keepPartial = keepPartial;
    _abort?.abort();
    if (_resume?.isCompleted == false) {
      _resume!.complete();
    }
    try {
      await _result.future;
    } on Object {
      // The outcome is delivered through [result].
    }
  }
}

Object mapDownloadError(Object error) {
  if (error is DownloadException || error is Error) {
    return error;
  }
  if (error is FileSystemException) {
    return mapFileError(error);
  }
  if (error is TimeoutException) {
    return const DownloadNetworkException('connection stalled');
  }
  if (error is SocketException) {
    return DownloadNetworkException('socket error: ${error.message}');
  }
  if (error is HttpException) {
    return DownloadNetworkException('HTTP error: ${error.message}');
  }
  if (error is TlsException) {
    return DownloadNetworkException('TLS error: ${error.message}');
  }
  return DownloadNetworkException('${error.runtimeType}');
}

DownloadException mapFileError(FileSystemException error) {
  final int? code = error.osError?.errorCode;
  final bool full =
      Platform.isWindows
          ? code == 39 || code == 112 || code == 1295
          : code == 28 || code == 69 || code == 122;
  final String message = '${error.message} (${error.osError?.message ?? ''})';
  return full
      ? DownloadDiskFullException(message)
      : DownloadFileException(message);
}

/// A URL safe to put in an error message.
String describeUri(Uri uri) => '${uri.scheme}://${uri.host}${uri.path}';
