import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;

import 'inference_safety.dart';
import 'inference_task.dart';

/// Outcome of comparing an accelerator against the CPU for one configuration.
enum InferenceProbeVerdict {
  accelerator,
  cpu,

  /// Keep the current policy.
  inconclusive,
}

enum InferenceProbeCause { faster, slower, incorrect, tooClose, failed }

/// A difference below this fraction is treated as noise.
const double inferenceProbeSpeedMargin = 0.1;

class InferenceProbeOutcome {
  const InferenceProbeOutcome({
    required this.verdict,
    required this.cause,
    required this.tolerance,
    this.cpuMs,
    this.acceleratorMs,
    this.baselineMs,
    this.outputError,
  });

  final InferenceProbeVerdict verdict;
  final InferenceProbeCause cause;
  final double tolerance;
  final double? cpuMs;
  final double? acceleratorMs;

  /// Current default when it is not the plain CPU provider (Android XNNPACK).
  final double? baselineMs;
  final double? outputError;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'verdict': verdict.name,
    'cause': cause.name,
    'tolerance': tolerance,
    if (cpuMs != null) 'cpuMs': cpuMs,
    if (acceleratorMs != null) 'acceleratorMs': acceleratorMs,
    if (baselineMs != null) 'baselineMs': baselineMs,
    if (outputError != null && outputError!.isFinite)
      'outputError': outputError,
  };

  factory InferenceProbeOutcome.fromJson(Map<dynamic, dynamic> json) {
    double? number(String key) => (json[key] as num?)?.toDouble();
    return InferenceProbeOutcome(
      verdict: InferenceProbeVerdict.values.firstWhere(
        (InferenceProbeVerdict value) => value.name == json['verdict'],
        orElse: () => InferenceProbeVerdict.inconclusive,
      ),
      cause: InferenceProbeCause.values.firstWhere(
        (InferenceProbeCause value) => value.name == json['cause'],
        orElse: () => InferenceProbeCause.failed,
      ),
      tolerance: number('tolerance') ?? 0,
      cpuMs: number('cpuMs'),
      acceleratorMs: number('acceleratorMs'),
      baselineMs: number('baselineMs'),
      outputError: number('outputError'),
    );
  }
}

/// A cached probe. The key carries the runtime, app, OS and model identity, so
/// any of them changing makes the next request probe again.
class InferenceProbeRecord {
  const InferenceProbeRecord({
    required this.key,
    required this.outcome,
    required this.timestamp,
  });

  final InferenceCanaryKey key;
  final InferenceProbeOutcome outcome;
  final String timestamp;

  Map<String, dynamic> toJson() => <String, dynamic>{
    'key': key.toJson(),
    'outcome': outcome.toJson(),
    'timestamp': timestamp,
  };

  factory InferenceProbeRecord.fromJson(Map<dynamic, dynamic> json) =>
      InferenceProbeRecord(
        key: InferenceCanaryKey.fromJson(json['key'] as Map),
        outcome: InferenceProbeOutcome.fromJson(json['outcome'] as Map),
        timestamp: json['timestamp']?.toString() ?? '',
      );
}

/// Mean per-element error, relative for values above 1 and absolute below, so
/// that probability maps, pixel values and box coordinates are comparable.
double inferenceOutputError(List<num> reference, List<num> actual) {
  if (reference.length != actual.length || reference.isEmpty) {
    return double.infinity;
  }
  double total = 0;
  for (int i = 0; i < reference.length; i++) {
    final double expected = reference[i].toDouble();
    final double value = actual[i].toDouble();
    if (!value.isFinite) {
      if (!expected.isFinite) {
        continue;
      }
      return double.infinity;
    }
    if (!expected.isFinite) {
      return double.infinity;
    }
    total += (value - expected).abs() / math.max(1, expected.abs());
  }
  return total / reference.length;
}

InferenceProbeOutcome decideInferenceProbe({
  required double cpuMs,
  required double acceleratorMs,
  required double outputError,
  required double tolerance,
  double? baselineMs,
}) {
  final double best = math.min(cpuMs, baselineMs ?? cpuMs);
  final (InferenceProbeVerdict, InferenceProbeCause) decision;
  if (!(outputError <= tolerance)) {
    decision = (InferenceProbeVerdict.cpu, InferenceProbeCause.incorrect);
  } else if (acceleratorMs <= best * (1 - inferenceProbeSpeedMargin)) {
    decision = (InferenceProbeVerdict.accelerator, InferenceProbeCause.faster);
  } else if (acceleratorMs >= best * (1 + inferenceProbeSpeedMargin)) {
    decision = (InferenceProbeVerdict.cpu, InferenceProbeCause.slower);
  } else {
    decision = (
      InferenceProbeVerdict.inconclusive,
      InferenceProbeCause.tooClose,
    );
  }
  return InferenceProbeOutcome(
    verdict: decision.$1,
    cause: decision.$2,
    tolerance: tolerance,
    cpuMs: cpuMs,
    acceleratorMs: acceleratorMs,
    baselineMs: baselineMs,
    outputError: outputError,
  );
}

/// One loaded model with its fixed input.
abstract interface class InferenceProbeSession {
  /// One native inference. This is the only timed call.
  Future<void> run();

  /// Every output of the last [run], flattened.
  Future<List<num>> readOutput();

