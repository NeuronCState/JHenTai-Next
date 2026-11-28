class ImageNetworkSample {
  const ImageNetworkSample({
    required this.origin,
    required this.elapsed,
    this.headersElapsed,
    this.statusCode,
    this.bytes = 0,
    this.retryAfter,
    this.succeeded = false,
  });

  final String origin;
  final Duration elapsed;
  final Duration? headersElapsed;
  final int? statusCode;
  final int bytes;
  final Duration? retryAfter;
  final bool succeeded;
}
