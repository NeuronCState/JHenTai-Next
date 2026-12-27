import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/adaptive_concurrency.dart';
import 'package:jhentai/src/network/fronted_certificate_verifier.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/image_route_service.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart';
import 'package:jhentai/src/service/proxy_core/proxy_exit_checker.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';

/// Public certificates the servers present to clients that send no host name.
final Uint8List _exCertificate = base64.decode(
    'MIIFBTCCA+2gAwIBAgISBtr4q9q57PJhvB+/UHWJrlCJMA0GCSqGSIb3DQEBCwUAMDMxCzAJ'
    'BgNVBAYTAlVTMRYwFAYDVQQKEw1MZXQncyBFbmNyeXB0MQwwCgYDVQQDEwNZUjEwHhcNMjYx'
    'MTIwMTg0MzQyWhcNMjcwMjE4MTg0MzQxWjAZMRcwFQYDVQQDDA4qLmV4aGVudGFpLm9yZzCC'
    'ASIwDQYJKoZIhvcNAQEBBQADggEPADCCAQoCggEBALzwNVMjFerzrfiVxwrsg11A7JUCBqhl'
    'Y9bNVYyaP3ek1cWtMRoko1/ctPqfv1Y1Tnr8pYKipn3K26TpJ+Qj/bU159hqd/uZyQKrd9Ik'
    'cUsUuFaqOo9rnDIcDOU1xAM+pWldJFCiMvyLGBERSiJ0b0oeIdfeIJG+Oue0XhhLeKa2waap'
    'R6HG9HI3JnDy/JUnBM7T9AjgHDI7XnEQ8c7Ee6inVxBlXyphUhqMKQcWdxlSNdqSS1Dfy0s0'
    'kgKl9/zbeVgf+x5aFd2lD6hu2XiYSW5kZ1C3sfhJXMncOy8wFC9QYvAKcSmQz+UbQNf2So6L'
    'nfy0FiDKsBJCtffm9nHV3dsCAwEAAaOCAiswggInMA4GA1UdDwEB/wQEAwIFoDATBgNVHSUE'
    'DDAKBggrBgEFBQcDATAMBgNVHRMBAf8EAjAAMB0GA1UdDgQWBBQan9DoUcHUW+AgjkUf8Q+Y'
    'oVrdSDAfBgNVHSMEGDAWgBQfLzW+RhSCzUCxrnksVXj699Ro+zAzBggrBgEFBQcBAQQnMCUw'
    'IwYIKwYBBQUHMAKGF2h0dHA6Ly95cjEuaS5sZW5jci5vcmcvMCcGA1UdEQQgMB6CDiouZXho'
    'ZW50YWkub3JnggxleGhlbnRhaS5vcmcwEwYDVR0gBAwwCjAIBgZngQwBAgEwLgYDVR0fBCcw'
    'JTAjoCGgH4YdaHR0cDovL3lyMS5jLmxlbmNyLm9yZy8xMC5jcmwwggENBgorBgEEAdZ5AgQC'
    'BIH+BIH7APkAdwBGojlnxg22RofGbz35mZR2k6amESCEV9VV5+PQodm2RgAAAaH6exQNAAAE'
    'AwBIMEYCIQDqNs9E1aRF5Ve/Grq9hsn8+MFizEmDCTrPpVIpTWXsLgIhAJaeM03Bzry25WP9'
    'VU5q00qPJNeB0Q1wDqBVbli0Nu5oAH4AGouda43XkdHNBUnttgNV1ga2T60w23H+eI8Px8j7'
    'xLEAAAGh+nsVMwAIAAAFABzMA2UEAwBHMEUCIQCpR15gZQGtQ8h1WbasGmPpeaN+QQWQNuW4'
    '2PA6aLm9DgIgLvgRNpXBXc0uMNUXm9Uy+sOpEqZUdDfxNNxbZYPUf8UwDQYJKoZIhvcNAQEL'
    'BQADggEBAFyvSptj0Ars1bcztMUZTwAoToWsPqD57K5eaDfQRxDrqWzlnlVk5Ipkwh3Q6NRB'
    '+/DYIF7rI6736LXg/TJXK2f5eEyfgWcqbFo8uUelg+Ex1L8O7c1bwXjYS6SLn8T+UvWK7Wet'
    'Q2y+lasfyiwFiqk3YDQkPuXuBtPbQM4x2jk9hP4oEgNWzLPBHmSsBErBhbgt0fK1oXOPFnJg'
    'CHCljG34IkIUa89L/+MOrDIhibKCTvB6s8sO3sPS3/9D+tC/VCwhxIgE/i/8oulERrCR/Tni'
    'xsZsCEObZvP4DOICmDr7cA+QSKBNdWphm6cioGPdzDk3d7Lt6uckWCQaoXn8Zd0=',
);
final Uint8List _ehCertificate = base64.decode(
    'MIIDhzCCAy2gAwIBAgIRAKcneYB0jloCEx/fXbmx1mowCgYIKoZIzj0EAwIwOzELMAkGA1UE'
    'BhMCVVMxHjAcBgNVBAoTFUdvb2dsZSBUcnVzdCBTZXJ2aWNlczEMMAoGA1UEAxMDV0UxMB4X'
    'DTI2MTExNzIzMzAyMloXDTI3MDIxNjAwMzAwOVowFzEVMBMGA1UEAxMMZS1oZW50YWkub3Jn'
    'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEoYE2/Qvexd1DaFzrJ7np2mB7qP/tjskmFSMr'
    'vPWhQFzW8+fnlkmJv9+N9Q8cuJhmt6s1oqSpJhvP/JMlTRDk56OCAjQwggIwMA4GA1UdDwEB'
    '/wQEAwIHgDATBgNVHSUEDDAKBggrBgEFBQcDATAMBgNVHRMBAf8EAjAAMB0GA1UdDgQWBBRY'
    'XTKR8IKynjEg/5F8HQmluqOXbTAfBgNVHSMEGDAWgBSQd5I1Z8T/qMyp5nvZgHl7zJP5ODA1'
    'BggrBgEFBQcBAQQpMCcwJQYIKwYBBQUHMAKGGWh0dHA6Ly9pLnBraS5nb29nL3dlMS5jcnQw'
    'JwYDVR0RBCAwHoIMZS1oZW50YWkub3Jngg4qLmUtaGVudGFpLm9yZzATBgNVHSAEDDAKMAgG'
    'BmeBDAECATA2BgNVHR8ELzAtMCugKaAnhiVodHRwOi8vYy5wa2kuZ29vZy93ZTEvczc3Z3FD'
    'MDJXZ28uY3JsMIIBDAYKKwYBBAHWeQIEAgSB/QSB+gD4AHYARqI5Z8YNtkaHxm89+ZmUdpOm'
    'phEghFfVVefj0KHZtkYAAAGh7A/T8wAABAMARzBFAiEA1iUDYocNwuW29xuDDOX6bMHA2cMw'
    'K6RlRXOOUeNx+jYCIEPh8wUGE6xGjR6GsA0ipAsSB3XwvmW059IiNw0+8KpUAH4AWW5sM4aU'
    'sllyolbIoOjdkEp26Ag92oc7AQg4KBQ87lkAAAGh7A/WIAAIAAAFAChoGrkEAwBHMEUCIHSY'
    'BIvB3tQMd6ZeJWV/nH7/OEKhzFeNiBKSMem1TsvjAiEA8UfsO2x/4POyK1z2kHxcBByKGiCC'
    'KF6X5xsXgB08G2QwCgYIKoZIzj0EAwIDSAAwRQIhAL30owDOcBlDKdMljjgudW9WooBAE2oE'
    'lkZ2K9+4IApKAiBu8jaNqENnUamC8HjJw+ne/wc3YcTLBe1EoGzWOPd7eA==',
);
final DateTime _valid = DateTime.utc(2026, 12, 26);

