import 'dart:async';
import 'dart:io';

import '../utils/proxy_util.dart';

/// Reads configuration independently from OS network-interface changes. A
/// failed read leaves the previous snapshot in place until the next poll.
class SystemProxyMonitor {
  SystemProxyMonitor({
    required this.onRouteChanged,
    Future<SystemProxySettings> Function()? readSettings,
    Future<String> Function()? readInterfaces,
  }) : _readSettings = readSettings ?? readSystemProxySettings,
       _readInterfaces = readInterfaces ?? _networkInterfaces;

  final void Function() onRouteChanged;
  final Future<SystemProxySettings> Function() _readSettings;
  final Future<String> Function() _readInterfaces;
  SystemProxySettings? settings;
  bool readFailed = false;
  String? _interfaces;
  Future<void>? _refreshing;
  bool _reconnect = false;

  Future<void> refresh({bool reconnect = false}) {
    _reconnect |= reconnect;
    return _refreshing ??= _refresh().whenComplete(() => _refreshing = null);
  }

  Future<void> _refresh() async {
    final previous = settings?.key;
    final previousInterfaces = _interfaces;
    final (nextSettings, nextInterfaces) =
        await (_refreshSettings(), _refreshInterfaces()).wait;
    readFailed = nextSettings == null;
    settings = nextSettings ?? settings;
    _interfaces = nextInterfaces ?? _interfaces;
    final bool changed =
        previous != settings?.key ||
        (previousInterfaces != null && previousInterfaces != _interfaces);
    final bool reconnect = _reconnect;
    _reconnect = false;
    if (changed || reconnect) onRouteChanged();
  }

  Future<SystemProxySettings?> _refreshSettings() async {
    try {
      return await _readSettings().timeout(const Duration(seconds: 2));
    } catch (_) {
      return null;
    }
  }

  Future<String?> _refreshInterfaces() async {
    try {
      return await _readInterfaces().timeout(const Duration(seconds: 2));
    } catch (_) {
      // Interface enumeration can be unavailable on restricted platforms.
      return null;
    }
  }

  static Future<String> _networkInterfaces() async {
    final interfaces = await NetworkInterface.list(includeLinkLocal: true);
    final entries = [
      for (final interface in interfaces)
        for (final address in interface.addresses)
          '${interface.name}:${interface.index}:${address.address}',
    ]..sort();
    return entries.join('\n');
  }
}
