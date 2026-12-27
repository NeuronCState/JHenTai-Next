import 'dart:math';

import 'package:flutter/foundation.dart';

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
  }

  void stop() {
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
      _set(max(minimum, limit ~/ 2));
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
    final double speed =
        _bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
    final bool failing = _failed * 4 > results;
    _startWindow();

    if (failing) {
      _reference = null;
      _set(max(minimum, limit * 3 ~/ 4));
      return;
    }
    final double? reference = _reference;
    if (reference == null || speed > reference * 1.05) {
      _reference = speed;
      _set(min(_maximum, limit + 1));
    } else if (speed < reference * 0.7) {
      _reference = speed;
      _set(max(minimum, limit - 1));
    } else {
      // Fades, so that a higher limit is tried again later.
      _reference = reference * 0.97;
    }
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
