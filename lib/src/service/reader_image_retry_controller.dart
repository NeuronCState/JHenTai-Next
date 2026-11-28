import 'dart:async';

import 'package:extended_image_library/extended_image_library.dart';

/// Owns one pending retry per page and keeps its budget across failed reloads.
/// Completion, a manual reload and reader disposal cancel stale delayed work.
class ReaderImageRetryController {
  final Map<int, Timer> _pending = <int, Timer>{};
  final Map<int, int> _attempts = <int, int>{};
  bool _disposed = false;

  int attemptsFor(int index) => _attempts[index] ?? 0;

  bool schedule({
    required int index,
    required int maxAttempts,
    required Duration delay,
    required bool Function() enabled,
    required void Function() onRetry,
  }) {
    if (_disposed ||
        !enabled() ||
        _pending.containsKey(index) ||
        attemptsFor(index) >= maxAttempts) {
      return false;
    }
    _attempts[index] = attemptsFor(index) + 1;
    _pending[index] = Timer(delay, () {
      _pending.remove(index);
      if (!_disposed && enabled()) {
        onRetry();
      }
    });
    return true;
  }

  void cancelPending(int index) => _pending.remove(index)?.cancel();

  void reset(int index) {
    cancelPending(index);
    _attempts.remove(index);
  }

  void dispose() {
    _disposed = true;
    for (final Timer timer in _pending.values) {
      timer.cancel();
    }
    _pending.clear();
    _attempts.clear();
  }
}

/// Distinguishes a transport retry from EH's expensive reload-key operation.
class ReaderImageRetryPlan {
  const ReaderImageRetryPlan({required this.refreshUrl, required this.delay});

  final bool refreshUrl;
  final Duration delay;

  static ReaderImageRetryPlan? forFailure({
    required Object? error,
    required int attempts,
    required bool urlRefreshUsed,
    Duration retryInterval = const Duration(milliseconds: 500),
  }) {
    Duration delay = Duration(
      milliseconds: (retryInterval.inMilliseconds * (1 << attempts.clamp(0, 4)))
          .clamp(0, 8000),
    );
    bool refreshUrl = false;
    if (error is ExtendedImageNetworkException) {
      if (!error.isTransient && !error.requiresUrlRefresh) {
        return null;
      }
      refreshUrl = error.requiresUrlRefresh;
      if (refreshUrl && urlRefreshUsed) {
        return null;
      }
      if (error.retryAfter != null && error.retryAfter! > delay) {
        delay = error.retryAfter!;
      }
    }
    return ReaderImageRetryPlan(refreshUrl: refreshUrl, delay: delay);
  }
}
