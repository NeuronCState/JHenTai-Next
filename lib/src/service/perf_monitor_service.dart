import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/scheduler.dart';
import 'package:get/get.dart';

import 'jh_service.dart';
import 'log.dart';
import 'path_service.dart';
import 'reader_performance_governor.dart';

PerfMonitorService perfMonitorService = PerfMonitorService();

/// Pure classification result for a single Flutter `FrameTiming` sample.
class FlutterFrameEvaluation {
  const FlutterFrameEvaluation({
    required this.buildMs,
    required this.rasterMs,
    required this.vsyncMs,
    required this.totalMs,
    required this.budgetMs,
    required this.droppedFrames,
    required this.isHitch,
    required this.isSevere,
    required this.cause,
  });

  final double buildMs;
  final double rasterMs;
  final double vsyncMs;
  final double totalMs;
  final double budgetMs;
  final int droppedFrames;
  final bool isHitch;
  final bool isSevere;

  /// One of: `ui_build`, `raster_gpu`, `both`, `vsync_overhead`.
  final String cause;
}

/// Logs Flutter frame timings (`buildDuration` / `rasterDuration` /
/// `vsyncOverhead`) and Dart UI isolate event-loop stalls into
/// `*_flutter_perf.log` via [log.perf].
class PerfMonitorService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  static const Duration _watchdogInterval = Duration(milliseconds: 250);
  static const int _isolateLagThresholdMs = 200;
  static const int _frameLogThrottleMs = 250;
  static const int _windowSummaryIntervalMs = 5000;

  @override
  List<JHLifeCircleBean> get initDependencies => [pathService, log];

  late final TimingsCallback _timingsCallback = _onFrameTimings;
  Timer? _watchdogTimer;
  Stopwatch? _watchdogStopwatch;
  bool _started = false;

  int _lastFrameLogAtMs = 0;
  int _windowStartedAtMs = 0;
  int _windowFrames = 0;
  int _windowHitches = 0;
  int _windowDropped = 0;
  double _windowMaxTotalMs = 0;
  double _windowMaxBuildMs = 0;
  double _windowMaxRasterMs = 0;
  int _windowUiBuildHitches = 0;
  int _windowRasterHitches = 0;
  final Stopwatch _clock = Stopwatch();

  /// Evaluates a Flutter frame sample and attributes jank to UI build,
  /// raster/GPU, both, or vsync overhead.
  static FlutterFrameEvaluation evaluateFlutterFrame({
    required Duration buildDuration,
    required Duration rasterDuration,
    required Duration vsyncOverhead,
    required Duration totalSpan,
    required Duration frameBudget,
  }) {
    final double budgetMs = math.max(
      4.0,
      math.min(50.0, frameBudget.inMicroseconds / 1000.0),
    );
    final double buildMs = math.max(0.0, buildDuration.inMicroseconds / 1000.0);
    final double rasterMs = math.max(0.0, rasterDuration.inMicroseconds / 1000.0);
    final double vsyncMs = math.max(0.0, vsyncOverhead.inMicroseconds / 1000.0);
    final double totalMs = math.max(0.0, totalSpan.inMicroseconds / 1000.0);

    final int droppedFrames = math.max(0, (totalMs / budgetMs).round() - 1);
    final bool isHitch = droppedFrames >= 1 || totalMs > budgetMs * 1.25;
    final bool isSevere =
        droppedFrames >= 2 || totalMs >= math.max(budgetMs * 2.0, 32.0);

    final bool uiSlow = buildMs >= budgetMs * 0.7;
    final bool rasterSlow = rasterMs >= budgetMs * 0.7;
    final String cause;
    if (uiSlow && rasterSlow) {
      cause = 'both';
    } else if (uiSlow) {
      cause = 'ui_build';
    } else if (rasterSlow) {
      cause = 'raster_gpu';
    } else if (vsyncMs >= budgetMs * 0.5) {
      cause = 'vsync_overhead';
    } else if (buildMs >= rasterMs) {
      cause = 'ui_build';
    } else {
      cause = 'raster_gpu';
    }

    return FlutterFrameEvaluation(
      buildMs: buildMs,
      rasterMs: rasterMs,
      vsyncMs: vsyncMs,
      totalMs: totalMs,
      budgetMs: budgetMs,
      droppedFrames: droppedFrames,
      isHitch: isHitch,
      isSevere: isSevere,
      cause: cause,
    );
  }

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {
    start();
  }

  void start() {
    if (_started) {
      return;
    }
    _started = true;
    _clock.start();
    _windowStartedAtMs = _clock.elapsedMilliseconds;

    SchedulerBinding.instance.addTimingsCallback(_timingsCallback);
    _startWatchdog();
  }

  void dispose() {
    if (!_started) {
      return;
    }
    _started = false;
    SchedulerBinding.instance.removeTimingsCallback(_timingsCallback);
    _watchdogTimer?.cancel();
    _watchdogTimer = null;
    _watchdogStopwatch?.stop();
    _watchdogStopwatch = null;
    _clock.stop();
  }

  void _startWatchdog() {
    _watchdogTimer?.cancel();
    final Stopwatch sw = Stopwatch()..start();
    _watchdogStopwatch = sw;
    _watchdogTimer = Timer.periodic(_watchdogInterval, (_) {
      final int elapsedMs = sw.elapsedMilliseconds;
      sw.reset();
      final int lagMs = elapsedMs - _watchdogInterval.inMilliseconds;
      if (lagMs >= _isolateLagThresholdMs) {
        final String route = _safeCurrentRoute();
        _safeLogPerf('DART_ISOLATE_LAG lagMs=$lagMs route=$route');
      }
    });
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    final Duration budget = _resolveFrameBudget();
    final int nowMs = _clock.elapsedMilliseconds;
    final String route = _safeCurrentRoute();

    for (final FrameTiming timing in timings) {
      final FlutterFrameEvaluation eval = evaluateFlutterFrame(
        buildDuration: timing.buildDuration,
        rasterDuration: timing.rasterDuration,
        vsyncOverhead: timing.vsyncOverhead,
        totalSpan: timing.totalSpan,
        frameBudget: budget,
      );

      _windowFrames++;
      if (eval.isHitch) {
        _windowHitches++;
        _windowDropped += eval.droppedFrames;
        if (eval.totalMs > _windowMaxTotalMs) {
          _windowMaxTotalMs = eval.totalMs;
        }
        if (eval.buildMs > _windowMaxBuildMs) {
          _windowMaxBuildMs = eval.buildMs;
        }
        if (eval.rasterMs > _windowMaxRasterMs) {
          _windowMaxRasterMs = eval.rasterMs;
        }
        if (eval.cause == 'ui_build' || eval.cause == 'both') {
          _windowUiBuildHitches++;
        }
        if (eval.cause == 'raster_gpu' || eval.cause == 'both') {
          _windowRasterHitches++;
        }
      }

      if (eval.isSevere && nowMs - _lastFrameLogAtMs >= _frameLogThrottleMs) {
        _lastFrameLogAtMs = nowMs;
        _safeLogPerf(
          'FRAME_HITCH buildMs=${eval.buildMs.toStringAsFixed(1)} '
          'rasterMs=${eval.rasterMs.toStringAsFixed(1)} '
          'vsyncMs=${eval.vsyncMs.toStringAsFixed(1)} '
          'totalMs=${eval.totalMs.toStringAsFixed(1)} '
          'budgetMs=${eval.budgetMs.toStringAsFixed(1)} '
          'dropped=${eval.droppedFrames} '
          'cause=${eval.cause} '
          'route=$route',
        );
      }
    }

    if (nowMs - _windowStartedAtMs >= _windowSummaryIntervalMs) {
      if (_windowHitches > 0) {
        _safeLogPerf(
          'FRAME_WINDOW frames=$_windowFrames '
          'hitches=$_windowHitches '
          'dropped=$_windowDropped '
          'maxTotalMs=${_windowMaxTotalMs.toStringAsFixed(1)} '
          'maxBuildMs=${_windowMaxBuildMs.toStringAsFixed(1)} '
          'maxRasterMs=${_windowMaxRasterMs.toStringAsFixed(1)} '
          'uiBuildHitches=$_windowUiBuildHitches '
          'rasterHitches=$_windowRasterHitches '
          'route=$route',
        );
      }
      _windowStartedAtMs = nowMs;
      _windowFrames = 0;
      _windowHitches = 0;
      _windowDropped = 0;
      _windowMaxTotalMs = 0;
      _windowMaxBuildMs = 0;
      _windowMaxRasterMs = 0;
      _windowUiBuildHitches = 0;
      _windowRasterHitches = 0;
    }
  }

  Duration _resolveFrameBudget() {
    try {
      final dispatcher = SchedulerBinding.instance.platformDispatcher;
      double refreshRate = 60;
      if (dispatcher.views.isNotEmpty) {
        refreshRate = dispatcher.views.first.display.refreshRate;
      } else if (dispatcher.displays.isNotEmpty) {
        refreshRate = dispatcher.displays.first.refreshRate;
      }
      return ReaderPerformanceGovernor.frameBudgetForRefreshRate(refreshRate);
    } on Object {
      return ReaderPerformanceGovernor.frameBudgetForRefreshRate(60);
    }
  }

  String _safeCurrentRoute() {
    try {
      final String route = Get.currentRoute;
      return route.isEmpty ? '/' : route;
    } on Object {
      return '/';
    }
  }

  void _safeLogPerf(String msg) {
    try {
      unawaited(log.perf(msg));
    } on Object {
      // Ignore if LogService is not initialized (e.g. unit tests).
    }
  }
}