  Future<void> close();
}

typedef InferenceProbeSessionFactory =
    Future<InferenceProbeSession> Function(
      List<ort.OrtProvider> providers,
      InferenceSessionSafetyConfig safetyConfig,
    );

typedef InferenceProbeConfiguration =
    ({List<ort.OrtProvider> providers, InferenceSessionSafetyConfig config});

/// A timed run longer than this is not repeated.
const Duration inferenceProbeSlowRun = Duration(seconds: 2);
const int inferenceProbeTimedRuns = 3;

/// Times the CPU, the optional current default and the accelerator. Session
/// creation and one warm-up run are excluded. [beforeAccelerator] persists the
/// crash marker before any accelerator code runs.
Future<InferenceProbeOutcome> measureInferenceProbe({
  required InferenceProbeSessionFactory createSession,
  required InferenceProbeConfiguration cpu,
  required InferenceProbeConfiguration accelerator,
  required double tolerance,
  required InferenceCancellationToken token,
  InferenceProbeConfiguration? baseline,
  Future<void> Function()? beforeAccelerator,
  Duration Function()? clock,
}) async {
  final Stopwatch stopwatch = Stopwatch()..start();
  final Duration Function() now = clock ?? () => stopwatch.elapsed;

  Future<({double ms, List<num> output})> time(
    InferenceProbeConfiguration configuration,
  ) async {
    token.throwIfCancelled();
    final InferenceProbeSession session = await createSession(
      configuration.providers,
      configuration.config,
    );
    try {
      token.throwIfCancelled();
      await session.run();
      final List<double> samples = <double>[];
      for (int i = 0; i < inferenceProbeTimedRuns; i++) {
        token.throwIfCancelled();
        final Duration started = now();
        await session.run();
        final Duration elapsed = now() - started;
        samples.add(elapsed.inMicroseconds / 1000);
        if (elapsed >= inferenceProbeSlowRun) {
          break;
        }
      }
      samples.sort();
      return (
        ms: samples[samples.length ~/ 2],
        output: await session.readOutput(),
      );
    } finally {
      await session.close();
    }
  }

  final ({double ms, List<num> output}) reference = await time(cpu);
  final ({double ms, List<num> output})? current =
      baseline == null ? null : await time(baseline);
  token.throwIfCancelled();
  await beforeAccelerator?.call();
  final ({double ms, List<num> output}) accelerated = await time(accelerator);
  token.throwIfCancelled();
  return decideInferenceProbe(
    cpuMs: reference.ms,
    baselineMs: current?.ms,
    acceleratorMs: accelerated.ms,
    outputError: inferenceOutputError(reference.output, accelerated.output),
    tolerance: tolerance,
  );
}

/// Thrown by a probe executor that cannot run now (battery saver, app in the
/// background). The request stays queued.
class InferenceProbeDeferred implements Exception {
  const InferenceProbeDeferred();
}

/// Runs queued probes one at a time, only after inference has been idle for
/// [idleDelay]. New inference cancels the running probe, which is retried.
class InferenceProbeScheduler {
  InferenceProbeScheduler({this.idleDelay = const Duration(seconds: 5)});

  final Duration idleDelay;

  final Map<
    String,
    Future<void> Function(InferenceCancellationToken token)
  >
  _pending = <String, Future<void> Function(InferenceCancellationToken)>{};
  final Set<String> _finished = <String>{};
  InferenceCancellationToken? _running;
  Timer? _timer;
  int _busy = 0;

  bool get hasPending => _pending.isNotEmpty;

  void request(
    String id,
    Future<void> Function(InferenceCancellationToken token) probe,
  ) {
    if (_finished.contains(id)) {
      return;
    }
    _pending[id] = probe;
    _arm();
  }

  void activityStarted() {
    _busy++;
    _interrupt();
  }

  void activityFinished() {
    _busy = math.max(0, _busy - 1);
    _arm();
  }

  /// Inference happened that has no start/finish pair.
  void touch() {
    _interrupt();
    _arm();
  }

  void reset() {
    _interrupt();
    _pending.clear();
    _finished.clear();
  }

  void _interrupt() {
    _timer?.cancel();
    _timer = null;
    _running?.cancel('inference requested');
  }

  void _arm() {
    if (_busy > 0 || _running != null || _pending.isEmpty) {
      return;
    }
    _timer?.cancel();
    _timer = Timer(idleDelay, _runNext);
  }

  Future<void> _runNext() async {
    _timer = null;
    if (_busy > 0 || _running != null || _pending.isEmpty) {
      return;
    }
    final String id = _pending.keys.first;
    final Future<void> Function(InferenceCancellationToken) probe =
        _pending[id]!;
    final InferenceCancellationToken token = InferenceCancellationToken();
    _running = token;
    bool deferred = false;
    try {
      await probe(token);
      if (!token.isCancelled) {
        _pending.remove(id);
        _finished.add(id);
      }
    } on InferenceProbeDeferred {
      deferred = true;
    } catch (_) {
      // Executors record their own failures; do not repeat a broken probe.
      if (!token.isCancelled) {
        _pending.remove(id);
        _finished.add(id);
      }
    } finally {
      _running = null;
    }
    // A deferred probe waits for the next request or inference.
    if (!deferred) {
      _arm();
    }
  }
}
