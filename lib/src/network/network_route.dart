import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

@immutable
class NetworkRoute {
  const NetworkRoute._(this.id);

  /// One exit of the built-in proxy core.
  NetworkRoute.lane(int index) : this._('lane-$index');

  /// Whatever the user configured: a proxy, or the system's settings.
  static const NetworkRoute configured = NetworkRoute._('configured');

  /// Straight to the server, with domain fronting for the E-Hentai hosts.
  static const NetworkRoute direct = NetworkRoute._('direct');

  final String id;

  @override
  bool operator ==(Object other) => other is NetworkRoute && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'NetworkRoute($id)';
}

/// Whether another route could help. A server that answered, whatever it said
/// (including rate limits), was reached and must not be asked again elsewhere.
bool isRouteFailure(DioException error) => switch (error.type) {
  DioExceptionType.connectionTimeout ||
  DioExceptionType.sendTimeout ||
  DioExceptionType.receiveTimeout ||
  DioExceptionType.connectionError => true,
  DioExceptionType.unknown => error.error is IOException,
  _ => false,
};

/// Decides which route each request takes, from how the routes did before.
/// Every image server behaves differently, so results are kept per origin and
/// a route's overall speed only stands in for origins it has not met.
class NetworkRouteSelector {
  NetworkRouteSelector({
    required this.routesFor,
    this.isReserve = _never,
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  static const int _maxOrigins = 256;
  static const Duration _originPause = Duration(minutes: 1);
  static const Duration _routePause = Duration(seconds: 30);
  static const int _routeFailureLimit = 3;

  /// The routes a request may take, the preferred one first. [split] is true
  /// for images, which may be spread over all of them.
  final List<NetworkRoute> Function(Uri uri, bool split) routesFor;

  /// Routes that tested too slow or broken: images only take them when no
  /// other route is left.
  final bool Function(NetworkRoute route) isReserve;
  final DateTime Function() _now;

  static bool _never(NetworkRoute _) => false;

  final Map<String, Map<NetworkRoute, _RouteHistory>> _origins =
      <String, Map<NetworkRoute, _RouteHistory>>{};
  final Map<NetworkRoute, _RouteHistory> _overall =
      <NetworkRoute, _RouteHistory>{};
  final Map<NetworkRoute, int> _running = <NetworkRoute, int>{};
  final Map<NetworkRoute, int> _lastPicked = <NetworkRoute, int>{};
  int _picks = 0;

  /// Without [split] the first working route is used, so an account keeps
  /// one address. With it, the route expected to finish first is.
  NetworkRoute pick(
    Uri uri, {
    required bool split,
    Set<NetworkRoute> exclude = const <NetworkRoute>{},
  }) {
    final List<NetworkRoute> routes = routesFor(uri, split);
    if (routes.length == 1) {
      return routes.single;
    }
    final Map<NetworkRoute, _RouteHistory>? history = _origins[uri.origin];
    List<NetworkRoute> open = <NetworkRoute>[
      for (final NetworkRoute route in routes)
        if (!exclude.contains(route) &&
            !_isPaused(history?[route]) &&
            !_isPaused(_overall[route]))
          route,
    ];
    if (open.isEmpty) {
      open = <NetworkRoute>[
        for (final NetworkRoute route in routes)
          if (!exclude.contains(route)) route,
      ];
    }
    if (open.isEmpty) {
      return routes.first;
    }
    if (!split) {
      return open.first;
    }
    if (!open.every(isReserve)) {
      open.removeWhere(isReserve);
    }

    double? speedOf(NetworkRoute route) =>
        history?[route]?.bytesPerSecond ?? _overall[route]?.bytesPerSecond;
    final double fastest = open.map((r) => speedOf(r) ?? 0).reduce(max);
    // Time until one more image is done; unknown routes count as fast ones.
    double cost(NetworkRoute route) {
      final double speed = speedOf(route) ?? fastest;
      return ((_running[route] ?? 0) + 1) / (speed > 0 ? speed : 1);
    }

    NetworkRoute best = open.first;
    for (final NetworkRoute route in open.skip(1)) {
      final int order = cost(route).compareTo(cost(best));
      if (order < 0 ||
          (order == 0 &&
              (_lastPicked[route] ?? 0) < (_lastPicked[best] ?? 0))) {
        best = route;
      }
    }
    _lastPicked[best] = ++_picks;
    return best;
  }

  /// Starts [route] with a speed measured elsewhere.
  void seed(NetworkRoute route, double bytesPerSecond) =>
      _overallOf(route).addSpeed(bytesPerSecond);

  /// Every [begin] needs exactly one [end].
  void begin(NetworkRoute route) => _running[route] = (_running[route] ?? 0) + 1;

  void end(NetworkRoute route) =>
      _running[route] = max(0, (_running[route] ?? 0) - 1);

  void succeeded(Uri uri, NetworkRoute route, {int? bytes, Duration? elapsed}) {
    final _RouteHistory overall =
        _overallOf(route)
          ..failures = 0
          ..pausedUntil = null;
    final _RouteHistory history = _historyOf(uri, route)..pausedUntil = null;
    if (bytes != null && elapsed != null && elapsed > Duration.zero) {
      final double speed =
          bytes * Duration.microsecondsPerSecond / elapsed.inMicroseconds;
      overall.addSpeed(speed);
      history.addSpeed(speed);
    }
  }

  /// Another route had to help out. It stays in use, only less often.
  void slower(Uri uri, NetworkRoute route) {
    for (final _RouteHistory history in <_RouteHistory>[
      _overallOf(route),
      _historyOf(uri, route),
    ]) {
      if (history.bytesPerSecond case final double speed) {
        history.bytesPerSecond = speed * 0.7;
      }
    }
  }

  void failed(Uri uri, NetworkRoute route) {
    _historyOf(uri, route)
      ..pausedUntil = _now().add(_originPause)
      ..bytesPerSecond = null;
    // Failing again and again on different servers: the route itself is down.
    final _RouteHistory overall = _overallOf(route);
    if (++overall.failures >= _routeFailureLimit) {
      overall
        ..pausedUntil = _now().add(_routePause)
        ..bytesPerSecond = null;
    }
  }

  void reset() {
    _origins.clear();
    _overall.clear();
    _lastPicked.clear();
  }

  bool _isPaused(_RouteHistory? history) =>
      history?.pausedUntil?.isAfter(_now()) ?? false;

  _RouteHistory _overallOf(NetworkRoute route) =>
      _overall[route] ??= _RouteHistory();

  _RouteHistory _historyOf(Uri uri, NetworkRoute route) {
    // Re-inserted so that the oldest origin is always first.
    final Map<NetworkRoute, _RouteHistory> routes =
        _origins.remove(uri.origin) ?? <NetworkRoute, _RouteHistory>{};
    _origins[uri.origin] = routes;
    if (_origins.length > _maxOrigins) {
      _origins.remove(_origins.keys.first);
    }
    return routes[route] ??= _RouteHistory();
  }
}

class _RouteHistory {
  DateTime? pausedUntil;
  double? bytesPerSecond;
  int failures = 0;

  void addSpeed(double speed) {
    final double? previous = bytesPerSecond;
    bytesPerSecond = previous == null ? speed : previous * 0.7 + speed * 0.3;
  }
}

/// Runs [send] on the picked route and moves on to other routes while they
/// fail, up to three in total.
Future<T> sendWithRouteFallback<T>({
  required NetworkRouteSelector selector,
  required Uri uri,
  required bool split,
  required Future<T> Function(NetworkRoute route, bool canFallBack) send,
  void Function()? onSwitch,
}) async {
  final int attempts = min(3, selector.routesFor(uri, split).length);
  final Set<NetworkRoute> tried = <NetworkRoute>{};
  while (true) {
    final NetworkRoute route = selector.pick(uri, split: split, exclude: tried);
    tried.add(route);
    final bool canFallBack = tried.length < attempts;
    selector.begin(route);
    try {
      return await send(route, canFallBack);
    } on DioException catch (error) {
      if (!isRouteFailure(error)) {
        rethrow;
      }
      selector.failed(uri, route);
      if (!canFallBack) {
        rethrow;
      }
    } finally {
      selector.end(route);
    }
    onSwitch?.call();
  }
}
