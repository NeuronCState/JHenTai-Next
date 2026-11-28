/// Transport failure retained for callers that need to refresh a signed image
/// URL or respect an origin's cooldown rather than blindly retrying that URL.
class ExtendedImageNetworkException implements Exception {
  const ExtendedImageNetworkException({
    required this.url,
    this.statusCode,
    this.retryAfter,
    this.cause,
  });

  final String url;
  final int? statusCode;
  final Duration? retryAfter;
  final Object? cause;

  bool get requiresUrlRefresh =>
      statusCode == 403 || statusCode == 404 || statusCode == 410;

  bool get isTransient =>
      statusCode == null ||
      statusCode == 408 ||
      statusCode == 429 ||
      statusCode == 500 ||
      statusCode == 502 ||
      statusCode == 503 ||
      statusCode == 504;

  @override
  String toString() => 'Image request failed'
      '${statusCode == null ? '' : ' (HTTP $statusCode)'}'
      '${cause == null ? '' : ': $cause'}';
}
