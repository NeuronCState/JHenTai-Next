import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import 'lan_protocol_v2.dart';

/// Reports how much of a transfer has arrived.
typedef LanFetchProgress = void Function(int received, int total);

/// Lets everyone who wants the same page share one transfer.
///
/// A caller that cancels gets null at once, but the transfer itself outlives
/// the last caller for [grace]: a page that scrolls out of view often comes
/// straight back. A transfer that is at least half done by then is finished,
/// because sending the page again would cost more.
class LanSharedFetches<T extends Object> {
  LanSharedFetches({this.grace = const Duration(milliseconds: 500)});

  final Duration grace;
  final Map<String, _SharedFetch<T>> _active = <String, _SharedFetch<T>>{};

  int get activeCount => _active.length;

  /// Runs [fetch] or joins the one already running for [key], using the
  /// priority and cancellation of [LanRequestOptions.current].
  Future<T?> run(
    String key,
    Future<T?> Function(LanFetchProgress onProgress) fetch,
  ) {
    final LanRequestOptions options = LanRequestOptions.current;
    if (options.cancellation?.isCancelled ?? false) {
      return Future<T?>.value();
    }
    _SharedFetch<T>? active = _active[key];
    if (active == null || active.cancellation.isCancelled || options.refresh) {
      final _SharedFetch<T> started = _SharedFetch<T>(grace);
      active = started;
      _active[key] = started;
      started.start(options, fetch, () {
        if (identical(_active[key], started)) {
          _active.remove(key);
        }
      });
    }
    return active.join(options.cancellation);
  }

  void cancelAll() {
    for (final _SharedFetch<T> fetch in _active.values.toList()) {
      fetch.abort();
    }
    _active.clear();
  }
}

class _SharedFetch<T extends Object> {
  _SharedFetch(this.grace);

  final Duration grace;
  final LanRequestCancellation cancellation = LanRequestCancellation();
  final Completer<T?> _result = Completer<T?>();
  int _waiters = 0;
  int _received = 0;
  int _total = 0;
  Timer? _graceTimer;

  void start(
    LanRequestOptions options,
    Future<T?> Function(LanFetchProgress onProgress) fetch,
    void Function() onDone,
  ) {
    // Everyone may have left by the time it fails.
    _result.future.ignore();
    final Future<T?> running = LanRequestOptions(
      priority: options.priority,
      cancellation: cancellation,
      refresh: options.refresh,
    ).run(
      () => Future<T?>.sync(
        () => fetch((int received, int total) {
          _received = received;
          _total = total;
        }),
      ),
    );
    running
        .whenComplete(() {
          _graceTimer?.cancel();
          onDone();
        })
        .then(_result.complete, onError: _result.completeError);
  }

  Future<T?> join(LanRequestCancellation? caller) {
    _waiters++;
    _graceTimer?.cancel();
    _graceTimer = null;
    final Completer<T?> own = Completer<T?>();
    final void Function()? detach = caller?.addListener(() {
      if (!own.isCompleted) {
        own.complete(null);
        _leave();
      }
    });
    _result.future.then(
      (T? value) {
        detach?.call();
        if (!own.isCompleted) {
          own.complete(value);
        }
      },
      onError: (Object error, StackTrace stack) {
        detach?.call();
        if (!own.isCompleted) {
          own.completeError(error, stack);
        }
      },
    );
    return own.future;
  }

  void _leave() {
    _waiters--;
    if (_waiters > 0 || _result.isCompleted) {
      return;
    }
    _graceTimer?.cancel();
    _graceTimer = Timer(grace, () {
      final bool nearlyDone = _total > 0 && _received * 2 >= _total;
      if (_waiters == 0 && !nearlyDone) {
        cancellation.cancel();
      }
    });
  }

  void abort() {
    _graceTimer?.cancel();
    cancellation.cancel();
  }
}

/// The last pages received, for phones that keep nothing on disk. Bounded by
/// size; the page used longest ago goes first.
class LanRecentBytes<T extends Object> {
  LanRecentBytes({this.maxBytes = 32 * 1024 * 1024});

  final int maxBytes;
  final LinkedHashMap<String, ({T value, Uint8List bytes})> _entries =
      LinkedHashMap<String, ({T value, Uint8List bytes})>();
  int _held = 0;

  ({T value, Uint8List bytes})? get(String key) {
    final ({T value, Uint8List bytes})? entry = _entries.remove(key);
    if (entry != null) {
      _entries[key] = entry;
    }
    return entry;
  }

  void put(String key, T value, Uint8List bytes) {
    remove(key);
    if (bytes.length > maxBytes) {
      return;
    }
    _entries[key] = (value: value, bytes: bytes);
    _held += bytes.length;
    while (_held > maxBytes) {
      remove(_entries.keys.first);
    }
  }

  void remove(String key) =>
      _held -= _entries.remove(key)?.bytes.length ?? 0;

  void clear() {
    _entries.clear();
    _held = 0;
  }
}
