import 'package:flutter/foundation.dart';

/// Tracks in-flight LAN remote super-resolution tasks keyed by
/// `(sessionKey, requestId)` so a client timeout or disconnect cancels host
/// GPU/CPU work immediately instead of running orphaned pages for minutes.
class RemoteSuperResolveTasks {
  final Map<String, Map<String, VoidCallback>> _bySession =
      <String, Map<String, VoidCallback>>{};

  int get activeCount {
    int total = 0;
    for (final Map<String, VoidCallback> tasks in _bySession.values) {
      total += tasks.length;
    }
    return total;
  }

  void register(String sessionKey, String requestId, VoidCallback cancel) {
    if (sessionKey.isEmpty || requestId.isEmpty) {
      return;
    }
    _bySession.putIfAbsent(
      sessionKey,
      () => <String, VoidCallback>{},
    )[requestId] = cancel;
  }

  bool cancel(String sessionKey, String requestId) {
    final Map<String, VoidCallback>? tasks = _bySession[sessionKey];
    if (tasks == null) {
      return false;
    }
    final VoidCallback? cancelFn = tasks.remove(requestId);
    if (tasks.isEmpty) {
      _bySession.remove(sessionKey);
    }
    if (cancelFn == null) {
      return false;
    }
    cancelFn();
    return true;
  }

  int cancelAllForSession(String sessionKey) {
    final Map<String, VoidCallback>? tasks = _bySession.remove(sessionKey);
    if (tasks == null || tasks.isEmpty) {
      return 0;
    }
    final List<VoidCallback> callbacks = tasks.values.toList(growable: false);
    for (final VoidCallback cancelFn in callbacks) {
      cancelFn();
    }
    return callbacks.length;
  }

  void remove(String sessionKey, String requestId) {
    final Map<String, VoidCallback>? tasks = _bySession[sessionKey];
    if (tasks == null) {
      return;
    }
    tasks.remove(requestId);
    if (tasks.isEmpty) {
      _bySession.remove(sessionKey);
    }
  }
}
