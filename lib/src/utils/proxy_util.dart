import 'dart:io';

import 'package:flutter/services.dart';
import 'package:http_proxy/http_proxy.dart';
import 'package:jhentai/src/utils/string_uril.dart';
import 'package:system_network_proxy/system_network_proxy.dart';

import '../setting/network_setting.dart';

typedef SystemProxyEndpoint = ({String address, bool socks});

class SystemProxySettings {
  const SystemProxySettings({
    this.http,
    this.https,
    this.socks,
    this.exceptions = const [],
    this.excludeSimpleHostnames = false,
    this.usesAutoConfiguration = false,
  });

  factory SystemProxySettings.fromApple(Map<Object?, Object?> settings) {
    bool enabled(String key) => settings[key] == 1 || settings[key] == true;

    String? endpoint(String protocol) {
      if (!enabled('${protocol}Enable')) return null;
      final host = settings['${protocol}Proxy'];
      final port = settings['${protocol}Port'];
      if (host is! String ||
          host.isEmpty ||
          port is! int ||
          port < 1 ||
          port > 65535) {
        throw const FormatException('Invalid system proxy endpoint');
      }
      return '${host.contains(':') && !host.startsWith('[') ? '[$host]' : host}:$port';
    }

    return SystemProxySettings(
      http: endpoint('HTTP'),
      https: endpoint('HTTPS'),
      socks: endpoint('SOCKS'),
      exceptions:
          (settings['ExceptionsList'] as List?)?.whereType<String>().toList() ??
          const [],
      excludeSimpleHostnames: enabled('ExcludeSimpleHostnames'),
      usesAutoConfiguration:
          enabled('ProxyAutoConfigEnable') ||
          enabled('ProxyAutoDiscoveryEnable'),
    );
  }

  final String? http;
  final String? https;
  final String? socks;
  final List<String> exceptions;
  final bool excludeSimpleHostnames;
  final bool usesAutoConfiguration;

  bool get hasProxy => http != null || https != null || socks != null;

  // Stable comparison key for snapshots. These values are never logged.
  Object get key => (
    http,
    https,
    socks,
    exceptions.join('\n'),
    excludeSimpleHostnames,
    usesAutoConfiguration,
  );

  SystemProxyEndpoint? forUri(Uri uri) {
    final String host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
    if (shouldBypassProxy(uri) ||
        (excludeSimpleHostnames &&
            !host.contains('.') &&
            !host.contains(':')) ||
        exceptions.any((pattern) => _matchesException(host, pattern)))
      return null;
    final String? web =
        (uri.scheme == 'https' || uri.scheme == 'wss') ? https : http;
    if (web != null) return (address: web, socks: false);
    if (socks != null) return (address: socks!, socks: true);
    if (usesAutoConfiguration) {
      throw const SocketException(
        'System proxy auto-configuration is unavailable',
      );
    }
    return null;
  }

  bool _matchesException(String host, String pattern) {
    pattern = pattern.toLowerCase().trim();
    if (pattern.isEmpty) return false;
    final parts = pattern.split('/');
    if (parts.length == 2) {
      final address = InternetAddress.tryParse(host);
      final network = InternetAddress.tryParse(parts.first);
      final prefix = int.tryParse(parts.last);
      if (address == null ||
          network == null ||
          address.type != network.type ||
          prefix == null ||
          prefix < 0 ||
          prefix > address.rawAddress.length * 8)
        return false;
      for (int index = 0; index < prefix; index += 8) {
        final mask = 0xff << (8 - (prefix - index).clamp(0, 8));
        if ((address.rawAddress[index ~/ 8] & mask) !=
            (network.rawAddress[index ~/ 8] & mask))
          return false;
      }
      return true;
    }
    if (pattern.startsWith('.')) return host.endsWith(pattern);
    return RegExp(
      '^${pattern.split('*').map(RegExp.escape).join('.*')}\$',
    ).hasMatch(host);
  }
}

Future<SystemProxySettings> readSystemProxySettings() async {
  if (Platform.isMacOS || Platform.isIOS) {
    const channel = MethodChannel('jhentai/system_proxy');
    final settings = await channel.invokeMapMethod<Object?, Object?>('read');
    if (settings == null)
      throw const SocketException('System proxy settings unavailable');
    return SystemProxySettings.fromApple(settings);
  }
  if (Platform.isWindows || Platform.isLinux) {
    SystemNetworkProxy.init();
    if (await SystemNetworkProxy.getProxyEnable()) {
      final String address = (await SystemNetworkProxy.getProxyServer()).trim();
      if (address.isEmpty)
        throw const SocketException('System proxy endpoint unavailable');
      return SystemProxySettings(http: address, https: address);
    }
  }
  if (Platform.isAndroid) {
    final HttpProxy httpProxy = await HttpProxy.createHttpProxy();
    if (!isEmptyOrNull(httpProxy.host) && !isEmptyOrNull(httpProxy.port)) {
      final String host = httpProxy.host!;
      final String address =
          '${host.contains(':') && !host.startsWith('[') ? '[$host]' : host}:${httpProxy.port}';
      return SystemProxySettings(http: address, https: address);
    }
  }
  return const SystemProxySettings();
}

String Function(Uri) findProxySettingFunc(
  SystemProxySettings? Function() currentSettings,
) {
  String configProxyAddress() {
    String configAddress;
    if (isEmptyOrNull(networkSetting.proxyUsername.value?.trim()) &&
        isEmptyOrNull(networkSetting.proxyPassword.value?.trim())) {
      configAddress = networkSetting.proxyAddress.value;
    } else {
      configAddress =
          '${networkSetting.proxyUsername.value ?? ''}:${networkSetting.proxyPassword.value ?? ''}@${networkSetting.proxyAddress.value}';
    }
    return configAddress;
  }

  return (Uri uri) {
    if (shouldBypassProxy(uri)) {
      return 'DIRECT';
    }

    switch (networkSetting.proxyType.value) {
      case JProxyType.system:
        final SystemProxySettings? settings = currentSettings();
        if (settings == null)
          throw const SocketException('System proxy settings unavailable');
        final SystemProxyEndpoint? endpoint = settings.forUri(uri);
        return endpoint == null
            ? 'DIRECT'
            : '${endpoint.socks ? 'SOCKS5' : 'PROXY'} ${endpoint.address}';
      case JProxyType.http:
        return 'PROXY ${configProxyAddress()}';
      case JProxyType.socks5:
        return 'SOCKS5 ${configProxyAddress()}';
      case JProxyType.socks4:
        return 'SOCKS4 ${configProxyAddress()}';
      case JProxyType.direct:
        return 'DIRECT';
    }
  };
}

/// LAN pairing and WebSocket sessions must not be routed through any proxy.
/// Discovery uses mDNS, but pairing and session sockets still go through
/// [HttpClient] and would otherwise follow [HttpOverrides.global].
HttpClient createLanHttpClient({
  Duration connectionTimeout = const Duration(seconds: 10),
  SecurityContext? context,
}) {
  return HttpClient(context: context)
    ..connectionTimeout = connectionTimeout
    ..findProxy = ((_) => 'DIRECT')
    ..idleTimeout = const Duration(seconds: 15);
}

/// Skips the configured proxy but keeps the app's certificate checks.
HttpClient createDirectHttpClient() =>
    HttpClient()..findProxy = ((_) => 'DIRECT');

bool shouldBypassProxy(Uri uri) {
  String host = uri.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  final int zone = host.indexOf('%');
  if (zone >= 0) {
    host = host.substring(0, zone);
  }
  if (host.startsWith('[') && host.endsWith(']')) {
    host = host.substring(1, host.length - 1);
  }
  if (host == 'localhost' || host.endsWith('.local')) {
    return true;
  }

  final InternetAddress? address = InternetAddress.tryParse(host);
  if (address == null) {
    return false;
  }
  if (address.isLoopback) {
    return true;
  }

  final List<int> raw = address.rawAddress;
  if (address.type == InternetAddressType.IPv4) {
    return raw[0] == 10 ||
        (raw[0] == 172 && raw[1] >= 16 && raw[1] <= 31) ||
        (raw[0] == 192 && raw[1] == 168) ||
        (raw[0] == 169 && raw[1] == 254);
  }

  // IPv6 unique-local (fc00::/7) and link-local (fe80::/10) addresses are
  // also valid peer addresses on local networks.
  return (raw[0] & 0xfe) == 0xfc || (raw[0] == 0xfe && (raw[1] & 0xc0) == 0x80);
}
