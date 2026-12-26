import 'dart:io';

import 'download_engine.dart';
import 'download_job.dart';

typedef DownloadHttpClientFactory = HttpClient Function(DownloadProxy proxy);

HttpClient createDownloadHttpClient(DownloadProxy proxy) {
  final HttpClient client = HttpClient()..autoUncompress = false;
  switch (proxy.kind) {
    case DownloadProxyKind.direct:
      client.findProxy = (Uri _) => 'DIRECT';
    case DownloadProxyKind.http:
      final String credentials =
          proxy.hasCredentials
              ? '${proxy.username ?? ''}:${proxy.password ?? ''}@'
              : '';
      client.findProxy = (Uri _) => 'PROXY $credentials${proxy.address}';
    case DownloadProxyKind.socks:
      // The app installs a SOCKS-capable HttpClient through HttpOverrides.
      // Without it the default client would silently connect directly.
      if (HttpOverrides.current == null) {
        client.close(force: true);
        throw const DownloadUnsupportedException(
          'SOCKS proxy needs the application HTTP stack',
        );
      }
    case DownloadProxyKind.environment:
    case DownloadProxyKind.unavailable:
      break;
  }
  return client;
}

/// Sends a GET that pause and cancel can abort at every stage.
Future<HttpClientResponse> openDownloadRequest(
  HttpClient client,
  Uri uri,
  DownloadRequest request,
  DownloadRetryPolicy policy,
  AbortSignal abort, {
  String? range,
  String? ifRange,
}) async {
  final HttpClientRequest get = await abort.race(
    client.getUrl(uri).timeout(policy.stallTimeout),
    onLate: (HttpClientRequest late) => late.abort(),
  );
  get.maxRedirects = 10;
  request.headers.forEach(get.headers.set);
  get.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
  if (range != null) {
    get.headers.set(HttpHeaders.rangeHeader, range);
  }
  if (ifRange != null) {
    get.headers.set(HttpHeaders.ifRangeHeader, ifRange);
  }
  final void Function() remove = abort.onAbort(get.abort);
  try {
    return await abort.race(
      get.close().timeout(policy.stallTimeout),
      onLate: discardResponse,
    );
  } on Object {
    get.abort();
    rethrow;
  } finally {
    remove();
  }
}

/// Drops the connection instead of reading an unwanted body.
void discardResponse(HttpClientResponse response) {
  response.listen((_) {}, onError: (Object _) {}).cancel();
}

bool isRetryableStatus(int status) =>
    status == HttpStatus.requestTimeout ||
    status == 425 ||
    status == HttpStatus.tooManyRequests ||
    status >= 500;

/// What a server says about the identity of a resource.
class ResourceValidator {
  const ResourceValidator({this.etag, this.lastModified});

  factory ResourceValidator.of(HttpClientResponse response) =>
      ResourceValidator(
        etag: response.headers.value(HttpHeaders.etagHeader),
        lastModified: response.headers.value(HttpHeaders.lastModifiedHeader),
      );

  factory ResourceValidator.fromJson(Map<String, dynamic> json) =>
      ResourceValidator(
        etag: json['etag'] as String?,
        lastModified: json['lastModified'] as String?,
      );

  final String? etag;
  final String? lastModified;

  bool get isEmpty => etag == null && lastModified == null;

  /// Weak ETags are not allowed in If-Range.
  String? get ifRange =>
      etag != null && !etag!.startsWith('W/') ? etag : lastModified;

  bool differsFrom(ResourceValidator other) {
    if (etag != null && other.etag != null) {
      return etag != other.etag;
    }
    return lastModified != null &&
        other.lastModified != null &&
        lastModified != other.lastModified;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
    if (etag != null) 'etag': etag,
    if (lastModified != null) 'lastModified': lastModified,
  };
}

class ContentRange {
  const ContentRange(this.start, this.total);

  static ContentRange? parse(String? value) {
    final RegExpMatch? match = RegExp(
      r'^bytes (\d+)-\d+/(\d+|\*)$',
    ).firstMatch(value?.trim() ?? '');
    return match == null
        ? null
        : ContentRange(int.parse(match[1]!), int.tryParse(match[2]!));
  }

  final int start;
  final int? total;
}
