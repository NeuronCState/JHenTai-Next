import 'dart:io';

/// The connection chosen for one image attempt.
class ImageRoute {
  const ImageRoute({required this.client, required this.onFinished});

  /// Null for the shared client.
  final HttpClient? client;

  /// Called exactly once per attempt. The result is null when it says nothing
  /// about the route: cancelled, or answered with an error status.
  final void Function(bool? succeeded, int bytes, Duration elapsed) onFinished;
}
