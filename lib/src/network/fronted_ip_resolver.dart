import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../service/log.dart';
import '../setting/network_setting.dart';
import 'fronted_certificate_verifier.dart';

/// Returns true if [ip] is a publicly routable IPv4 address suitable for
/// domain fronting (rejecting private, loopback, link-local, multicast, and
/// Clash/mihomo FakeIP `198.18.0.0/15` ranges).
bool isValidPublicFrontingIpv4(String ip) {
  final InternetAddress? address = InternetAddress.tryParse(ip.trim());
  if (address == null || address.type != InternetAddressType.IPv4) {
    return false;
  }
  final List<int> b = address.rawAddress;
  final int a = b[0];
  final int c = b[1];
  if (a == 0 || a == 10 || a == 127 || a >= 224) {
    return false;
  }
  if (a == 100 && c >= 64 && c <= 127) {
    return false;
  }
  if (a == 169 && c == 254) {
    return false;
  }
  if (a == 172 && c >= 16 && c <= 31) {
    return false;
  }
  if (a == 192 && c == 168) {
    return false;
  }
  // Clash / mihomo FakeIP pool (RFC 2544 benchmark range).
  if (a == 198 && (c == 18 || c == 19)) {
    return false;
  }
  return true;
}

/// Parses public IPv4 `A` records from a DoH JSON response body, preserving
/// order and removing duplicates.
List<String> parseDohJsonAddresses(String body) {
  try {
    final Object? decoded = jsonDecode(body);
    if (decoded is! Map) {
      return const <String>[];
    }
    final Object? answers = decoded['Answer'];
    if (answers is! List) {
      return const <String>[];
    }
    final Set<String> seen = <String>{};
    final List<String> result = <String>[];
    for (final Object? entry in answers) {
      if (entry is! Map) {
        continue;
      }
      if (entry['type'] != 1) {
        continue;
      }
      final Object? data = entry['data'];
      if (data is! String) {
        continue;
      }
      final String candidate = data.trim();
      if (isValidPublicFrontingIpv4(candidate) && seen.add(candidate)) {
        result.add(candidate);
      }
    }
    return result;
  } on Object {
    return const <String>[];
  }
}

/// Queries public DoH JSON resolvers for IPv4 `A` records of [host].
Future<List<String>> queryDohIpv4(
  String host, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  final List<String> endpoints = <String>[
    'https://223.5.5.5/resolve?name=${Uri.encodeQueryComponent(host)}&type=A',
    'https://1.1.1.1/dns-query?name=${Uri.encodeQueryComponent(host)}&type=A',
    'https://dns.google/resolve?name=${Uri.encodeQueryComponent(host)}&type=A',
  ];
  final HttpClient client = HttpClient()..connectionTimeout = timeout;
  try {
    for (final String endpoint in endpoints) {
      try {
        final HttpClientRequest request = await client
            .getUrl(Uri.parse(endpoint))
            .timeout(timeout);
        request.headers.set('accept', 'application/dns-json');
        final HttpClientResponse response = await request.close().timeout(
          timeout,
        );
        if (response.statusCode != HttpStatus.ok) {
          await response.drain<void>();
          continue;
        }
        final String body = await utf8.decoder
            .bind(response)
            .join()
            .timeout(timeout);
        final List<String> ips = parseDohJsonAddresses(body);
        if (ips.isNotEmpty) {
          return ips;
        }
      } on Object {
        // Try next DoH endpoint.
      }
    }
    return const <String>[];
  } finally {
    client.close(force: true);
  }
}

/// Connects to [ip]:443 over TLS and verifies that the presented certificate
/// passes [verifyFrontedCertificate] for [host].
Future<bool> verifyFrontedIpTls(
  String host,
  String ip, {
  Duration timeout = const Duration(seconds: 4),
}) async {
  SecureSocket? socket;
  try {
    socket = await SecureSocket.connect(
      ip,
      443,
      timeout: timeout,
      onBadCertificate: (X509Certificate cert) =>
          verifyFrontedCertificate(cert.der, <String>[host]),
    );
    final X509Certificate? cert = socket.peerCertificate;
    return cert != null && verifyFrontedCertificate(cert.der, <String>[host]);
  } on Object {
    return false;
  } finally {
    socket?.destroy();
  }
}

