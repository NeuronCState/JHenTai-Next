import 'dart:math';

import 'package:flutter/foundation.dart';

import '../service/log.dart';

final AdaptiveConcurrency downloadConcurrency = AdaptiveConcurrency();

/// Finds how many gallery images are worth downloading at once: it adds one
/// while that makes the total faster and backs off when images start failing.
class AdaptiveConcurrency extends ChangeNotifier {
  AdaptiveConcurrency({DateTime Function()? now}) : _now = now ?? DateTime.now;

  static const int minimum = 2;
  static const Duration _window = Duration(seconds: 10);
  static const int _minimumResults = 3;

  final DateTime Function() _now;
  int? _limit;
  int _maximum = minimum;
  DateTime? _windowStart;
  int _bytes = 0;
  int _completed = 0;
  int _failed = 0;
  double? _reference;

  /// Null while inactive: the download setting applies then.
  int? get limit => _limit;

  void start({required int maximum, required int initial}) {
    _maximum = max(minimum, maximum);
    _reference = null;
    _startWindow();
    _set(initial.clamp(minimum, _maximum));
    log.info(
      '[Concurrency] start: limit=$_limit (initial=$initial, max=$_maximum)',
    );
  }

  void stop() {
    if (_limit != null) {
      log.info('[Concurrency] stop (was=$_limit)');
    }
    _limit = null;
    notifyListeners();
  }

  void completed(int bytes) {
    _bytes += bytes;
    _completed++;
    _evaluate();
  }

  void failed() {
    _failed++;
    _evaluate();
  }

  /// The server asked for fewer requests: obey at once.
  void rateLimited() {
    final int? limit = _limit;
    if (limit != null) {
      _reference = null;
      _startWindow();
      final int next = max(minimum, limit ~/ 2);
      log.warning('[Concurrency] rate-limited: $limit -> $next');
      _set(next);
    }
  }

  void _evaluate() {
    final int? limit = _limit;
    final DateTime? started = _windowStart;
    if (limit == null || started == null) {
      return;
    }
    final Duration elapsed = _now().difference(started);
    final int results = _completed + _failed;
    if (elapsed < _window || results < _minimumResults) {
      return;
    }
    final int completed = _completed;
    final int failed = _failed;
    final double speed =
        _bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
    final bool failing = failed * 4 > results;
    _startWindow();

    final String speedMbps = (speed / 1024 / 1024).toStringAsFixed(2);
    final double? reference = _reference;
    final String refMbps =
        reference == null
            ? '-'
            : '${(reference / 1024 / 1024).toStringAsFixed(2)}MB/s';
    int next = limit;
    String reason = 'steady';

    if (failing) {
      _reference = null;
      next = max(minimum, limit * 3 ~/ 4);
      reason = 'failing';
    } else if (reference == null || speed > reference * 1.05) {
      _reference = speed;
      next = min(_maximum, limit + 1);
      reason = 'ramp-up';
    } else if (speed < reference * 0.7) {
      _reference = speed;
      next = max(minimum, limit - 1);
      reason = 'back-off';
    } else {
      // Fades, so that a higher limit is tried again later.
      _reference = reference * 0.97;
    }
    log.info(
      '[Concurrency] window: elapsed=${elapsed.inMilliseconds}ms, ok=$completed, fail=$failed, speed=${speedMbps}MB/s, ref=$refMbps, limit=$limit -> $next ($reason)',
    );
    _set(next);
  }

  void _startWindow() {
    _windowStart = _now();
    _bytes = 0;
    _completed = 0;
    _failed = 0;
  }

  void _set(int value) {
    if (_limit != value) {
      _limit = value;
      notifyListeners();
    }
  }
}
