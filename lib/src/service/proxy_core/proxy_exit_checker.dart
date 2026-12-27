import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'mihomo_core.dart';

enum ProxyNodeStatus {
  usable,

  /// The node or its route to E-Hentai does not answer.
  unreachable,

  /// E-Hentai answers, but refuses this address.
  blocked,

  /// E-Hentai is reachable, but the exit address could not be determined.
  unknownExit,
}

class ProxyNodeResult {
  const ProxyNodeResult({
    required this.node,
    required this.status,
    this.exitIp,
    this.latency,
    this.exReachable = false,
    this.bytesPerSecond,
  });

  /// Null when [json] is not a saved result.
  static ProxyNodeResult? fromJson(Object? json) {
    if (json is! Map || json['name'] is! String || json['ip'] is! String) {
      return null;
    }
    final Object? latency = json['latencyMs'];
    final Object? speed = json['bytesPerSecond'];
    return ProxyNodeResult(
      node: ProxyNode(name: json['name'], type: json['type']?.toString() ?? ''),
      status: ProxyNodeStatus.usable,
      exitIp: json['ip'],
      latency: latency is int ? Duration(milliseconds: latency) : null,
      exReachable: json['ex'] == true,
      bytesPerSecond: speed is num ? speed.toDouble() : null,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
    'name': node.name,
    'type': node.type,
    'ip': exitIp,
    'latencyMs': latency?.inMilliseconds,
    'ex': exReachable,
    'bytesPerSecond': bytesPerSecond,
  };

  final ProxyNode node;
  final ProxyNodeStatus status;

  bool get reachesSite =>
      status == ProxyNodeStatus.usable ||
      status == ProxyNodeStatus.unknownExit;
  final String? exitIp;
  final Duration? latency;
  final bool exReachable;

  /// Null when it was not measured or the test file was not reachable.
  final double? bytesPerSecond;
}

/// Latency and speed in one number: the time one typical image would take.
double? _imageSeconds(ProxyNodeResult result) {
  const int imageBytes = 500 * 1000;
  final double? speed = result.bytesPerSecond;
  return speed == null || speed <= 0
      ? null
      : (result.latency?.inMicroseconds ?? 0) / Duration.microsecondsPerSecond +
          imageBytes / speed;
}

/// Best first. Routes without a speed follow, ordered by latency.
int compareExits(ProxyNodeResult a, ProxyNodeResult b) {
  final int time = (_imageSeconds(a) ?? double.infinity).compareTo(
    _imageSeconds(b) ?? double.infinity,
  );
  return time != 0
      ? time
      : (a.latency ?? const Duration(days: 1)).compareTo(
        b.latency ?? const Duration(days: 1),
      );
}

/// Reads `ip=` from a Cloudflare `/cdn-cgi/trace` answer.
String? parseTraceIp(String body) {
  for (final String line in const LineSplitter().convert(body)) {
    if (line.startsWith('ip=')) {
      return InternetAddress.tryParse(line.substring(3).trim())?.address;
    }
  }
  return null;
}

/// Two exits count as the same when this matches. One host usually owns a whole
/// IPv6 /64, so only that prefix is compared.
String exitKey(String ip) {
  final InternetAddress? address = InternetAddress.tryParse(ip);
  if (address == null || address.type != InternetAddressType.IPv6) {
    return ip;
  }
  final List<int> raw = address.rawAddress;
  return '${<String>[for (final int b in raw.take(8)) b.toRadixString(16).padLeft(2, '0')].join()}/64';
}

/// The best usable node of every distinct exit, best first.
List<ProxyNodeResult> distinctExits(Iterable<ProxyNodeResult> results) {
  final List<ProxyNodeResult> usable =
      results
          .where(
            (ProxyNodeResult r) =>
                r.status == ProxyNodeStatus.usable && r.exitIp != null,
          )
          .toList()
        ..sort(compareExits);
  final Set<String> seen = <String>{};
  return usable
      .where((ProxyNodeResult r) => seen.add(exitKey(r.exitIp!)))
      .toList();
}

typedef ProxySelectFn = Future<void> Function(ProxyLane lane, ProxyNode node);
typedef ProxyClientFactory = HttpClient Function(ProxyLane lane);

/// Tests nodes without any account: no request here carries a cookie.
class ProxyExitChecker {
  ProxyExitChecker({
    required this.lanes,
    required this.select,
    ProxyClientFactory? clientFactory,
    this.site = 'https://e-hentai.org',
    this.exSite = 'https://exhentai.org',
    this.fallbackTrace = 'https://www.cloudflare.com/cdn-cgi/trace',
    this.speedUrl =
        'https://speed.cloudflare.com/__down?bytes=$speedTestBytes',
    this.measureSpeed = false,
    this.checkExHentai = true,
    this.addresses = const <String, String>{},
    this.timeout = const Duration(seconds: 10),
  }) : _clientFactory = clientFactory ?? ((ProxyLane l) => l.createClient());

  static const int speedTestBytes = 1000000;
  static const Duration _speedTestLimit = Duration(seconds: 3);
  static const int _minSpeedSample = 32 * 1024;
  static const int _maxBodyBytes = 64 * 1024;

