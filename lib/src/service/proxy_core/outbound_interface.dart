import 'dart:convert';
import 'dart:io';

/// The physical network interface to bind to, or null unless a VPN has taken
/// over this computer's traffic. Skipping the system proxy does not help
/// against such a VPN (also called TUN mode).
Future<String?> detectPhysicalOutboundInterface() async {
  try {
    if (Platform.isMacOS) {
      return parsePhysicalOutboundInterface(
        await _run('netstat', <String>['-rn', '-f', 'inet']),
      );
    }
    if (Platform.isLinux) {
      return parseLinuxOutboundInterface(
        used: await _run('ip', <String>['-4', 'route', 'get', '1.1.1.1']),
        defaults: await _run('ip', <String>['-4', 'route', 'show', 'default']),
        isTunnel: _isLinuxTunnel,
      );
    }
    if (Platform.isWindows) {
      return parseWindowsOutboundInterface(
        await _run('powershell.exe', <String>[
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          _windowsScript,
        ]),
      );
    }
  } on Object {
    // Without the tools there is nothing to tell a VPN by.
  }
  return null;
}

Future<String> _run(String command, List<String> arguments) async {
  final ProcessResult result = await Process.run(
    command,
    arguments,
    stdoutEncoding: utf8,
  ).timeout(const Duration(seconds: 15));
  if (result.exitCode != 0) {
    throw ProcessException(command, arguments, '', result.exitCode);
  }
  return result.stdout as String;
}

/// Parses `netstat -rn -f inet` on macOS and returns the physical default-route
/// interface (e.g. `en1`) only when a `utun*` default route (such as
/// Shadowrocket or another macOS VPN) is active at the same time.
String? parsePhysicalOutboundInterface(String netstatOutput) {
  bool hasUtunDefault = false;
  String? physical;
  for (final String raw in const LineSplitter().convert(netstatOutput)) {
    final List<String> cols = raw.trim().split(RegExp(r'\s+'));
    if (cols.length < 4 || cols.first != 'default') {
      continue;
    }
    final String iface = cols[3];
    if (iface.startsWith('utun')) {
      hasUtunDefault = true;
    } else if (physical == null &&
        !iface.startsWith('lo') &&
        !iface.startsWith('ppp') &&
        !iface.startsWith('ipsec') &&
        !iface.startsWith('bridge') &&
        !iface.startsWith('awdl') &&
        !iface.startsWith('llw')) {
      physical = iface;
    }
  }
  return hasUtunDefault ? physical : null;
}

bool _isLinuxTunnel(String name) {
  final String base = '/sys/class/net/$name';
  if (File('$base/tun_flags').existsSync()) {
    return true;
  }
  final File details = File('$base/uevent');
  return details.existsSync() &&
      details.readAsStringSync().contains('DEVTYPE=wireguard');
}

/// VPNs on Linux usually add rules and a table of their own, so the interface
/// that is really [used] is compared with the ordinary [defaults].
String? parseLinuxOutboundInterface({
  required String used,
  required String defaults,
  required bool Function(String name) isTunnel,
}) {
  final RegExp device = RegExp(r'\bdev\s+(\S+)');
  final String? current = device.firstMatch(used)?.group(1);
  if (current == null || !isTunnel(current)) {
    return null;
  }
  final RegExp metric = RegExp(r'\bmetric\s+(\d+)');
  String? best;
  int bestMetric = 0;
  for (final String line in const LineSplitter().convert(defaults)) {
    final String? name = device.firstMatch(line)?.group(1);
    if (name == null || isTunnel(name)) {
      continue;
    }
    final int value = int.parse(metric.firstMatch(line)?.group(1) ?? '0');
    if (best == null || value < bestMetric) {
      best = name;
      bestMetric = value;
    }
  }
  return best;
}

/// Interface names are often translated, hence the explicit encoding.
const String _windowsScript = r'''
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false
$used = (Find-NetRoute -RemoteIPAddress 1.1.1.1 | Select-Object -First 1).InterfaceIndex
$physical = @(Get-NetAdapter -Physical | Where-Object { $_.Status -eq 'Up' } | ForEach-Object { [int]$_.ifIndex })
$routes = @(Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' | ForEach-Object {
  @{ index = [int]$_.InterfaceIndex; name = [string]$_.InterfaceAlias; metric = [int]$_.RouteMetric + [int]$_.InterfaceMetric }
})
@{ used = [int]$used; physical = $physical; routes = $routes } | ConvertTo-Json -Compress -Depth 4
''';

/// Reads what [_windowsScript] prints.
String? parseWindowsOutboundInterface(String output) {
  final Object? json = jsonDecode(output.replaceFirst('\uFEFF', '').trim());
  if (json is! Map || json['physical'] is! List || json['routes'] is! List) {
    return null;
  }
  final List<Object?> physical = json['physical'] as List<Object?>;
  if (json['used'] is! int || physical.contains(json['used'])) {
    return null;
  }
  // A virtual switch owns the address of its physical adapter. That is no VPN,
  // and there is no default route on a physical adapter then.
  String? best;
  int bestMetric = 0;
  for (final Object? route in json['routes'] as List<Object?>) {
    if (route is! Map || !physical.contains(route['index'])) {
      continue;
    }
    final Object? name = route['name'];
    final Object? metric = route['metric'];
    if (name is String &&
        name.isNotEmpty &&
        metric is int &&
        (best == null || metric < bestMetric)) {
      best = name;
      bestMetric = metric;
    }
  }
  return best;
}
