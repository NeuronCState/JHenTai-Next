import 'dart:collection';

/// Average transfer rate over the last few seconds.
class LanTransferRate {
  LanTransferRate({int Function()? nowMs}) : _nowMs = nowMs ?? _monotonicMs;

  static const int windowMs = 3000;

  /// Keepalives and acknowledgements alone must read as idle.
  static const int idleBytesPerSecond = 1024;

  static final Stopwatch _clock = Stopwatch()..start();
  static int _monotonicMs() => _clock.elapsedMilliseconds;

  final int Function() _nowMs;
  final Queue<({int atMs, int bytes})> _samples =
      Queue<({int atMs, int bytes})>();
  int _windowBytes = 0;

  void add(int bytes) {
    final int now = _nowMs();
    _dropExpired(now);
    _windowBytes += bytes;
    // One sample per 100 ms bounds the queue during fast transfers.
    if (_samples.isNotEmpty && now - _samples.last.atMs < 100) {
      final ({int atMs, int bytes}) last = _samples.removeLast();
      _samples.add((atMs: last.atMs, bytes: last.bytes + bytes));
    } else {
      _samples.add((atMs: now, bytes: bytes));
    }
  }

  int get bytesPerSecond {
    final int now = _nowMs();
    _dropExpired(now);
    if (_samples.isEmpty) {
      return 0;
    }
    final int spanMs = (now - _samples.first.atMs).clamp(1000, windowMs);
    final int rate = _windowBytes * 1000 ~/ spanMs;
    return rate < idleBytesPerSecond ? 0 : rate;
  }

  void _dropExpired(int now) {
    while (_samples.isNotEmpty && now - _samples.first.atMs >= windowMs) {
      _windowBytes -= _samples.removeFirst().bytes;
    }
  }
}