  final List<ProxyLane> lanes;
  final ProxySelectFn select;
  final ProxyClientFactory _clientFactory;
  final String site;
  final String exSite;
  final String fallbackTrace;
  final String speedUrl;
  final bool measureSpeed;
  final bool checkExHentai;

  /// Hosts to contact at a fixed address without naming them (fronting).
  final Map<String, String> addresses;
  final Duration timeout;

  final Set<HttpClient> _clients = <HttpClient>{};
  bool _cancelled = false;

  /// Each lane tests one node at a time.
  Future<void> run(
    List<ProxyNode> nodes,
    void Function(ProxyNodeResult result) onResult,
  ) async {
    final Queue<ProxyNode> queue = Queue<ProxyNode>.of(nodes);
    await Future.wait<void>(<Future<void>>[
      for (final ProxyLane lane in lanes)
        () async {
          while (queue.isNotEmpty && !_cancelled) {
            final ProxyNodeResult result = await _check(
              lane,
              queue.removeFirst(),
            );
            if (!_cancelled) {
              onResult(result);
            }
          }
        }(),
    ]);
  }

  void cancel() {
    _cancelled = true;
    for (final HttpClient client in _clients.toList()) {
      client.close(force: true);
    }
  }

  Future<ProxyNodeResult> _check(ProxyLane lane, ProxyNode node) async {
    try {
      await select(lane, node);
    } on Object {
      return ProxyNodeResult(node: node, status: ProxyNodeStatus.unreachable);
    }
    return probe(node, _clientFactory(lane));
  }

  /// Tests one route; closes [client].
  Future<ProxyNodeResult> probe(ProxyNode node, HttpClient client) async {
    _clients.add(client);
    try {
      final Stopwatch watch = Stopwatch()..start();
      final ({int status, String body}) home = await _get(client, '$site/');
      final Duration latency = watch.elapsed;
      if (home.status >= 400 ||
          home.body.toLowerCase().contains('temporarily banned')) {
        return ProxyNodeResult(
          node: node,
          status: ProxyNodeStatus.blocked,
          latency: latency,
        );
      }

      // Run exit IP lookup and optional ExHentai reachability in parallel.
      final Future<String?> ipFuture = () async {
        return await _exitIp(client, '$site/cdn-cgi/trace') ??
            await _exitIp(client, fallbackTrace);
      }();
      final Future<bool> exFuture =
          checkExHentai ? _answers(client, '$exSite/') : Future<bool>.value(false);
      final String? ip = await ipFuture;
      final bool exReachable = await exFuture;
      return ProxyNodeResult(
        node: node,
        status:
            ip == null ? ProxyNodeStatus.unknownExit : ProxyNodeStatus.usable,
        exitIp: ip,
        latency: latency,
        exReachable: exReachable,
        bytesPerSecond:
            measureSpeed && (ip != null || node.type == 'local')
                ? await _speed(client)
                : null,
      );
    } on Object {
      return ProxyNodeResult(node: node, status: ProxyNodeStatus.unreachable);
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  Future<String?> _exitIp(HttpClient client, String url) async {
    try {
      final ({int status, String body}) trace = await _get(client, url);
      return trace.status == HttpStatus.ok ? parseTraceIp(trace.body) : null;
    } on Object {
      return null;
    }
  }

  /// Slow exits are cut off by time, so a test never lasts long.
  Future<double?> _speed(HttpClient client) async {
    final Stopwatch watch = Stopwatch()..start();
    int received = 0;
    final Duration connectLimit =
        timeout < const Duration(seconds: 5)
            ? timeout
            : const Duration(seconds: 5);
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(speedUrl))
          .timeout(connectLimit);
      final HttpClientResponse response = await request.close().timeout(
        connectLimit,
      );
      if (response.statusCode != HttpStatus.ok) {
        return null;
      }
      watch.reset();
      await for (final List<int> chunk in response.timeout(_speedTestLimit)) {
        received += chunk.length;
        if (watch.elapsed >= _speedTestLimit) {
          break;
        }
      }
    } on Object {
      // What arrived before a stall still says something.
    }
    return received < _minSpeedSample || _cancelled
        ? null
        : received * Duration.microsecondsPerSecond / max(1, watch.elapsedMicroseconds);
  }

  /// Without an account ExHentai answers with an empty page; that is enough.
  Future<bool> _answers(HttpClient client, String url) async {
    try {
      return (await _get(client, url)).status < 400;
    } on Object {
      return false;
    }
  }

  Future<({int status, String body})> _get(HttpClient client, String url) {
    Future<({int status, String body})> load() async {
      final Uri uri = Uri.parse(url);
      final String? address = addresses[uri.host];
      final HttpClientRequest request = await client.getUrl(
        address == null ? uri : uri.replace(host: address),
      );
      request.followRedirects = false;
      if (address != null) {
        request.headers.set(HttpHeaders.hostHeader, uri.host);
      }
      final HttpClientResponse response = await request.close();
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in response) {
        bytes.add(chunk);
        if (bytes.length >= _maxBodyBytes) {
          break;
        }
      }
      return (
        status: response.statusCode,
        body: utf8.decode(bytes.takeBytes(), allowMalformed: true),
      );
    }

    return load().timeout(timeout);
  }
}
