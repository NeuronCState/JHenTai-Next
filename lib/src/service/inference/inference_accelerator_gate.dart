import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;

import '../../setting/inference_setting.dart';
import 'inference_policy.dart';
import 'inference_probe.dart';
import 'inference_safety.dart';

/// Decides whether an accelerated attempt may start and keeps the persisted
/// crash markers consistent while runs in several domains overlap.
class InferenceAcceleratorGate {
  InferenceAcceleratorGate(this._setting);

  final InferenceSetting _setting;

  /// Keys that already ran (or were allowed to run) in this process.
  final Set<String> _attempted = <String>{};
  final List<_Flight> _flights = <_Flight>[];

  bool _isInFlight(String id) =>
      _flights.any((_Flight flight) => flight.key.stableId == id);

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
          !_isInFlight(key.stableId)) {
        return InferenceFallbackReason.crashed;
      }
    }
    return autoMode ? _probeReason(key, requiresProof) : null;
  }

  InferenceFallbackReason? _probeReason(
    InferenceCanaryKey key,
    bool requiresProof,
  ) {
    final InferenceProbeOutcome? outcome =
        _setting.probeFor(key)?.outcome;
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
  /// [InferenceAcceleratorBlockedException]. An interrupted run stays blocked
  /// until the key changes or the user resets it; a failed one is retried once
  /// per process.
  Future<void> start(
    InferenceCanaryKey key, {
    required List<ort.OrtProvider> providers,
    required bool autoMode,
    bool requiresProof = false,
  }) async {
    final InferenceCanaryRecord? record = _setting.canaryFor(key);
    if (!_isInFlight(key.stableId) &&
        InferenceProviderPolicy.blocksAccelerator(
          // A legacy record has no domain; compare it as the same identity.
          record?.key ?? key,
          record,
          _attempted,
        )) {
      throw InferenceAcceleratorBlockedException(record!.status.name);
    }
    final InferenceFallbackReason? probe =
        autoMode ? _probeReason(key, requiresProof) : null;
    if (probe != null) {
      throw InferenceAcceleratorBlockedException(probe.name);
    }
    _attempted.add(key.stableId);
    _flights.add(_Flight(key, providers, record));
    await _setting.saveCanaryStarted(key);
  }

  Future<InferenceCanaryKey?> succeeded(
    String domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    final _Flight? flight = _take(modelHash, providers, domain: domain);
    if (flight != null) {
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
      await _setting.saveCanaryFailed(flight.key, error);
    }
  }

  /// A cancelled run proves nothing: put the previous record back.
  Future<void> cancelled(
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    final _Flight? flight = _take(modelHash, providers);
    if (flight == null || _isInFlight(flight.key.stableId)) {
      return;
    }
    _attempted.remove(flight.key.stableId);
    await _setting.restoreCanary(flight.key, flight.previous);
  }

  /// Crash marker around the probe's accelerator phase. Returns the callback
  /// that removes it once the phase ended without killing the process.
  Future<Future<void> Function()> beginProbe(InferenceCanaryKey key) async {
    final InferenceCanaryRecord? previous = _setting.canaryFor(key);
    final _Flight flight = _Flight(key, const <ort.OrtProvider>[], previous);
    _flights.add(flight);
    await _setting.saveCanaryStarted(key);
    final InferenceCanaryRecord? marker = _setting.canaryFor(key);
    return () async {
      _flights.remove(flight);
      // A real run of the same key may have replaced the marker meanwhile.
      if (identical(_setting.canaryFor(key), marker)) {
        await _setting.restoreCanary(key, previous);
      }
    };
  }

  Future<void> reset({InferenceDomain? domain}) async {
    if (domain == null) {
      _attempted.clear();
    } else {
      // Ids are JSON; the domain field is the discriminator.
      _attempted.removeWhere(
        (String id) => id.contains('"domain":"${domain.name}"'),
      );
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
  _Flight(this.key, this.providers, this.previous);

  final InferenceCanaryKey key;
  final List<ort.OrtProvider> providers;
  final InferenceCanaryRecord? previous;
}
