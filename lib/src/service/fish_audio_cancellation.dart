import 'dart:async';
import 'dart:io';

/// A speech request was stopped or superseded by a newer one. Not an error to
/// show to the user.
class FishAudioCancelledException implements Exception {
  const FishAudioCancelledException();

  @override
  String toString() => 'FishAudioCancelledException';
}

/// Cancellation scope of one speech request and the HTTP clients it owns.
///
/// Requests without a token (LAN host synthesis for a peer) are never affected
/// by local UI cancellation.
class FishAudioCancelToken {
  final Completer<void> _cancelled = Completer<void>();
  final Set<HttpClient> _clients = <HttpClient>{};

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (isCancelled) {
      return;
    }
    _cancelled.complete();
    for (final HttpClient client in _clients) {
      client.close(force: true);
    }
    _clients.clear();
  }

  void throwIfCancelled() {
    if (isCancelled) {
      throw const FishAudioCancelledException();
    }
  }

  void attach(HttpClient client) {
    if (isCancelled) {
      client.close(force: true);
      throw const FishAudioCancelledException();
    }
    _clients.add(client);
  }

  void detach(HttpClient client) => _clients.remove(client);

  /// Completes like [operation], but throws [FishAudioCancelledException] as
  /// soon as the token is cancelled, even if [operation] cannot be aborted.
  Future<T> guard<T>(Future<T> operation) async {
    try {
      final T result = await Future.any(<Future<T>>[
        operation,
        _cancelled.future.then<T>(
          (_) => throw const FishAudioCancelledException(),
        ),
      ]);
      throwIfCancelled();
      return result;
    } on Object {
      throwIfCancelled();
      rethrow;
    }
  }
}
