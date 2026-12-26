import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;

import '../../setting/inference_setting.dart';
import 'inference_policy.dart';
import 'inference_probe.dart';
import 'inference_safety.dart';

/// Decides whether an accelerated attempt may start and keeps the persisted
/// crash markers consistent while runs in several domains overlap.
///
/// A marker left by an earlier process is not proof of a crash: the OS may have
/// killed the app. After one such interruption the first request of a launch
/// runs on the CPU and the next gets one more guarded attempt; a second
/// interruption without a success in between blocks the key.
class InferenceAcceleratorGate {
  InferenceAcceleratorGate(this._setting);

  final InferenceSetting _setting;

  /// Failed keys that already used their retry in this process.
  final Set<String> _attempted = <String>{};

  /// Interrupted keys whose first request of this launch went to the CPU.
  final Set<String> _deferred = <String>{};
  final List<_Flight> _flights = <_Flight>[];
  final List<_Flight> _probeFlights = <_Flight>[];
  bool _exiting = false;

  _Flight? _flightOf(String id) =>
      _flights.where((_Flight f) => f.key.stableId == id).firstOrNull;

  /// Interruptions of a marker that no run of this process owns.
  static int _interrupted(InferenceCanaryRecord record) =>
      record.status == InferenceCanaryStatus.running
          ? record.interruptions + 1
          : record.interruptions;

  /// Read-only view of what [start] would decide, for the settings page.
  InferenceFallbackReason? blockReason(
    InferenceCanaryKey key, {
    required bool autoMode,
    bool requiresProof = false,
  }) {
    final InferenceCanaryRecord? record = _setting.canaryFor(key);
    if (record != null) {
      if (record.status == InferenceCanaryStatus.failed) {
        return InferenceFallbackReason.failed;
      }
      if (record.status == InferenceCanaryStatus.running &&
          _flightOf(key.stableId) == null &&
          (_interrupted(record) >= InferenceCanaryRecord.maxInterruptions ||
              !_deferred.contains(key.stableId))) {
        return InferenceFallbackReason.crashed;
      }
    }
    return autoMode ? _probeReason(key, requiresProof) : null;
  }

  InferenceFallbackReason? _probeReason(
    InferenceCanaryKey key,
    bool requiresProof,
  ) {
    final InferenceProbeOutcome? outcome = _setting.probeFor(key)?.outcome;
    if (outcome?.verdict == InferenceProbeVerdict.cpu) {
      return outcome!.cause == InferenceProbeCause.incorrect
          ? InferenceFallbackReason.probeIncorrect
          : InferenceFallbackReason.probeSlower;
    }
    if (requiresProof &&
        outcome?.verdict != InferenceProbeVerdict.accelerator) {
      return InferenceFallbackReason.probeUnproven;
    }
    return null;
  }

  /// Persists the crash marker for [key], or throws
  /// [InferenceAcceleratorBlockedException]. A failed key is retried once per
  /// process.
  Future<void> start(
    InferenceCanaryKey key, {
    required List<ort.OrtProvider> providers,
    required bool autoMode,
    bool requiresProof = false,
  }) async {
    if (_exiting) {
      throw const InferenceAcceleratorBlockedException('exiting');
    }
    final String id = key.stableId;
    final _Flight? overlapping = _flightOf(id);
    final InferenceCanaryRecord? record = _setting.canaryFor(key);
    if (overlapping == null && record != null) {
      if (record.status == InferenceCanaryStatus.failed &&
          InferenceProviderPolicy.blocksAccelerator(
            // A legacy record has no domain; compare it as the same identity.
            record.key,
            record,
            _attempted,
          )) {
        throw const InferenceAcceleratorBlockedException('failed');
      }
      if (record.status == InferenceCanaryStatus.running &&
          (_interrupted(record) >= InferenceCanaryRecord.maxInterruptions ||
              _deferred.add(id))) {
        throw InferenceAcceleratorBlockedException(
          InferenceFallbackReason.crashed.name,
        );
      }
    }
    final InferenceFallbackReason? probe =
        autoMode ? _probeReason(key, requiresProof) : null;
    if (probe != null) {
      throw InferenceAcceleratorBlockedException(probe.name);
    }
    _attempted.add(id);
    final _Flight flight = _Flight(
      key,
      providers,
      overlapping == null ? record : overlapping.previous,
      overlapping?.interruptions ??
          (record == null ? 0 : _interrupted(record)),
    );
    _flights.add(flight);
    await _setting.saveCanaryStarted(key, interruptions: flight.interruptions);
  }

