import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/proxy_util.dart';

void main() {
  group('shouldBypassProxy', () {
    test('bypasses local network addresses', () {
      expect(shouldBypassProxy(Uri.parse('http://localhost:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://192.168.1.8:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://10.0.0.5:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://172.20.0.4:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://169.254.1.2:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://[fd12::8]:43822')), isTrue);
      expect(shouldBypassProxy(Uri.parse('http://device.local:43822')), isTrue);
    });

    test('keeps public addresses eligible for the configured proxy', () {
      expect(shouldBypassProxy(Uri.parse('https://e-hentai.org')), isFalse);
      expect(shouldBypassProxy(Uri.parse('https://172.66.132.196')), isFalse);
    });

    test('uses system routing for LAN and no fallback for public requests', () {
      final JProxyType previousType = networkSetting.proxyType.value;
      networkSetting.proxyType.value = JProxyType.system;
      try {
        final String Function(Uri) findProxy = findProxySettingFunc(
          () => const SystemProxySettings(https: '127.0.0.1:1080'),
        );

        expect(findProxy(Uri.parse('ws://192.168.1.8:43822')), 'DIRECT');
        expect(
          findProxy(Uri.parse('https://e-hentai.org')),
          'PROXY 127.0.0.1:1080',
        );
      } finally {
        networkSetting.proxyType.value = previousType;
      }
    });

    test('keeps LAN requests direct under global HTTP and SOCKS proxies', () {
      final JProxyType previousType = networkSetting.proxyType.value;
      final String previousAddress = networkSetting.proxyAddress.value;
      addTearDown(() {
        networkSetting.proxyType.value = previousType;
        networkSetting.proxyAddress.value = previousAddress;
      });
      networkSetting.proxyAddress.value = '127.0.0.1:7890';

      for (final JProxyType type in <JProxyType>[
        JProxyType.http,
        JProxyType.socks5,
        JProxyType.socks4,
      ]) {
        networkSetting.proxyType.value = type;
        final String Function(Uri) findProxy = findProxySettingFunc(() => null);
        expect(findProxy(Uri.parse('http://192.168.1.8:43822')), 'DIRECT');
        expect(findProxy(Uri.parse('ws://10.0.0.5:43822')), 'DIRECT');
        expect(findProxy(Uri.parse('http://[fe80::1%en0]:43822')), 'DIRECT');
        expect(findProxy(Uri.parse('https://e-hentai.org')), isNot('DIRECT'));
      }
    });
  });

  test('reads HTTP, HTTPS, SOCKS and bypass rules from Apple settings', () {
    final settings = SystemProxySettings.fromApple({
      'HTTPEnable': 0,
      'HTTPProxy': 'unused',
      'HTTPPort': 80,
      'HTTPSEnable': 1,
      'HTTPSProxy': '127.0.0.1',
      'HTTPSPort': 7890,
      'SOCKSEnable': 1,
      'SOCKSProxy': '::1',
      'SOCKSPort': 1080,
      'ExceptionsList': ['*.example.test', '203.0.113.0/24', '2001:db8::/32'],
      'ExcludeSimpleHostnames': 1,
    });
    expect(settings.forUri(Uri.parse('https://public.test')), (
      address: '127.0.0.1:7890',
      socks: false,
    ));
    expect(settings.forUri(Uri.parse('http://public.test')), (
      address: '[::1]:1080',
      socks: true,
    ));
    for (final host in [
      'device.example.test',
      'intranet',
      '203.0.113.10',
      '[2001:db8::10]',
    ]) {
      expect(settings.forUri(Uri.parse('https://$host')), isNull);
    }
  });

  test('distinguishes disabled proxy, PAC and settings read failure', () {
    final uri = Uri.parse('https://public.test');
    final previous = networkSetting.proxyType.value;
    addTearDown(() => networkSetting.proxyType.value = previous);
    networkSetting.proxyType.value = JProxyType.system;

    expect(
      findProxySettingFunc(() => const SystemProxySettings())(uri),
      'DIRECT',
    );
    expect(
      () => findProxySettingFunc(() => null)(uri),
      throwsA(isA<SocketException>()),
    );
    expect(
      () => findProxySettingFunc(
        () => const SystemProxySettings(usesAutoConfiguration: true),
      )(uri),
      throwsA(isA<SocketException>()),
    );
  });
}
