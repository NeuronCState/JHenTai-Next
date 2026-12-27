import 'dart:async';

import 'package:dio/dio.dart';
import 'package:jhentai/src/network/network_route.dart';

/// One try of a download over one route.
class RouteAttempt {
  RouteAttempt._(this._race, this.route, this.index, this.canFallBack);

  final RouteRace<Object?> _race;
  final NetworkRoute route;

  /// Counts from zero; tells apart what the attempts write.
  final int index;

  /// Whether another route is left should this one fail.
  final bool canFallBack;

  /// Cancelled as soon as another attempt makes this one unnecessary.
  final CancelToken cancelToken = CancelToken();

  int _received = 0;
  int _total = -1;
  int _secondsReceiving = 0;

  bool get _hasAnswered => _received > 0;

  void onProgress(int received, int total) =>
      _race._onProgress(this, received, total);

  /// Makes this attempt the winner, unless another one was first.
  bool claim() => _race._claim(this);
}

/// Downloads over the picked route, and over a second one at the same time
/// when the first does not answer in time or delivers far too slowly. Whoever
/// is done first wins. Failed routes are replaced; at most three are used.
class RouteRace<T> {
  RouteRace({
    required this.selector,
    required this.uri,
    required this.send,
    this.hedgeAfter,
    this.cancelToken,
    this.onProgress,
    this.onRestart,
    this.onSecondRoute,
  });

  static const int _maxAttempts = 3;
  static const int _maxParallel = 2;

  /// A transfer is replaced when after this time it is slower than
  /// [_slowBytesPerSecond] and would still take longer than [_slowRemaining].
  static const int _slowAfterSeconds = 5;
  static const int _slowBytesPerSecond = 100 * 1000;
  static const int _slowRemaining = 10;

  final NetworkRouteSelector selector;
  final Uri uri;
  final Future<T> Function(RouteAttempt attempt) send;

  /// Null waits for the route to fail.
  final Duration? hedgeAfter;
  final CancelToken? cancelToken;

  /// Progress of the attempt that is furthest.
  final ProgressCallback? onProgress;

  /// Nothing is left of what was received, another route starts over.
  final void Function()? onRestart;
  final void Function(NetworkRoute slow)? onSecondRoute;

  final Completer<T> _result = Completer<T>();
  final Set<NetworkRoute> _tried = <NetworkRoute>{};
  final List<RouteAttempt> _running = <RouteAttempt>[];
  RouteAttempt? _winner;
  Timer? _hedgeTimer;
  Timer? _speedTimer;
  int _furthest = 0;
  late final int _attempts;

  bool get _isOver => _winner != null || _result.isCompleted;

  bool get _canStart =>
      !_isOver &&
      _tried.length < _attempts &&
      _running.length < _maxParallel;

  Future<T> run() async {
    final int routes = selector.routesFor(uri, true).toSet().length;
    _attempts = routes < _maxAttempts ? routes : _maxAttempts;
    unawaited(
      cancelToken?.whenCancel.then((_) {
        for (final RouteAttempt attempt in _running.toList()) {
          attempt.cancelToken.cancel();
        }
      }),
    );
    _start();
    try {
      return await _result.future;
    } finally {
      _hedgeTimer?.cancel();
      _speedTimer?.cancel();
    }
  }

  void _start() {
    final NetworkRoute route = selector.pick(uri, split: true, exclude: _tried);
    _tried.add(route);
    final RouteAttempt attempt = RouteAttempt._(
      this,
      route,
      _tried.length - 1,
      _tried.length < _attempts,
    );
    _running.add(attempt);
    selector.begin(route);
    if (cancelToken?.isCancelled ?? false) {
      attempt.cancelToken.cancel();
    }
    _hedgeTimer?.cancel();
    if (hedgeAfter case final Duration delay when attempt.canFallBack) {
      _hedgeTimer = Timer(delay, () {
        if (_canStart && !_running.any((RouteAttempt a) => a._hasAnswered)) {
          _startSecond(attempt);
        }
      });
    }
    unawaited(_run(attempt));
  }

  void _startSecond(RouteAttempt slow) {
    selector.slower(uri, slow.route);
    onSecondRoute?.call(slow.route);
    _start();
  }

  Future<void> _run(RouteAttempt attempt) async {
    try {
      final T value = await send(attempt);
      if (_claim(attempt) && !_result.isCompleted) {
        _result.complete(value);
      }
    } on Object catch (error, stack) {
      _onError(attempt, error, stack);
    } finally {
      _running.remove(attempt);
      selector.end(attempt.route);
    }
  }

  void _onError(RouteAttempt attempt, Object error, StackTrace stack) {
    // Leaves [_running] first, so that a replacement may start.
    _running.remove(attempt);
    if (_result.isCompleted || (_winner != null && _winner != attempt)) {
      return;
    }
    if (attempt.cancelToken.isCancelled && !(cancelToken?.isCancelled ?? false)) {
      return;
    }
    if (_winner == null && error is DioException && isRouteFailure(error)) {
      selector.failed(uri, attempt.route);
      if (_running.any((RouteAttempt a) => a._hasAnswered)) {
        return;
      }
      if (_canStart) {
        if (_running.isEmpty) {
          _furthest = 0;
          onRestart?.call();
        }
        _start();
        return;
      }
      if (_running.isNotEmpty) {
        return;
      }
    }
    _result.completeError(error, stack);
    _cancelOthers(attempt);
  }

  void _onProgress(RouteAttempt attempt, int received, int total) {
    if (_isOver || attempt.cancelToken.isCancelled || received <= 0) {
      return;
    }
    final bool isFirstAnswer = !attempt._hasAnswered;
    attempt
      .._received = received
      .._total = total;
    if (isFirstAnswer) {
      _hedgeTimer?.cancel();
      _cancelOthers(attempt, unansweredOnly: true);
      _speedTimer ??= Timer.periodic(
        const Duration(seconds: 1),
        (_) => _checkSpeed(),
      );
    }
    if (received > _furthest) {
      _furthest = received;
      onProgress?.call(received, total);
    }
  }

  void _checkSpeed() {
    for (final RouteAttempt attempt in _running) {
      if (attempt._hasAnswered) {
        attempt._secondsReceiving++;
      }
    }
    if (!_canStart || _running.length != 1) {
      return;
    }
    final RouteAttempt attempt = _running.single;
    if (attempt._secondsReceiving < _slowAfterSeconds) {
      return;
    }
    final double speed = attempt._received / attempt._secondsReceiving;
    final bool isLong =
        attempt._total <= 0 ||
        (attempt._total - attempt._received) / speed > _slowRemaining;
    if (speed < _slowBytesPerSecond && isLong) {
      _startSecond(attempt);
    }
  }

  bool _claim(RouteAttempt attempt) {
    if (_winner == attempt) {
      return true;
    }
    if (_isOver || attempt.cancelToken.isCancelled) {
      return false;
    }
    _winner = attempt;
    _cancelOthers(attempt);
    return true;
  }

  void _cancelOthers(RouteAttempt keep, {bool unansweredOnly = false}) {
    for (final RouteAttempt other in _running.toList()) {
      if (other != keep && !(unansweredOnly && other._hasAnswered)) {
        other.cancelToken.cancel();
      }
    }
  }
}
