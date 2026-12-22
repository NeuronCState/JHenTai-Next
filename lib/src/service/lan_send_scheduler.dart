import 'dart:async';

import 'lan_device_trust_service.dart' show LanScheduledTask, LanTimerScheduler;
import 'lan_protocol_v2.dart';

/// The message was removed from the queue before any of it was encrypted.
class LanSendCancelled implements Exception {
  const LanSendCancelled();

  @override
  String toString() => 'LAN send cancelled';
}

class _OutboundMessage {
  final List<LanPendingRecord> records;
  final bool bulk;
  final int priority;
  final String? tag;
  final Completer<void> completer = Completer<void>();
  int next = 0;

  _OutboundMessage(this.records, this.bulk, this.priority, this.tag);
}

/// The single writer of one secure LAN socket.
///
/// Records are encrypted only when they are dequeued, so the AEAD sequence
/// order always equals the wire order. Control messages are single records and
/// go ahead of bulk data between any two bulk records. Only one bulk message is
/// in progress at a time, so the receiver's fragment assembly stays valid.
class LanSendScheduler {
  static const Duration stallTimeout = Duration(seconds: 30);

  final LanSecureSession session;
  final void Function(Object wireFrame) _write;
  final void Function(Object error) _onFatal;
  final LanTimerScheduler _timerScheduler;

  /// Set only when the peer acknowledges records (`flowAckV1`).
  final bool flowControl;
  final int windowBytes;

  final List<_OutboundMessage> _control = <_OutboundMessage>[];
  final List<_OutboundMessage> _bulk = <_OutboundMessage>[];
  final List<({int sequence, int bytes})> _inFlight =
      <({int sequence, int bytes})>[];
  int _inFlightBytes = 0;
  int _maxInFlightBytes = 0;
  bool _pumping = false;
  Object? _closedError;
  LanScheduledTask? _stallTimer;

  LanSendScheduler({
    required this.session,
    required void Function(Object wireFrame) write,
    required void Function(Object error) onFatal,
    required LanTimerScheduler timerScheduler,
    this.flowControl = false,
    this.windowBytes = LanProtocolV2.flowWindowBytes,
  }) : _write = write,
       _onFatal = onFatal,
       _timerScheduler = timerScheduler;

  int get inFlightBytes => _inFlightBytes;
  int get maxObservedInFlightBytes => _maxInFlightBytes;
  bool get isClosed => _closedError != null;

  /// Completes once the last record of the message was handed to the socket.
  Future<void> enqueue(
    List<LanPendingRecord> records, {
    required bool bulk,
    int priority = 1,
    String? tag,
  }) {
    if (_closedError != null) {
      return Future<void>.error(_closedError!);
    }
    final _OutboundMessage message = _OutboundMessage(
      records,
      bulk,
      priority,
      tag,
    );
    if (bulk) {
      int index = _bulk.length;
      while (index > 0 &&
          _bulk[index - 1].next == 0 &&
          _bulk[index - 1].priority < priority) {
        index--;
      }
      _bulk.insert(index, message);
    } else {
      _control.add(message);
    }
    unawaited(_pump());
    return message.completer.future;
  }

  bool hasQueued(String tag) =>
      _bulk.any((_OutboundMessage message) => message.tag == tag);

  /// Drops queued messages of [tag] that have not started. A message that is
  /// partly on the wire has to finish. Returns whether anything was dropped.
  bool removeUnstarted(String tag) {
    bool removed = false;
    for (final List<_OutboundMessage> queue in <List<_OutboundMessage>>[
      _control,
      _bulk,
    ]) {
      final List<_OutboundMessage> doomed =
          queue
              .where(
                (_OutboundMessage message) =>
                    message.tag == tag && message.next == 0,
              )
              .toList();
      for (final _OutboundMessage message in doomed) {
        queue.remove(message);
        message.completer.completeError(const LanSendCancelled());
        removed = true;
      }
    }
    return removed;
  }

  /// The peer received every record up to and including [sequence].
  void acknowledge(int sequence) {
    int count = 0;
    while (count < _inFlight.length && _inFlight[count].sequence <= sequence) {
      _inFlightBytes -= _inFlight[count].bytes;
      count++;
    }
    if (count == 0) {
      return;
    }
    _inFlight.removeRange(0, count);
    _stallTimer?.cancel();
    _stallTimer = null;
    unawaited(_pump());
  }

  void close([Object? error]) {
    if (_closedError != null) {
      return;
    }
    final Object reason = error ?? StateError('LAN socket closed');
    _closedError = reason;
    _stallTimer?.cancel();
    _stallTimer = null;
    final List<_OutboundMessage> doomed = <_OutboundMessage>[
      ..._control,
      ..._bulk,
    ];
    _control.clear();
    _bulk.clear();
    _inFlight.clear();
    _inFlightBytes = 0;
    for (final _OutboundMessage message in doomed) {
      message.completer.completeError(reason);
    }
  }

  Future<void> _pump() async {
    if (_pumping) {
      return;
    }
    _pumping = true;
    try {
      while (_closedError == null) {
        final List<_OutboundMessage> queue;
        if (_control.isNotEmpty) {
          queue = _control;
        } else if (_bulk.isEmpty) {
          break;
        } else if (flowControl && _inFlightBytes >= windowBytes) {
          // Resumed by acknowledge() or by a new control message.
          _stallTimer ??= _timerScheduler.schedule(stallTimeout, () {
            _stallTimer = null;
            const LanProtocolException error = LanProtocolException(
              'LAN peer stopped acknowledging data',
            );
            close(error);
            _onFatal(error);
          });
          break;
        } else {
          queue = _bulk;
        }
        final _OutboundMessage message = queue.first;
        final LanPendingRecord record = message.records[message.next];
        message.next++;
        final Object wireFrame = await record.seal();
        if (_closedError != null) {
          break;
        }
        _write(wireFrame);
        if (flowControl && message.bulk) {
          _inFlight.add((
            sequence: session.nextSendSequence - 1,
            bytes: record.plainBytes,
          ));
          _inFlightBytes += record.plainBytes;
          if (_inFlightBytes > _maxInFlightBytes) {
            _maxInFlightBytes = _inFlightBytes;
          }
        }
        if (message.next == message.records.length) {
          queue.remove(message);
          message.completer.complete();
        }
        if (message.bulk) {
          // Let socket events (acknowledgements, new control messages) in.
          await Future<void>.delayed(Duration.zero);
        }
      }
    } on Object catch (error) {
      // A sequence may already be consumed, so the stream cannot continue.
      close(error);
      _onFatal(error);
    } finally {
      _pumping = false;
    }
  }
}