DioException _error(DioExceptionType type, {Object? cause}) => DioException(
  requestOptions: RequestOptions(path: '/'),
  type: type,
  error: cause,
);

void main() {
  group('fronted certificate', () {
    test('accepts the real RSA and ECDSA certificates for their hosts', () {
      for (final String host in <String>['exhentai.org', 's.exhentai.org']) {
        expect(
          verifyFrontedCertificate(_exCertificate, <String>[host], now: _valid),
          isTrue,
        );
      }
      expect(
        verifyFrontedCertificate(_ehCertificate, <String>[
          'e-hentai.org',
        ], now: _valid),
        isTrue,
      );
    });

    test('refuses other hosts, including deeper and lookalike names', () {
      for (final String host in <String>[
        'e-hentai.org',
        'a.b.exhentai.org',
        'notexhentai.org',
        '178.175.128.251',
      ]) {
        expect(
          verifyFrontedCertificate(_exCertificate, <String>[host], now: _valid),
          isFalse,
          reason: host,
        );
      }
    });

    test('refuses certificates outside their validity period', () {
      for (final int year in <int>[2025, 2028]) {
        expect(
          verifyFrontedCertificate(_exCertificate, <String>[
            'exhentai.org',
          ], now: DateTime.utc(year)),
          isFalse,
        );
      }
    });

    test('refuses any altered byte in content or signature', () {
      for (final (Uint8List, String) item in <(Uint8List, String)>[
        (_exCertificate, 'exhentai.org'),
        (_ehCertificate, 'e-hentai.org'),
      ]) {
        final int length = item.$1.length;
        for (final int index in <int>[20, length ~/ 2, length - 1]) {
          final Uint8List forged = Uint8List.fromList(item.$1);
          forged[index] ^= 1;
          expect(
            verifyFrontedCertificate(forged, <String>[item.$2], now: _valid),
            isFalse,
            reason: '${item.$2} byte $index',
          );
        }
        expect(
          verifyFrontedCertificate(
            Uint8List.sublistView(item.$1, 0, length - 10),
            <String>[item.$2],
            now: _valid,
          ),
          isFalse,
        );
      }
      expect(
        verifyFrontedCertificate(Uint8List(0), <String>['exhentai.org']),
        isFalse,
      );
    });

    test('never accepts an address outside the built-in table', () {
      final FrontedCertificateVerifier verifier = FrontedCertificateVerifier(
        <String, Set<String>>{
          '178.175.128.251': <String>{'exhentai.org'},
        },
      );
      expect(verifier.accepts(_exCertificate, '203.0.113.1'), isFalse);
      expect(verifier.accepts(_ehCertificate, '178.175.128.251'), isFalse);
    });
  });

  group('route selection', () {
    final Uri node = Uri.parse('https://a.hath.network:1234/h/1');
    late DateTime now;
    late bool dual;
    late List<NetworkRoute> lanes;
    late NetworkRouteSelector selector;

    setUp(() {
      now = DateTime.utc(2026);
      dual = true;
      lanes = <NetworkRoute>[];
      selector = NetworkRouteSelector(
        routesFor:
            (_, _) => <NetworkRoute>[
              NetworkRoute.configured,
              if (dual) NetworkRoute.direct,
              ...lanes,
            ],
        now: () => now,
      );
    });

    test('stays on the configured route unless a second one is enabled', () {
      dual = false;
      for (int i = 0; i < 3; i++) {
        expect(selector.pick(node, split: true), NetworkRoute.configured);
      }
    });

    test('alternates on unknown servers but not for site pages', () {
      expect(
        <NetworkRoute>[
          for (int i = 0; i < 4; i++)
            selector.pick(Uri.parse('https://n$i.hath.network/'), split: true),
        ],
        <NetworkRoute>[
          NetworkRoute.configured,
          NetworkRoute.direct,
          NetworkRoute.configured,
          NetworkRoute.direct,
        ],
      );
      expect(selector.pick(node, split: false), NetworkRoute.configured);
      expect(selector.pick(node, split: false), NetworkRoute.configured);
    });

    test('avoids a failed route on that server until the pause ends', () {
      selector.failed(node, NetworkRoute.configured);
      expect(selector.pick(node, split: false), NetworkRoute.direct);
      expect(
        selector.pick(Uri.parse('https://b.hath.network/'), split: false),
        NetworkRoute.configured,
      );
      now = now.add(const Duration(minutes: 2));
      expect(selector.pick(node, split: false), NetworkRoute.configured);
    });

    test('drops a route that keeps failing on different servers', () {
      for (int i = 0; i < 3; i++) {
        selector.failed(
          Uri.parse('https://n$i.hath.network/'),
          NetworkRoute.direct,
        );
      }
      for (int i = 0; i < 3; i++) {
        expect(selector.pick(node, split: true), NetworkRoute.configured);
      }
    });

    test('keeps the faster route once both were measured', () {
      const Duration second = Duration(seconds: 1);
      selector
        ..succeeded(node, NetworkRoute.configured, bytes: 100, elapsed: second)
        ..succeeded(node, NetworkRoute.direct, bytes: 900, elapsed: second);
      for (int i = 0; i < 3; i++) {
        expect(selector.pick(node, split: true), NetworkRoute.direct);
      }
    });

    test('spreads images over busy routes in proportion to their speed', () {
      dual = false;
      lanes = <NetworkRoute>[NetworkRoute.lane(0), NetworkRoute.lane(1)];
      const Duration second = Duration(seconds: 1);
      final Map<NetworkRoute, int> picked = <NetworkRoute, int>{};
      selector
        ..succeeded(node, NetworkRoute.configured, bytes: 100, elapsed: second)
        ..succeeded(node, NetworkRoute.lane(0), bytes: 300, elapsed: second)
        ..succeeded(node, NetworkRoute.lane(1), bytes: 100, elapsed: second);
      for (int i = 0; i < 10; i++) {
        final NetworkRoute route = selector.pick(node, split: true);
        selector.begin(route);
        picked[route] = (picked[route] ?? 0) + 1;
      }
      expect(picked[NetworkRoute.lane(0)], 6);
      expect(picked[NetworkRoute.configured], 2);
      expect(picked[NetworkRoute.lane(1)], 2);
    });

    test('a seeded speed counts before the first download', () {
      dual = false;
      lanes = <NetworkRoute>[NetworkRoute.lane(0), NetworkRoute.lane(1)];
      selector
        ..seed(NetworkRoute.lane(0), 100)
        ..seed(NetworkRoute.lane(1), 900)
        ..seed(NetworkRoute.configured, 100);
      expect(selector.pick(node, split: true), NetworkRoute.lane(1));
    });

    test('site pages stay on the first working route', () {
      lanes = <NetworkRoute>[NetworkRoute.lane(0)];
      for (int i = 0; i < 3; i++) {
        selector.begin(NetworkRoute.configured);
        expect(selector.pick(node, split: false), NetworkRoute.configured);
      }
    });

    test('takes a reserve only when nothing else is left', () {
      selector = NetworkRouteSelector(
        routesFor:
            (_, _) => <NetworkRoute>[
              NetworkRoute.configured,
              NetworkRoute.direct,
            ],
        isReserve: (NetworkRoute route) => route == NetworkRoute.configured,
        now: () => now,
      );
      for (int i = 0; i < 3; i++) {
        final NetworkRoute route = selector.pick(node, split: true);
        selector.begin(route);
        expect(route, NetworkRoute.direct);
      }
      expect(
        selector.pick(
          node,
          split: true,
          exclude: <NetworkRoute>{NetworkRoute.direct},
        ),
        NetworkRoute.configured,
      );
      selector.failed(node, NetworkRoute.direct);
      expect(selector.pick(node, split: true), NetworkRoute.configured);
    });

    Future<List<NetworkRoute>> attempts(DioException failure) async {
      final List<NetworkRoute> used = <NetworkRoute>[];
      try {
        await sendWithRouteFallback<void>(
          selector: selector,
          uri: node,
          split: false,
          send: (NetworkRoute route, _) async {
            used.add(route);
            throw failure;
          },
        );
      } on DioException catch (error) {
        expect(error, same(failure));
      }
      return used;
    }

    test('tries the other route once after a connection problem', () async {
      expect(
        await attempts(_error(DioExceptionType.connectionTimeout)),
        <NetworkRoute>[NetworkRoute.configured, NetworkRoute.direct],
      );
      selector.reset();
      expect(
        await attempts(
          _error(
            DioExceptionType.unknown,
            cause: const HandshakeException('reset'),
          ),
        ),
        hasLength(2),
      );
    });

    test('does not repeat answered or cancelled requests elsewhere', () async {
      expect(
        await attempts(_error(DioExceptionType.badResponse)),
        hasLength(1),
      );
      expect(await attempts(_error(DioExceptionType.cancel)), hasLength(1));
      dual = false;
      expect(
        await attempts(_error(DioExceptionType.connectionTimeout)),
        <NetworkRoute>[NetworkRoute.configured],
      );
    });
  });

  group('route plan', () {
    ProxyNodeResult result(
      String name,
      String ip, {
      double? speed,
      ProxyNodeStatus status = ProxyNodeStatus.usable,
    }) => ProxyNodeResult(
      node: ProxyNode(name: name, type: ''),
      status: status,
      exitIp: ip,
      bytesPerSecond: speed,
    );
    final List<ProxyNodeResult> exits = <ProxyNodeResult>[
      result('a', '203.0.113.1', speed: 900),
      result('b', '203.0.113.2', speed: 500),
      result('c', '203.0.113.3', speed: 100),
    ];

    test('ranks local routes and exits together and keeps the fastest', () {
      final ImageRoutePlan plan = planImageRoutes(
        local: <NetworkRoute, ProxyNodeResult?>{
          NetworkRoute.configured: result('p', '203.0.113.8', speed: 50),
          NetworkRoute.direct: result('d', '203.0.113.9', speed: 700),
        },
        exits: exits,
        count: 3,
      );
      expect(plan.local, <NetworkRoute>{NetworkRoute.direct});
      expect(plan.exits.map((e) => e.node.name), <String>['a', 'b']);
    });

    test('drops unreachable routes and repeated addresses', () {
      final ImageRoutePlan plan = planImageRoutes(
        local: <NetworkRoute, ProxyNodeResult?>{
          NetworkRoute.configured: result('p', '203.0.113.1', speed: 50),
          NetworkRoute.direct: result(
            'd',
            '203.0.113.9',
            status: ProxyNodeStatus.unreachable,
          ),
        },
        exits: exits,
        count: 8,
      );
      expect(plan.local, isEmpty);
      expect(plan.exits, hasLength(3));
    });

    test('gives untested local routes a chance', () {
      final ImageRoutePlan plan = planImageRoutes(
        local: <NetworkRoute, ProxyNodeResult?>{NetworkRoute.configured: null},
        exits: exits,
        count: 2,
      );
      expect(plan.local, <NetworkRoute>{NetworkRoute.configured});
      expect(plan.exits.single.node.name, 'a');
    });
  });

  group('adaptive concurrency', () {
    late DateTime now;
    late AdaptiveConcurrency concurrency;

    void window({int completed = 0, int failed = 0, int bytes = 1000}) {
      now = now.add(const Duration(seconds: 11));
      for (int i = 0; i < failed; i++) {
        concurrency.failed();
      }
      for (int i = 0; i < completed; i++) {
        concurrency.completed(bytes);
      }
    }

    setUp(() {
      now = DateTime.utc(2026);
      concurrency = AdaptiveConcurrency(now: () => now);
    });

    test('is inactive until started and after stopping', () {
      concurrency
        ..completed(1)
        ..rateLimited();
      expect(concurrency.limit, isNull);
      concurrency.start(maximum: 8, initial: 20);
      expect(concurrency.limit, 8);
      concurrency.stop();
      expect(concurrency.limit, isNull);
    });

    test('grows while faster, up to the maximum, then holds', () {
      concurrency.start(maximum: 6, initial: 4);
      window(completed: 3);
      expect(concurrency.limit, 5);
      window(completed: 3);
      expect(concurrency.limit, 5);
      window(completed: 3, bytes: 5000);
      expect(concurrency.limit, 6);
      window(completed: 3, bytes: 50000);
      expect(concurrency.limit, 6);
    });

    test('backs off on failures and at once on rate limits', () {
      concurrency.start(maximum: 16, initial: 12);
      window(failed: 3);
      expect(concurrency.limit, 9);
      concurrency.rateLimited();
      expect(concurrency.limit, 4);
      concurrency
        ..rateLimited()
        ..rateLimited();
      expect(concurrency.limit, 2);
    });
  });

  test('a daily claim belongs to one account and one UTC day', () {
    final DateTime late = DateTime.parse('2026-12-26T23:30:00-05:00');
    expect(ScheduleService.dawnClaimKey(7, late), '7:2026-12-27');
  });

  test('parallel routes are off by default and survive a restart', () {
    final NetworkSetting setting = NetworkSetting();
    expect(setting.routeConcurrency.value, 1);
    expect(setting.enableDomainFronting.value, isTrue);
    setting.routeConcurrency.value = 3;
    final NetworkSetting restored =
        NetworkSetting()..applyBeanConfig(setting.toConfigString());
    expect(restored.routeConcurrency.value, 3);
  });
}
