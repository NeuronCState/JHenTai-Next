import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';

/// Playback of one synthesized speech file at a time.
abstract class FishAudioPlayback {
  /// Plays [file] and completes when playback finishes or [stop] is called.
  Future<void> play(File file, {required double speed, required double volume});

  /// Stops the current playback, if any.
  Future<void> stop();
}

/// Android, iOS, macOS, Windows and Linux playback through `audioplayers`.
///
/// No native player is created until the first [play], so stopping is a no-op
/// for callers that only synthesize (e.g. the SwiftUI reader, which plays the
/// file itself).
class AudioplayersFishAudioPlayback implements FishAudioPlayback {
  _PlaybackSession? _session;

  @override
  Future<void> play(
    File file, {
    required double speed,
    required double volume,
  }) async {
    await stop();
    final _PlaybackSession session = _PlaybackSession(AudioPlayer());
    _session = session;
    final AudioPlayer player = session.player;
    final StreamSubscription<void> completeSubscription = player
        .onPlayerComplete
        .listen((_) => session.finish());
    final StreamSubscription<Object?> errorSubscription = player.eventStream
        .listen((_) {}, onError: session.fail);
    try {
      if (!session.isDone) {
        await player.play(DeviceFileSource(file.path), volume: volume);
      }
      // stop() may have run while the native player was still preparing.
      if (!session.isDone && speed != 1.0) {
        await player.setPlaybackRate(speed);
      }
      await session.done;
    } finally {
      if (identical(_session, session)) {
        _session = null;
      }
      await completeSubscription.cancel();
      await errorSubscription.cancel();
      try {
        await player.dispose();
      } on Object {
        // The player may already be torn down.
      }
    }
  }

  @override
  Future<void> stop() async {
    final _PlaybackSession? session = _session;
    if (session == null) {
      return;
    }
    _session = null;
    session.finish();
    try {
      await session.player.stop();
    } on Object {
      // Already stopped or disposed.
    }
  }
}

class _PlaybackSession {
  _PlaybackSession(this.player) {
    // Errors can arrive before play() reaches `await done`.
    done.ignore();
  }

  final AudioPlayer player;
  final Completer<void> _completer = Completer<void>();

  Future<void> get done => _completer.future;

  bool get isDone => _completer.isCompleted;

  void finish() {
    if (!_completer.isCompleted) {
      _completer.complete();
    }
  }

  void fail(Object error, StackTrace stackTrace) {
    if (!_completer.isCompleted) {
      _completer.completeError(error, stackTrace);
    }
  }
}
