import 'dart:async';

/// What the scheduler may do with a page right now.
enum ContinuousPageState {
  /// Needs a translation and its image is available.
  pending,

  /// Not ready yet (image still loading, or another flow is translating it).
  waiting,

  /// Translated, or known to have no text.
  done,
}

enum ContinuousPageOutcome {
  done,
  cancelled,

  /// Worth another try, e.g. the image download timed out.
  retry,
  failed,

  /// No engine is able to translate; every other page would fail as well.
  setupRequired,
}

/// Pages to keep translated: the visible ones first, then the following ones
/// until [count] pages are covered. A null [count] means up to the last page.
List<int> continuousTranslationWindow({
  required int current,
  required Iterable<int> visible,
  required int pageCount,
  int? count,
}) {
  if (current < 0 || current >= pageCount) {
    return const <int>[];
  }
  final Set<int> pages = <int>{
    current,
    // A stale viewport (just after a jump) does not contain the current page.
    if (visible.contains(current))
      ...(visible.where((int page) => page >= 0 && page < pageCount).toList()
        ..sort()),
  };
  int next = pages.reduce((int a, int b) => a > b ? a : b) + 1;
  while (next < pageCount && (count == null || pages.length < count)) {
    pages.add(next++);
  }
  return pages.toList(growable: false);
}

/// Keeps the pages around the reading position translated, one batch at a
/// time. The visible page always goes first: work on another page is cancelled
/// when a page that still needs translating comes on screen.
class ReaderContinuousTranslation {
  ReaderContinuousTranslation({
    required this.window,
    required this.visiblePages,
    required this.stateOf,
    required this.translate,
    required this.cancelActive,
    required this.onSetupRequired,
    required this.onRepeatedFailure,
    this.batchSize = _one,
    this.pageTurnDebounce = const Duration(milliseconds: 300),
    this.waitingInterval = const Duration(seconds: 1),
  });

  static int _one() => 1;
  static const int _maxAttempts = 3;
  static const int _maxConsecutiveFailures = 3;

  final List<int> Function() window;
  final Set<int> Function() visiblePages;
  final ContinuousPageState Function(int page) stateOf;
  final Future<Map<int, ContinuousPageOutcome>> Function(List<int> pages)
  translate;
  final void Function() cancelActive;
  final void Function() onSetupRequired;
  final void Function() onRepeatedFailure;
  final int Function() batchSize;
  final Duration pageTurnDebounce;
  final Duration waitingInterval;

  bool _enabled = false;
  bool _paused = false;
  Completer<void>? _running;
  List<int> _active = const <int>[];
  Timer? _timer;
  int _consecutiveFailures = 0;

  /// Failed attempts per page; a page is given up at [_maxAttempts].
  final Map<int, int> _attempts = <int, int>{};

  bool get enabled => _enabled;

  /// Whether the running work is only for pages not yet on screen.
  bool get isWorkingAhead =>
      _active.isNotEmpty && !_active.any(visiblePages().contains);

  void start() {
    _enabled = true;
    _reset();
    _schedule(Duration.zero);
  }

  void stop() {
    _enabled = false;
    _timer?.cancel();
    _timer = null;
    if (_active.isNotEmpty) {
      cancelActive();
    }
  }

  void onPageChanged() {
    if (_enabled) {
      _schedule(pageTurnDebounce);
    }
  }

  /// Gives failed pages another chance, after the settings changed.
  void retryFailed() {
    if (_enabled) {
      _reset();
      _schedule(Duration.zero);
    }
  }

  /// Runs [action] while no page is being translated here.
  Future<void> runExclusive(Future<void> Function() action) async {
    _paused = true;
    try {
      if (_active.isNotEmpty) {
        cancelActive();
      }
      await _running?.future;
      await action();
    } finally {
      _paused = false;
      if (_enabled) {
        _schedule(Duration.zero);
      }
    }
  }

  void _reset() {
    _attempts.clear();
    _consecutiveFailures = 0;
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    _timer = Timer(delay, () {
      _timer = null;
      _sync();
    });
  }

  void _sync() {
    if (!_enabled || _paused) {
      return;
    }
    if (_active.isNotEmpty) {
      final List<int> pages = window();
      final Set<int> visible = visiblePages();
      final bool visibleNeedsWork = pages.any(
        (int page) =>
            visible.contains(page) &&
            !_active.contains(page) &&
            _isPending(page),
      );
      final bool useful =
          visibleNeedsWork
              ? _active.any(visible.contains)
              : _active.any(pages.contains);
      if (!useful) {
        cancelActive();
      }
      // The loop below picks the next page as soon as this one ends.
      return;
    }
    if (_running == null) {
      unawaited(_run());
    }
  }

  bool _isPending(int page) =>
      (_attempts[page] ?? 0) < _maxAttempts &&
      stateOf(page) == ContinuousPageState.pending;

  Future<void> _run() async {
    final Completer<void> running = _running = Completer<void>();
    try {
      while (_enabled && !_paused) {
        final List<int> pages = window();
        final List<int> batch = pages
            .where(_isPending)
            .take(batchSize() < 1 ? 1 : batchSize())
            .toList(growable: false);
        if (batch.isEmpty) {
          if (pages.any(
            (int page) => stateOf(page) == ContinuousPageState.waiting,
          )) {
            _timer ??= Timer(waitingInterval, () {
              _timer = null;
              _sync();
            });
          }
          return;
        }
        _active = batch;
        Map<int, ContinuousPageOutcome> outcomes;
        try {
          outcomes = await translate(batch);
        } on Object {
          outcomes = <int, ContinuousPageOutcome>{
            for (final int page in batch) page: ContinuousPageOutcome.failed,
          };
        } finally {
          _active = const <int>[];
        }
        if (!_enabled) {
          return;
        }
        for (final int page in batch) {
          switch (outcomes[page] ?? ContinuousPageOutcome.failed) {
            case ContinuousPageOutcome.done:
              _consecutiveFailures = 0;
              if (stateOf(page) == ContinuousPageState.pending) {
                // The result could not be kept; do not translate it in a loop.
                _attempts[page] = _maxAttempts;
              }
            case ContinuousPageOutcome.cancelled:
              break;
            case ContinuousPageOutcome.retry:
              _attempts[page] = (_attempts[page] ?? 0) + 1;
            case ContinuousPageOutcome.failed:
              _attempts[page] = _maxAttempts;
              _consecutiveFailures++;
            case ContinuousPageOutcome.setupRequired:
              stop();
              onSetupRequired();
              return;
          }
        }
        if (_consecutiveFailures >= _maxConsecutiveFailures) {
          stop();
          onRepeatedFailure();
          return;
        }
      }
    } finally {
      _running = null;
      running.complete();
    }
  }
}
