import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

/// Deterministic, non-repeating bytes so misplaced ranges change the hash.
List<int> testPayload(int length, [int seed = 1]) {
  final math.Random random = math.Random(seed);
  return List<int>.generate(length, (_) => random.nextInt(256));
}

class RecordedRequest {
  RecordedRequest(HttpRequest request)
    : uri = request.uri,
      range = request.headers.value(HttpHeaders.rangeHeader),
      ifRange = request.headers.value(HttpHeaders.ifRangeHeader),
      headers = <String, String?>{
        for (final String name in <String>[
          'cookie',
          'x-test-secret',
          'proxy-authorization',
        ])
          name: request.headers.value(name),
      };

  final Uri uri;
  final String? range;
  final String? ifRange;
  final Map<String, String?> headers;

  /// The one-byte request the aria2 engine sends before handing over.
  bool get isProbe => range == 'bytes=0-0';

  int get start =>
      int.tryParse(
        RegExp(r'bytes=(\d+)').firstMatch(range ?? '')?.group(1) ?? '',
      ) ??
      0;
}

/// A file server with injectable faults. Probe requests are not faulted by
/// [drops] and [stalls] so both engines meet them on real transfers.
class DownloadTestServer {
  DownloadTestServer._(this._server, this.payload);

  static Future<DownloadTestServer> start(List<int> payload) async {
    final DownloadTestServer server = DownloadTestServer._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      payload,
    );
    server._server.listen((HttpRequest request) {
      // Clients hang up mid-body on purpose.
      server._serve(request).catchError((Object _) {});
    });
    return server;
  }

  final HttpServer _server;
  List<int> payload;
  String? etag = '"v1"';
  bool supportRange = true;

  /// Send no Content-Length.
  bool chunked = false;

  /// Answer this status instead of the file.
  int? status;

  /// How many requests get [status]; negative means all of them.
  int statusCount = -1;

  /// Number of transfers cut off abruptly half way.
  int drops = 0;

  /// Number of transfers that go silent half way; negative means all.
  int stalls = 0;

  /// Pause between 64 KiB blocks.
  Duration? delay;

  final List<RecordedRequest> requests = <RecordedRequest>[];

  Iterable<RecordedRequest> get transfers =>
      requests.where((RecordedRequest r) => !r.isProbe);

  int get port => _server.port;

  Uri uri([String path = '/file.bin']) =>
      Uri.parse('http://127.0.0.1:$port$path');

  Future<void> close() => _server.close(force: true);

  Future<void> _serve(HttpRequest request) async {
    final RecordedRequest record = RecordedRequest(request);
    requests.add(record);
    final HttpResponse response = request.response;
    response.bufferOutput = false;

    if (request.uri.path == '/missing') {
      response.statusCode = HttpStatus.notFound;
      response.contentLength = 0;
      return response.close();
    }
    if (status != null && statusCount != 0) {
      statusCount--;
      response.statusCode = status!;
      response.contentLength = 0;
      return response.close();
    }

    final List<int> data = payload;
    int start = 0;
    int end = data.length;
    final RegExpMatch? match = RegExp(
      r'bytes=(\d+)-(\d*)',
    ).firstMatch(record.range ?? '');
    final bool stale = record.ifRange != null && record.ifRange != etag;
    if (supportRange && match != null && !stale) {
      start = int.parse(match[1]!);
      if (match[2]!.isNotEmpty) {
        end = math.min(data.length, int.parse(match[2]!) + 1);
      }
      if (start >= data.length) {
        response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        return response.close();
      }
      response.statusCode = HttpStatus.partialContent;
      response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes $start-${end - 1}/${data.length}',
      );
    }
    if (etag != null) {
      response.headers.set(HttpHeaders.etagHeader, etag!);
    }
    if (!chunked) {
      response.contentLength = end - start;
    }

    final bool drop = !record.isProbe && drops > 0;
    if (drop) {
      drops--;
    }
    final bool stall = !drop && !record.isProbe && stalls != 0;
    if (stall) {
      stalls--;
    }
    final int stop = drop || stall ? start + (end - start) ~/ 2 : end;
    if (drop) {
      final Socket socket = await response.detachSocket();
      socket.add(data.sublist(start, stop));
      await socket.flush();
      socket.destroy();
      return;
    }
    for (int offset = start; offset < stop; offset += 64 * 1024) {
      response.add(data.sublist(offset, math.min(stop, offset + 64 * 1024)));
      await response.flush();
      if (delay != null) {
        await Future<void>.delayed(delay!);
      }
    }
    if (!stall) {
      await response.close();
    }
  }
}
