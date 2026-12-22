import 'package:flutter/foundation.dart';

/// Tracks in-flight LAN remote super-resolution tasks keyed by
/// `(deviceId, requestId)` so a client timeout or disconnect cancels host
/// GPU/CPU work immediately instead of running orphaned pages for minutes.
class RemoteSuperResolveTasks {
  final Map<String, Map<String, VoidCallback>> _byDevice =
      <String, Map<String, VoidCallback>>{};

  int get activeCount {
    int total = 0;
    for (final Map<String, VoidCallback> tasks in _byDevice.values) {
      total += tasks.length;
    }
    return total;
  }

  void register(String deviceId, String requestId, VoidCallback cancel) {
    if (deviceId.isEmpty || requestId.isEmpty) {
      return;
    }
    _byDevice.putIfAbsent(
      deviceId,
      () => <String, VoidCallback>{},
    )[requestId] = cancel;
  }

  bool cancel(String deviceId, String requestId) {
    final Map<String, VoidCallback>? tasks = _byDevice[deviceId];
    if (tasks == null) {
      return false;
    }
    final VoidCallback? cancelFn = tasks.remove(requestId);
    if (tasks.isEmpty) {
      _byDevice.remove(deviceId);
    }
    if (cancelFn == null) {
      return false;
    }
    cancelFn();
    return true;
  }

  int cancelAllForDevice(String deviceId) {
    final Map<String, VoidCallback>? tasks = _byDevice.remove(deviceId);
    if (tasks == null || tasks.isEmpty) {
      return 0;
    }
    final List<VoidCallback> callbacks = tasks.values.toList(growable: false);
    for (final VoidCallback cancelFn in callbacks) {
      cancelFn();
    }
    return callbacks.length;
  }

  void remove(String deviceId, String requestId) {
    final Map<String, VoidCallback>? tasks = _byDevice[deviceId];
    if (tasks == null) {
      return;
    }
    tasks.remove(requestId);
    if (tasks.isEmpty) {
      _byDevice.remove(deviceId);
    }
  }
}
