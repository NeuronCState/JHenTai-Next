import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../service/proxy_core/mihomo_core.dart'
    show ProxyLane, detectPhysicalOutboundInterface;

/// Connections that leave through this device's own network even while a VPN
/// owns the default route. Without such a VPN they are ordinary connections.
///
/// Skipping the system proxy is not enough: a VPN like Shadowrocket also takes
/// over routing, and its DNS answers with addresses only it understands.
///
/// macOS can bind a socket to an interface by its address. Windows and Linux
/// need socket options that Dart cannot set before connecting, so there a
/// small local proxy that can does it, see [openTunnel].
class PhysicalNetwork {
  PhysicalNetwork._();

  static const Duration _dnsLifetime = Duration(minutes: 5);
  static const Duration _dnsTimeout = Duration(seconds: 5);

  /// DNS over HTTPS by address, so that no other DNS is needed first.
  static const List<String> _resolvers = <String>['223.5.5.5', '1.12.12.12'];

  @visibleForTesting
  static bool bindsByAddress = Platform.isMacOS;

  /// Provides the local proxy that leaves through the given interface, or null
  /// while there is none. Connections are then ordinary ones.
  static Future<ProxyLane?> Function(String interfaceName)? openTunnel;

  /// Asking PowerShell takes about a second.
  static final Duration _lifetime =
      Platform.isWindows
          ? const Duration(minutes: 1)
          : const Duration(seconds: 10);

  static Future<InternetAddress?>? _pending;
  static DateTime _pendingAt = DateTime.fromMillisecondsSinceEpoch(0);
  static String? _interface;
  static ProxyLane? _tunnel;
  static final Map<String, ({List<InternetAddress> addresses, DateTime at})>
  _dns = <String, ({List<InternetAddress> addresses, DateTime at})>{};

  /// Whether a VPN owned the default route when this was last looked at.
  static bool get isVpnActive => _interface != null;

  /// Looks at the network again unless that was done just now. To be awaited
  /// before a series of requests, so that the first one already goes right.
  static Future<void> refresh() async {
    try {
      await _source();
    } on SocketException {
      // The connections report it.
    }
  }

  /// Forgets everything about the current network.
  static void reset() {
    _pending = null;
    _tunnel = null;
  }

  /// The address to send from, or null when that is not how to do it.
  static Future<InternetAddress?> _source() {
    final DateTime now = DateTime.now();
    final Future<InternetAddress?>? known = _pending;
    if (known != null && now.difference(_pendingAt) < _lifetime) {
      return known;
    }
    _pendingAt = now;
    return _pending = _look();
  }

  static Future<InternetAddress?> _look() async {
    final String? name = await detectPhysicalOutboundInterface();
    _interface = name;
    if (name == null) {
      _tunnel = null;
      return null;
    }
    if (!bindsByAddress) {
      _tunnel = await openTunnel?.call(name);
      return null;
    }
    for (final NetworkInterface interface in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      if (interface.name == name && interface.addresses.isNotEmpty) {
        return interface.addresses.first;
      }
    }
    // Going on would quietly use the VPN instead.
    throw SocketException('No address on the physical interface $name');
  }

  static HttpClient createClient({
    bool Function(X509Certificate certificate, String host, int port)?
    onBadCertificate,
  }) {
    // The app's global override would add its own proxy handling.
    final HttpClient client = _PlainHttpOverrides().createHttpClient(null);
    client
      ..findProxy = ((_) {
        final ProxyLane? tunnel = _tunnel;
        return tunnel == null
            ? 'DIRECT'
            : 'PROXY ${tunnel.username}:${tunnel.password}@127.0.0.1:${tunnel.port}';
      })
      ..badCertificateCallback = onBadCertificate
      ..connectionFactory = (Uri uri, String? proxyHost, int? proxyPort) async {
        Socket? opened;
        bool cancelled = false;
        Future<Socket> open() async {
          final Socket socket =
              proxyHost == null
                  ? await _connect(uri.host, uri.port)
                  : await _connectTunnel(proxyHost, proxyPort!);
          opened = socket;
          if (cancelled) {
            socket.destroy();
            throw const SocketException('Connection cancelled');
          }
          // Behind a proxy the client itself does the rest.
          if (uri.scheme != 'https' || proxyHost != null) {
            return socket;
          }
          try {
            return await SecureSocket.secure(
              socket,
              host: uri.host,
              onBadCertificate:
                  onBadCertificate == null
                      ? null
                      : (X509Certificate certificate) =>
                          onBadCertificate(certificate, uri.host, uri.port),
            );
          } on Object {
            socket.destroy();
            rethrow;
          }
        }

        return ConnectionTask.fromSocket<Socket>(open(), () {
          cancelled = true;
          opened?.destroy();
        });
      };
    return client;
  }

  static Future<Socket> _connectTunnel(String host, int port) async {
    await _source();
    if (_tunnel?.port != port) {
      throw const SocketException('The way past the VPN has changed');
    }
    try {
      return await Socket.connect(host, port);
    } on SocketException {
      // It stopped: the next connection opens another one.
      reset();
      rethrow;
    }
  }

  static Future<Socket> _connect(String host, int port) async {
    final InternetAddress? source = await _source();
    if (_tunnel != null) {
      // Chosen before the tunnel was there; this would go into the VPN.
      throw const SocketException('The way past the VPN has changed');
    }
    if (source == null) {
      return Socket.connect(host, port);
    }
    final InternetAddress? literal = InternetAddress.tryParse(host);
    Object? failure;
    for (final InternetAddress address
        in literal != null
            ? <InternetAddress>[literal]
            : (await _resolve(host)).take(3)) {
      try {
        return await Socket.connect(
          address,
          port,
          sourceAddress: source,
          timeout: const Duration(seconds: 10),
        );
      } on SocketException catch (e) {
        failure = e;
      }
    }
    throw failure ?? SocketException('No address for $host');
  }

  static Future<List<InternetAddress>> _resolve(String host) async {
    final ({List<InternetAddress> addresses, DateTime at})? known = _dns[host];
    if (known != null && DateTime.now().difference(known.at) < _dnsLifetime) {
      return known.addresses;
    }
    for (final String resolver in _resolvers) {
      final HttpClient client = createClient();
      try {
        final List<InternetAddress> addresses =
            await _query(client, resolver, host).timeout(_dnsTimeout);
        if (addresses.isNotEmpty) {
          _dns[host] = (addresses: addresses, at: DateTime.now());
          return addresses;
        }
      } on Object {
        // Try the next one.
      } finally {
        client.close(force: true);
      }
    }
    throw const SocketException('Failed host lookup outside the VPN');
  }

  static Future<List<InternetAddress>> _query(
    HttpClient client,
    String resolver,
    String host,
  ) async {
    final HttpClientRequest request = await client.getUrl(
      Uri.https(resolver, '/resolve', <String, String>{
        'name': host,
        'type': 'A',
      }),
    );
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    return response.statusCode == HttpStatus.ok
        ? parseDnsAnswer(body)
        : const <InternetAddress>[];
  }
}

/// The IPv4 addresses in a JSON answer of a DNS over HTTPS server.
List<InternetAddress> parseDnsAnswer(String body) {
  final Object? json = jsonDecode(body);
  final Object? answers = json is Map ? json['Answer'] : null;
  return <InternetAddress>[
    if (answers is List)
      for (final Object? answer in answers)
        if (answer is Map && answer['type'] == 1)
          if (InternetAddress.tryParse('${answer['data']}')
              case final InternetAddress address)
            address,
  ];
}

class _PlainHttpOverrides extends HttpOverrides {}