/// Self-heals domain-fronting IPs via DoH + TLS certificate verification and
/// persists verified overrides so stale built-in IPs recover automatically.
class FrontedIpAutoUpdater {
  FrontedIpAutoUpdater({
    required this.onHostIpsUpdated,
    Future<List<String>> Function(String host)? queryIps,
    Future<bool> Function(String host, String ip)? verifyIp,
    this.readPersisted,
    this.writePersisted,
    this.cooldown = const Duration(minutes: 30),
    DateTime Function()? now,
  }) : _queryIps = queryIps ?? queryDohIpv4,
       _verifyIp = verifyIp ?? verifyFrontedIpTls,
       _now = now ?? DateTime.now;

  final void Function(String host, List<String> ips) onHostIpsUpdated;
  final Future<List<String>> Function(String host) _queryIps;
  final Future<bool> Function(String host, String ip) _verifyIp;
  final Future<String?> Function()? readPersisted;
  final Future<void> Function(String json)? writePersisted;
  final Duration cooldown;
  final DateTime Function() _now;

  final Map<String, DateTime> _lastRefreshAt = <String, DateTime>{};
  final Map<String, Future<List<String>>> _inFlight =
      <String, Future<List<String>>>{};
  final Map<String, List<String>> _persistedOverrides = <String, List<String>>{};

  /// Loads persisted verified IP overrides for known hosts and applies them.
  Future<void> loadPersisted() async {
    final String? raw = await readPersisted?.call();
    if (raw == null || raw.isEmpty) {
      return;
    }
    try {
      final Object? decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      decoded.forEach((Object? key, Object? value) {
        if (key is! String || !NetworkSetting.host2IPs.containsKey(key)) {
          return;
        }
        if (value is! List) {
          return;
        }
        final List<String> valid = <String>[
          for (final Object? item in value)
            if (item is String && isValidPublicFrontingIpv4(item)) item.trim(),
        ];
        if (valid.isNotEmpty) {
          _persistedOverrides[key] = valid;
          onHostIpsUpdated(key, valid);
        }
      });
    } on Object catch (e) {
      log.warning('[Fronting] failed to load persisted IPs: ${e.runtimeType}');
    }
  }

  /// Resolves, TLS-verifies, and applies updated domain-fronting IPs for [host].
  Future<List<String>> refreshHost(String host, {bool force = false}) {
    if (!NetworkSetting.host2IPs.containsKey(host)) {
      return Future<List<String>>.value(const <String>[]);
    }
    final Future<List<String>>? existing = _inFlight[host];
    if (existing != null) {
      return existing;
    }
    final DateTime current = _now();
    final DateTime? last = _lastRefreshAt[host];
    if (!force && last != null && current.difference(last) < cooldown) {
      return Future<List<String>>.value(const <String>[]);
    }
    _lastRefreshAt[host] = current;

    final Future<List<String>> task = _doRefresh(host);
    _inFlight[host] = task;
    return task.whenComplete(() {
      _inFlight.remove(host);
    });
  }

  Future<List<String>> _doRefresh(String host) async {
    final List<String> candidates = (await _queryIps(host))
        .where(isValidPublicFrontingIpv4)
        .toList();
    if (candidates.isEmpty) {
      log.warning('[Fronting] DoH returned no public IPv4 candidates for $host');
      return const <String>[];
    }

    final List<bool> verdicts = await Future.wait<bool>(<Future<bool>>[
      for (final String ip in candidates) _verifyIp(host, ip),
    ]);
    final List<String> verified = <String>[
      for (int i = 0; i < candidates.length; i++)
        if (verdicts[i]) candidates[i],
    ];
    if (verified.isEmpty) {
      log.warning('[Fronting] no candidate IP passed TLS check for $host');
      return const <String>[];
    }

    final List<String> nextIps;
    if (host == 'exhentai.org') {
      final List<String> origin =
          NetworkSetting.host2IPs['exhentai.org'] ?? const <String>[];
      final Set<String> seen = origin.toSet();
      nextIps = <String>[
        ...origin,
        for (final String ip in verified)
          if (seen.add(ip)) ip,
      ];
    } else {
      nextIps = verified;
    }

    onHostIpsUpdated(host, nextIps);
    _persistedOverrides[host] = nextIps;
    await _savePersisted();
    return nextIps;
  }

  Future<void> _savePersisted() async {
    final Future<void> Function(String json)? writer = writePersisted;
    if (writer == null) {
      return;
    }
    try {
      await writer(jsonEncode(_persistedOverrides));
    } on Object catch (e) {
      log.warning('[Fronting] failed to persist IPs: ${e.runtimeType}');
    }
  }
}
