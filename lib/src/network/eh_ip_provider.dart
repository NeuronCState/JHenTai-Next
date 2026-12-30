import 'package:jhentai/src/service/log.dart';

abstract interface class EHIpProvider {
  bool supports(String host);

  String nextIP(String host);

  void addUnavailableIp(String host, String ip);

  void updateHostIps(String host, List<String> ips);

  bool allIpsUnavailable(String host, {DateTime? now});

  List<String> currentIps(String host);
}

class RoundRobinIpProvider implements EHIpProvider {
  final Map<String, List<String>> _host2Ips = {};
  final Map<String, int> _host2Index = {};
  final Map<String, Map<String, DateTime>> _host2UnavailableIps = {};

  RoundRobinIpProvider(Map<String, List<String>> host2Ips) {
    host2Ips.forEach((host, ips) {
      _host2Ips[host] = List<String>.from(ips);
      _host2Index[host] = 0;
    });
  }

  @override
  bool supports(String host) {
    return _host2Ips.containsKey(host) && _host2Ips[host]!.isNotEmpty;
  }

  @override
  String nextIP(String host) {
    if (!supports(host)) {
      return host;
    }

    int index = _host2Index[host]!;
    do {
      if (_host2UnavailableIps.containsKey(host) &&
          _host2UnavailableIps[host]!.containsKey(_host2Ips[host]![index]) &&
          DateTime.now().difference(_host2UnavailableIps[host]![_host2Ips[host]![index]]!).inMinutes < 5) {
        index = (index + 1) % _host2Ips[host]!.length;
      } else {
        break;
      }
    } while (index != _host2Index[host]);

    String ip = _host2Ips[host]![index];
    _host2Index[host] = (index + 1) % _host2Ips[host]!.length;

    return ip;
  }

  @override
  void addUnavailableIp(String host, String ip) {
    if (!_host2UnavailableIps.containsKey(host)) {
      _host2UnavailableIps[host] = {};
    }
    _host2UnavailableIps[host]![ip] = DateTime.now();
    log.info('RoundRobinIpProvider addUnavailableIp: $host -> $ip');
  }

  @override
  void updateHostIps(String host, List<String> ips) {
    if (ips.isEmpty) {
      return;
    }
    _host2Ips[host] = List<String>.from(ips);
    _host2Index[host] = 0;
    _host2UnavailableIps.remove(host);
  }

  @override
  bool allIpsUnavailable(String host, {DateTime? now}) {
    final List<String>? ips = _host2Ips[host];
    if (ips == null || ips.isEmpty) {
      return false;
    }
    final Map<String, DateTime>? unavailable = _host2UnavailableIps[host];
    if (unavailable == null || unavailable.isEmpty) {
      return false;
    }
    final DateTime current = now ?? DateTime.now();
    return ips.every((String ip) {
      final DateTime? at = unavailable[ip];
      return at != null && current.difference(at).inMinutes < 5;
    });
  }

  @override
  List<String> currentIps(String host) =>
      List<String>.unmodifiable(_host2Ips[host] ?? const <String>[]);
}