  Future<InferenceCanaryKey?> succeeded(
    String domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    final _Flight? flight = _take(modelHash, providers, domain: domain);
    if (flight != null) {
      _deferred.remove(flight.key.stableId);
      await _setting.saveCanarySucceeded(flight.key);
    }
    return flight?.key;
  }

  Future<void> failed(
    String domain,
    String modelHash,
    List<ort.OrtProvider> providers,
    Object error,
  ) async {
    final _Flight? flight = _take(modelHash, providers, domain: domain);
    if (flight != null) {
      await _setting.saveCanaryFailed(
        flight.key,
        error,
        interruptions: flight.interruptions,
      );
    }
  }

  /// A cancelled run proves nothing: put the previous record back.
  Future<void> cancelled(
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    final _Flight? flight = _take(modelHash, providers);
    if (flight == null || _flightOf(flight.key.stableId) != null) {
      return;
    }
    _attempted.remove(flight.key.stableId);
    await _setting.restoreCanary(flight.key, flight.previous);
  }

  /// The app is closing in an orderly way: runs in flight are not crashes.
  /// Call [resumeAfterExit] if it stays alive after all.
  Future<void> releaseForExit() async {
    _exiting = true;
    await Future.wait(<Future<void>>[
      for (final _Flight flight in _flights)
        _setting.restoreCanary(flight.key, flight.previous),
      for (final _Flight flight in _probeFlights)
        _setting.setProbeMarker(flight.key, flight.previous),
    ]);
  }

  Future<void> resumeAfterExit() async {
    if (!_exiting) {
      return;
    }
    _exiting = false;
    await Future.wait(<Future<void>>[
      for (final _Flight flight in _flights)
        _setting.saveCanaryStarted(
          flight.key,
          interruptions: flight.interruptions,
        ),
      for (final _Flight flight in _probeFlights)
        _setting.setProbeMarker(flight.key, flight.marker),
    ]);
  }

  /// Whether probing [key] killed the process too often to try again.
  bool probeExhausted(InferenceCanaryKey key) {
    final InferenceCanaryRecord? marker = _setting.probeMarkers[key.stableId];
    return marker != null &&
        !_probeFlights.any((_Flight f) => f.key == key) &&
        _interrupted(marker) >= InferenceCanaryRecord.maxInterruptions;
  }

  /// Crash marker around the probe's accelerator phase, or null when the probe
  /// must not run. Call the result once the phase ended without killing the
  /// process, with whether the probe completed. Probe markers never block real
  /// runs.
  Future<Future<void> Function({required bool completed})?> beginProbe(
    InferenceCanaryKey key,
  ) async {
    if (_exiting || probeExhausted(key)) {
      return null;
    }
    final InferenceCanaryRecord? previous =
        _setting.probeMarkers[key.stableId];
    final int interruptions = previous == null ? 0 : _interrupted(previous);
    final _Flight flight = _Flight(
      key,
      const <ort.OrtProvider>[],
      previous,
      interruptions,
    );
    flight.marker = InferenceCanaryRecord(
      status: InferenceCanaryStatus.running,
      key: key,
      interruptions: interruptions,
    );
    _probeFlights.add(flight);
    await _setting.setProbeMarker(key, flight.marker);
    return ({required bool completed}) async {
      _probeFlights.remove(flight);
      await _setting.setProbeMarker(key, completed ? null : previous);
    };
  }

  Future<void> reset({InferenceDomain? domain}) async {
    if (domain == null) {
      _attempted.clear();
      _deferred.clear();
    } else {
      // Ids are JSON; the domain field is the discriminator.
      bool matches(String id) => id.contains('"domain":"${domain.name}"');
      _attempted.removeWhere(matches);
      _deferred.removeWhere(matches);
    }
    await _setting.clearRecords(domain: domain);
  }

  _Flight? _take(
    String modelHash,
    List<ort.OrtProvider> providers, {
    String? domain,
  }) {
    for (int i = 0; i < _flights.length; i++) {
      final _Flight flight = _flights[i];
      if (flight.key.modelHash == modelHash &&
          (domain == null || flight.key.domain == domain) &&
          _sameProviders(flight.providers, providers)) {
        return _flights.removeAt(i);
      }
    }
    return null;
  }

  static bool _sameProviders(
    List<ort.OrtProvider> a,
    List<ort.OrtProvider> b,
  ) =>
      a.length == b.length &&
      Iterable<int>.generate(a.length).every((int i) => a[i] == b[i]);
}

class _Flight {
  _Flight(this.key, this.providers, this.previous, this.interruptions);

  final InferenceCanaryKey key;
  final List<ort.OrtProvider> providers;
  final InferenceCanaryRecord? previous;
  final int interruptions;

  /// Probe flights only.
  InferenceCanaryRecord? marker;
}
