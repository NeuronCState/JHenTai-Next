import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/perf_monitor_service.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';

void main() {
  group('PerfMonitorService.evaluateFlutterFrame', () {
    test('classifies ui_build jank on 60Hz budget', () {
      final FlutterFrameEvaluation eval =
          PerfMonitorService.evaluateFlutterFrame(
        buildDuration: const Duration(milliseconds: 28),
        rasterDuration: const Duration(milliseconds: 4),
        vsyncOverhead: const Duration(milliseconds: 1),
        totalSpan: const Duration(milliseconds: 35),
        frameBudget: const Duration(microseconds: 16667),
      );
      expect(eval.isHitch, isTrue);
      expect(eval.isSevere, isTrue);
      expect(eval.droppedFrames, 1);
      expect(eval.cause, 'ui_build');
    });

    test('classifies raster_gpu jank on 60Hz budget', () {
      final FlutterFrameEvaluation eval =
          PerfMonitorService.evaluateFlutterFrame(
        buildDuration: const Duration(milliseconds: 3),
        rasterDuration: const Duration(milliseconds: 30),
        vsyncOverhead: const Duration(milliseconds: 1),
        totalSpan: const Duration(milliseconds: 36),
        frameBudget: const Duration(microseconds: 16667),
      );
      expect(eval.isHitch, isTrue);
      expect(eval.isSevere, isTrue);
      expect(eval.cause, 'raster_gpu');
    });

    test('classifies both ui_build and raster_gpu jank', () {
      final FlutterFrameEvaluation eval =
          PerfMonitorService.evaluateFlutterFrame(
        buildDuration: const Duration(milliseconds: 18),
        rasterDuration: const Duration(milliseconds: 20),
        vsyncOverhead: const Duration(milliseconds: 1),
        totalSpan: const Duration(milliseconds: 40),
        frameBudget: const Duration(microseconds: 16667),
      );
      expect(eval.isHitch, isTrue);
      expect(eval.isSevere, isTrue);
      expect(eval.cause, 'both');
    });

    test('classifies vsync_overhead on 120Hz budget', () {
      final FlutterFrameEvaluation eval =
          PerfMonitorService.evaluateFlutterFrame(
        buildDuration: const Duration(milliseconds: 2),
        rasterDuration: const Duration(milliseconds: 2),
        vsyncOverhead: const Duration(milliseconds: 12),
        totalSpan: const Duration(milliseconds: 17),
        frameBudget: const Duration(microseconds: 8333),
      );
      expect(eval.isHitch, isTrue);
      expect(eval.isSevere, isFalse);
      expect(eval.droppedFrames, 1);
      expect(eval.cause, 'vsync_overhead');
    });
  });

  test('NativeBridgeService.buildBootstrapState exposes logDirPath', () {
    final LogService previousLog = log;
    try {
      log = LogService()..logDirPath = '/tmp/jh-test-logs';
      final Map<String, dynamic> state =
          nativeBridgeService.buildBootstrapState();
      expect(state['logDirPath'], '/tmp/jh-test-logs');
    } finally {
      log = previousLog;
    }
  });
}
