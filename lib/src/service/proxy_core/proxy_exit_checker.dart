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

  ProxyNodeResult withSpeed(double? speed) => ProxyNodeResult(
    node: node,
    status: status,
    exitIp: exitIp,
    latency: latency,
    exReachable: exReachable,
    bytesPerSecond: speed,
  );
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

final RegExp _loadBalancedNamePattern = RegExp(
  r'负载均衡|负载|自动选择|故障转移|load[\s_-]*balanc|\blb\b|round[\s_-]*robin|url[\s_-]*test|auto[\s_-]*select',
  caseSensitive: false,
);

/// Whether [name] looks like a multi-exit / load-balanced proxy group whose
/// outbound IP can change between connections (unsuitable as a pinned site IP).
bool isLoadBalancedNodeName(String name) =>
    _loadBalancedNamePattern.hasMatch(name);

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
    this.fallbackSpeedUrl =
        'https://fastly.jsdelivr.net/gh/EhTagTranslation/DatabaseReleases/db.html.json',
    this.measureSpeed = false,
    this.checkExHentai = true,
    this.addresses = const <String, String>{},
    this.timeout = const Duration(seconds: 10),
  }) : _clientFactory = clientFactory ?? ((ProxyLane l) => l.createClient());

  static const int speedTestBytes = 1000000;
  static const Duration _speedTestLimit = Duration(seconds: 2);
  static const int _minSpeedSample = 32 * 1024;
  static const int _maxBodyBytes = 64 * 1024;

  /// Downloads of all checkers together: they share this device's bandwidth,
  /// so many more at once would only measure each other.
  static const int _maxDownloads = 6;
  static int _freeSpeedSlots = _maxDownloads;
  static final Queue<Completer<void>> _speedQueue = Queue<Completer<void>>();

  final List<ProxyLane> lanes;
  final ProxySelectFn select;
  final ProxyClientFactory _clientFactory;
  final String site;
  final String exSite;
  final String fallbackTrace;
  final String speedUrl;

  /// Used where [speedUrl] refuses the address or gives nothing.
  final String fallbackSpeedUrl;
  final bool measureSpeed;
  final bool checkExHentai;

  /// Hosts to contact at a fixed address without naming them (fronting).
  final Map<String, String> addresses;
  final Duration timeout;

  final Set<HttpClient> _clients = <HttpClient>{};
  bool _cancelled = false;

  /// Completed whenever a node has answered or failed.
  Completer<void> _changed = Completer<void>();

  /// Finds out on all lanes at once which nodes answer and how fast. Lanes that
  /// run out of nodes then measure speeds, the quickest nodes first: downloads
  /// would otherwise hold up, and distort, the latency tests.
  ///
  /// [onResult] gets every node once, when it is done. [onReached] gets a node
  /// that answered and still waits for its speed.
  Future<void> run(
    List<ProxyNode> nodes,
    void Function(ProxyNodeResult result) onResult, {
    void Function(ProxyNodeResult result)? onReached,
  }) async {
    final Queue<ProxyNode> queue = Queue<ProxyNode>.of(nodes);
    final List<ProxyNodeResult> waiting = <ProxyNodeResult>[];
    int reaching = 0;
    int measuring = 0;
    Future<void> work(ProxyLane lane) async {
      while (queue.isNotEmpty && !_cancelled) {
        final ProxyNode node = queue.removeFirst();
        reaching++;
        final ProxyNodeResult result = await _onLane(
          lane,
          node,
          (HttpClient client) => _reach(node, client),
          orElse: ProxyNodeResult(
            node: node,
            status: ProxyNodeStatus.unreachable,
          ),
        );
        reaching--;
        if (_cancelled) {
          return;
        }
        if (measureSpeed && result.reachesSite) {
          waiting.add(result);
          onReached?.call(result);
        } else {
          onResult(result);
        }
        _wake();
      }
      if (!measureSpeed || measuring >= _maxDownloads) {
        return;
      }
      measuring++;
      while (!_cancelled) {
        if (waiting.isEmpty) {
          if (reaching == 0) {
            return;
          }
          await _changed.future;
          continue;
        }
        waiting.sort(compareExits);
        final ProxyNodeResult reached = waiting.removeAt(0);
        final double? speed = await _onLane<double?>(
          lane,
          reached.node,
          _queuedSpeed,
          orElse: null,
        );
        if (!_cancelled) {
          onResult(reached.withSpeed(speed));
        }
      }
    }

    await Future.wait<void>(<Future<void>>[
      for (final ProxyLane lane in lanes) work(lane),
    ]);
  }

  void _wake() {
    final Completer<void> changed = _changed;
    _changed = Completer<void>();
    changed.complete();
  }

  void cancel() {
    _cancelled = true;
    for (final HttpClient client in _clients.toList()) {
      client.close(force: true);
    }
    _wake();
  }

  Future<T> _onLane<T>(
    ProxyLane lane,
    ProxyNode node,
    Future<T> Function(HttpClient client) action, {
    required T orElse,
  }) async {
    try {
      await select(lane, node);
    } on Object {
      return orElse;
    }
    return _using(_clientFactory(lane), action);
  }

  Future<T> _using<T>(
    HttpClient client,
    Future<T> Function(HttpClient client) action,
  ) async {
    _clients.add(client);
    try {
      return await action(client);
    } finally {
      _clients.remove(client);
      client.close(force: true);
    }
  }

  /// Tests one route; closes [client].
  Future<ProxyNodeResult> probe(ProxyNode node, HttpClient client) =>
      _using(client, (HttpClient client) async {
        final ProxyNodeResult result = await _reach(node, client);
        return measureSpeed && result.reachesSite
            ? result.withSpeed(await _queuedSpeed(client))
            : result;
      });

  Future<ProxyNodeResult> _reach(ProxyNode node, HttpClient client) async {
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
      );
    } on Object {
      return ProxyNodeResult(node: node, status: ProxyNodeStatus.unreachable);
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

  Future<double?> _queuedSpeed(HttpClient client) async {
    if (_freeSpeedSlots > 0) {
      _freeSpeedSlots--;
    } else {
      final Completer<void> turn = Completer<void>();
      _speedQueue.add(turn);
      await turn.future;
    }
    try {
      for (final String url in <String>[speedUrl, fallbackSpeedUrl]) {
        if (_cancelled) {
          return null;
        }
        if (await _speed(client, url) case final double speed) {
          return speed;
        }
      }
      return null;
    } finally {
      if (_speedQueue.isEmpty) {
        _freeSpeedSlots++;
      } else {
        _speedQueue.removeFirst().complete();
      }
    }
  }

  /// Slow exits are cut off by time, so a test never lasts long.
  Future<double?> _speed(HttpClient client, String url) async {
    final Stopwatch watch = Stopwatch()..start();
    int received = 0;
    final Duration connectLimit =
        timeout < const Duration(seconds: 5)
            ? timeout
            : const Duration(seconds: 5);
    try {
      final HttpClientRequest request = await client
          .getUrl(Uri.parse(url))
          .timeout(connectLimit);
      // Unpacked bytes would look faster than they arrived.
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      final HttpClientResponse response = await request.close().timeout(
        connectLimit,
      );
      if (response.statusCode != HttpStatus.ok) {
        return null;
      }
      watch.reset();
      await for (final List<int> chunk in response.timeout(_speedTestLimit)) {
        received += chunk.length;
        if (received >= speedTestBytes || watch.elapsed >= _speedTestLimit) {
          break;
        }
      }
    } on Object {
      // What arrived before a stall still says something.
    }
    // A small sample only counts when it is small because the exit is slow.
    final bool enough =
        received >= _minSpeedSample ||
        (received > 0 && watch.elapsed >= _speedTestLimit);
    return !enough || _cancelled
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
