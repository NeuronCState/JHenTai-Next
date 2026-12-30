import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/network/physical_network.dart';
import 'package:jhentai/src/network/adaptive_concurrency.dart';
import 'package:jhentai/src/network/eh_ip_provider.dart';
import 'package:jhentai/src/network/fronted_certificate_verifier.dart';
import 'package:jhentai/src/network/fronted_ip_resolver.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/image_route_service.dart';
import 'package:jhentai/src/network/route_race.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart';
import 'package:jhentai/src/service/proxy_core/proxy_exit_checker.dart';
import 'package:jhentai/src/service/proxy_core/proxy_subscription_service.dart';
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
  test('reads only addresses from a DNS answer', () {
    expect(
      parseDnsAnswer(
        '{"Status":0,"Answer":[{"type":5,"data":"cdn.example."},'
        '{"type":1,"data":"203.0.113.7"},{"type":28,"data":"2001:db8::1"}]}',
      ).map((InternetAddress a) => a.address),
      <String>['203.0.113.7'],
    );
    expect(parseDnsAnswer('{"Status":3}'), isEmpty);
  });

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
      String? ip, {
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

    test('never uses a route next to others without knowing its address', () {
      ImageRoutePlan planFor(
        ProxyNodeResult? configured,
        ProxyNodeResult? direct,
        List<ProxyNodeResult> exits,
      ) => planImageRoutes(
        local: <NetworkRoute, ProxyNodeResult?>{
          NetworkRoute.configured: configured,
          NetworkRoute.direct: direct,
        },
        exits: exits,
        count: 4,
      );
      final ProxyNodeResult unknown = result(
        'u',
        null,
        speed: 9000,
        status: ProxyNodeStatus.unknownExit,
      );

      ImageRoutePlan plan = planFor(unknown, null, exits);
      expect(plan.local, isEmpty);
      expect(plan.exits, hasLength(3));

      // Nothing better: exactly one of them, never both.
      plan = planFor(null, null, const <ProxyNodeResult>[]);
      expect(plan.local, <NetworkRoute>{NetworkRoute.configured});
      plan = planFor(null, unknown, const <ProxyNodeResult>[]);
      expect(plan.local, <NetworkRoute>{NetworkRoute.direct});
    });

    test('uses one address once, whether local or a node', () {
      final ImageRoutePlan plan = planImageRoutes(
        local: <NetworkRoute, ProxyNodeResult?>{
          NetworkRoute.configured: result('p', '203.0.113.1', speed: 2000),
          NetworkRoute.direct: result('d', '203.0.113.1', speed: 50),
        },
        exits: exits,
        count: 4,
      );
      expect(plan.local, <NetworkRoute>{NetworkRoute.configured});
      expect(plan.exits.map((e) => e.node.name), <String>['b', 'c']);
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

  test('fronting is turned on once for older settings, then left alone', () {
    final NetworkSetting setting = NetworkSetting();
    final Map<String, dynamic> old =
        jsonDecode(setting.toConfigString()) as Map<String, dynamic>
          ..['enableDomainFronting'] = false
          ..remove('frontingOnByDefault');
    setting.applyBeanConfig(jsonEncode(old));
    expect(setting.enableDomainFronting.value, isTrue);

    setting.enableDomainFronting.value = false;
    final NetworkSetting restored =
        NetworkSetting()..applyBeanConfig(setting.toConfigString());
    expect(restored.enableDomainFronting.value, isFalse);
  });

  group('route race', () {
    final Uri node = Uri.parse('https://node.hath.network/image');
    const Duration hedge = Duration(milliseconds: 2500);
    late List<RouteAttempt> attempts;
    late List<Completer<String>> answers;
    late NetworkRouteSelector selector;
    int restarts = 0;

    RouteRace<String> race({Duration? hedgeAfter, CancelToken? token}) {
      attempts = <RouteAttempt>[];
      answers = <Completer<String>>[];
      restarts = 0;
      selector = NetworkRouteSelector(
        routesFor:
            (_, __) => <NetworkRoute>[
              for (int i = 0; i < 4; i++) NetworkRoute.lane(i),
            ],
      );
      return RouteRace<String>(
        selector: selector,
        uri: node,
        hedgeAfter: hedgeAfter,
        cancelToken: token,
        onRestart: () => restarts++,
        send: (RouteAttempt attempt) {
          attempts.add(attempt);
          final Completer<String> answer = Completer<String>();
          answers.add(answer);
          attempt.cancelToken.whenCancel.then((DioException error) {
            if (!answer.isCompleted) {
              answer.completeError(error);
            }
          });
          return answer.future;
        },
      );
    }

    test('asks a second route when the first is silent', () {
      fakeAsync((FakeAsync clock) {
        String? result;
        race(hedgeAfter: hedge).run().then((String v) => result = v);
        clock.elapse(const Duration(seconds: 2));
        expect(attempts, hasLength(1));
        clock.elapse(const Duration(seconds: 1));
        expect(attempts, hasLength(2));
        expect(attempts[1].route, isNot(attempts[0].route));

        // The first to answer goes on alone.
        attempts[1].onProgress(1000, 2000);
        clock.flushMicrotasks();
        expect(attempts[0].cancelToken.isCancelled, isTrue);
        answers[1].complete('second');
        clock.flushMicrotasks();
        expect(result, 'second');
        clock.elapse(const Duration(minutes: 1));
        expect(attempts, hasLength(2));
      });
    });

    test('leaves an answering route alone', () {
      fakeAsync((FakeAsync clock) {
        race(hedgeAfter: hedge).run().ignore();
        attempts[0].onProgress(500 * 1000, 900 * 1000);
        clock.elapse(const Duration(seconds: 4));
        expect(attempts, hasLength(1));
        answers[0].complete('first');
        clock.flushMicrotasks();
        expect(clock.pendingTimers, isEmpty);
      });
    });

    test('replaces a crawling transfer, whichever is done first wins', () {
      fakeAsync((FakeAsync clock) {
        String? result;
        race().run().then((String v) => result = v);
        attempts[0].onProgress(100 * 1000, 3000 * 1000);
        clock.elapse(const Duration(seconds: 6));
        expect(attempts, hasLength(2));
        attempts[1].onProgress(1000, 3000 * 1000);
        expect(attempts[0].cancelToken.isCancelled, isFalse);
        answers[1].complete('second');
        clock.flushMicrotasks();
        expect(result, 'second');
        expect(attempts[0].cancelToken.isCancelled, isTrue);
      });
    });

    test('does not replace a slow transfer that is almost done', () {
      fakeAsync((FakeAsync clock) {
        race().run().ignore();
        attempts[0].onProgress(100 * 1000, 150 * 1000);
        clock.elapse(const Duration(seconds: 6));
        expect(attempts, hasLength(1));
        answers[0].complete('first');
        clock.flushMicrotasks();
      });
    });

    test('moves on after failures, up to three routes', () {
      fakeAsync((FakeAsync clock) {
        Object? error;
        race().run().then<void>((_) {}, onError: (Object e) => error = e);
        for (int i = 0; i < 3; i++) {
          expect(attempts, hasLength(i + 1));
          expect(error, isNull);
          answers[i].completeError(_error(DioExceptionType.connectionTimeout));
          clock.flushMicrotasks();
        }
        expect(attempts, hasLength(3));
        expect(restarts, 2);
        expect(error, isA<DioException>());
      });
    });

    test('an answered refusal ends it, and so does cancelling', () {
      fakeAsync((FakeAsync clock) {
        Object? error;
        race(
          hedgeAfter: hedge,
        ).run().then<void>((_) {}, onError: (Object e) => error = e);
        clock.elapse(const Duration(seconds: 3));
        answers[0].completeError(_error(DioExceptionType.badResponse));
        clock.flushMicrotasks();
        expect((error! as DioException).type, DioExceptionType.badResponse);
        expect(attempts[1].cancelToken.isCancelled, isTrue);

        error = null;
        final CancelToken token = CancelToken();
        race(
          token: token,
        ).run().then<void>((_) {}, onError: (Object e) => error = e);
        token.cancel();
        clock.flushMicrotasks();
        expect((error! as DioException).type, DioExceptionType.cancel);
        expect(attempts, hasLength(1));
      });
    });

    test('only one attempt can claim the result', () {
      fakeAsync((FakeAsync clock) {
        race(hedgeAfter: hedge).run().ignore();
        clock.elapse(const Duration(seconds: 3));
        expect(attempts[1].claim(), isTrue);
        expect(attempts[0].claim(), isFalse);
        answers[1].complete('second');
        clock.flushMicrotasks();
      });
    });
  });

  group('ImageRouteService auto-demotion', () {
    test('demotes failing, stalled, and consistently slow exits then recovers', () {
      final service = ImageRouteService();
      final DateTime t0 = DateTime(2026, 12, 29, 16, 0);

      // Single fast success resets streak.
      service.recordLaneOutcome(
        'node-a',
        ok: false,
        elapsed: const Duration(seconds: 2),
        now: t0,
        replan: false,
      );
      expect(service.isDemoted('node-a', now: t0), isFalse);
      service.recordLaneOutcome(
        'node-a',
        ok: true,
        elapsed: const Duration(seconds: 1),
        now: t0,
        replan: false,
      );
      service.recordLaneOutcome(
        'node-a',
        ok: false,
        elapsed: const Duration(seconds: 2),
        now: t0,
        replan: false,
      );
      expect(service.isDemoted('node-a', now: t0), isFalse);

      // Second consecutive failure demotes immediately.
      service.recordLaneOutcome(
        'node-a',
        ok: false,
        elapsed: const Duration(seconds: 2),
        now: t0,
        replan: false,
      );
      expect(service.isDemoted('node-a', now: t0), isTrue);

      // Single severe stall (>= 10s failure) demotes immediately.
      service.recordLaneOutcome(
        'node-b',
        ok: false,
        elapsed: const Duration(seconds: 12),
        now: t0,
        replan: false,
      );
      expect(service.isDemoted('node-b', now: t0), isTrue);

      // Three consecutive slow images (>= 3.5s) demote.
      for (int i = 0; i < 2; i++) {
        service.recordLaneOutcome(
          'node-c',
          ok: true,
          elapsed: const Duration(milliseconds: 4200),
          now: t0,
          replan: false,
        );
        expect(service.isDemoted('node-c', now: t0), isFalse);
      }
      service.recordLaneOutcome(
        'node-c',
        ok: true,
        elapsed: const Duration(milliseconds: 4200),
        now: t0,
        replan: false,
      );
      expect(service.isDemoted('node-c', now: t0), isTrue);

      // After cooldown expires, node recovers automatically.
      final DateTime afterCooldown = t0.add(
        ImageRouteService.demoteCooldown + const Duration(seconds: 1),
      );
      expect(service.isDemoted('node-a', now: afterCooldown), isFalse);
      expect(service.isDemoted('node-b', now: afterCooldown), isFalse);
      expect(service.isDemoted('node-c', now: afterCooldown), isFalse);
    });

    test('reportExitBanned demotes immediately for banCooldown', () {
      final service = ImageRouteService();
      final DateTime t0 = DateTime(2026, 12, 29, 23, 0);

      expect(
        service.reportExitBanned('🇭🇰 香港负载均衡', now: t0, replan: false),
        isTrue,
      );
      expect(service.isDemoted('🇭🇰 香港负载均衡', now: t0), isTrue);
      // Reporting an already-banned node returns false.
      expect(
        service.reportExitBanned('🇭🇰 香港负载均衡', now: t0, replan: false),
        isFalse,
      );
      expect(
        service.isDemoted(
          '🇭🇰 香港负载均衡',
          now: t0.add(ImageRouteService.banCooldown - const Duration(seconds: 1)),
        ),
        isTrue,
      );
      expect(
        service.isDemoted(
          '🇭🇰 香港负载均衡',
          now: t0.add(ImageRouteService.banCooldown + const Duration(seconds: 1)),
        ),
        isFalse,
      );
    });
  });

  group('load-balanced node deprioritization', () {
    test('isLoadBalancedNodeName matches load-balanced and auto groups only', () {
      expect(isLoadBalancedNodeName('🇭🇰 香港负载均衡'), isTrue);
      expect(isLoadBalancedNodeName('🇸🇬 新加坡负载均衡'), isTrue);
      expect(isLoadBalancedNodeName('HK-LB-01'), isTrue);
      expect(isLoadBalancedNodeName('Auto Select'), isTrue);
      expect(isLoadBalancedNodeName('URL-Test'), isTrue);

      expect(isLoadBalancedNodeName('🇸🇬 新加坡原生'), isFalse);
      expect(isLoadBalancedNodeName('🇯🇵 日本原生'), isFalse);
      expect(isLoadBalancedNodeName('Albania'), isFalse);
      expect(isLoadBalancedNodeName('🇨🇦 加拿大'), isFalse);
    });

    test('assignProxyLanes prefers non-LB node on lane-0 and swaps cleanly', () {
      // Initial assignment puts fastest non-LB node on lane-0, keeping LB on lane-1.
      final Map<int, String> initial = assignProxyLanes(
        current: const <int, String>{},
        wantedNames: const <String>[
          '🇭🇰 香港负载均衡',
          '🇸🇬 新加坡原生',
          '🇯🇵 日本原生',
        ],
        maxLanes: 8,
      );
      expect(initial[0], '🇸🇬 新加坡原生');
      expect(initial[1], '🇭🇰 香港负载均衡');
      expect(initial[2], '🇯🇵 日本原生');

      // When lane-0 is removed (banned), promotes next non-LB node to lane-0.
      final Map<int, String> afterBan = assignProxyLanes(
        current: initial,
        wantedNames: const <String>['🇭🇰 香港负载均衡', '🇯🇵 日本原生'],
        maxLanes: 8,
      );
      expect(afterBan[0], '🇯🇵 日本原生');
      expect(afterBan[1], '🇭🇰 香港负载均衡');

      // When lane-0 is banned and a reserve non-LB node enters, promotes it to lane-0.
      final Map<int, String> afterBanWithReserve = assignProxyLanes(
        current: const <int, String>{
          0: '🇭🇰 香港负载均衡',
          1: '🇸🇬 新加坡负载均衡',
        },
        wantedNames: const <String>[
          '🇭🇰 香港负载均衡',
          '🇸🇬 新加坡负载均衡',
          '🇨🇦 加拿大',
        ],
        maxLanes: 8,
      );
      expect(afterBanWithReserve[0], '🇨🇦 加拿大');
      expect(afterBanWithReserve[1], '🇸🇬 新加坡负载均衡');
      expect(afterBanWithReserve[2], '🇭🇰 香港负载均衡');

      // Does not churn lane-0 when it already holds a non-LB node.
      final Map<int, String> stable = assignProxyLanes(
        current: const <int, String>{
          0: '🇯🇵 日本原生',
          1: '🇭🇰 香港负载均衡',
        },
        wantedNames: const <String>[
          '🇸🇬 新加坡原生',
          '🇯🇵 日本原生',
          '🇭🇰 香港负载均衡',
        ],
        maxLanes: 8,
      );
      expect(stable[0], '🇯🇵 日本原生');
      expect(stable[1], '🇭🇰 香港负载均衡');
      expect(stable[2], '🇸🇬 新加坡原生');

      // Falls back gracefully when all nodes are LB.
      final Map<int, String> allLb = assignProxyLanes(
        current: const <int, String>{},
        wantedNames: const <String>['🇭🇰 香港负载均衡', '🇸🇬 新加坡负载均衡'],
        maxLanes: 8,
      );
      expect(allLb[0], '🇭🇰 香港负载均衡');
      expect(allLb[1], '🇸🇬 新加坡负载均衡');
    });
  });

  group('fronted IP auto-correction', () {
    test('isValidPublicFrontingIpv4 rejects FakeIP, private, and invalid addresses', () {
      expect(isValidPublicFrontingIpv4('95.211.142.153'), isTrue);
      expect(isValidPublicFrontingIpv4('85.17.247.144'), isTrue);
      expect(isValidPublicFrontingIpv4('172.66.132.196'), isTrue);

      expect(isValidPublicFrontingIpv4('198.18.0.118'), isFalse);
      expect(isValidPublicFrontingIpv4('198.19.255.1'), isFalse);
      expect(isValidPublicFrontingIpv4('192.168.1.1'), isFalse);
      expect(isValidPublicFrontingIpv4('10.0.0.1'), isFalse);
      expect(isValidPublicFrontingIpv4('172.16.0.1'), isFalse);
      expect(isValidPublicFrontingIpv4('127.0.0.1'), isFalse);
      expect(isValidPublicFrontingIpv4('0.0.0.0'), isFalse);
      expect(isValidPublicFrontingIpv4('224.0.0.1'), isFalse);
      expect(isValidPublicFrontingIpv4('not-an-ip'), isFalse);
      expect(isValidPublicFrontingIpv4('2606:4700::1'), isFalse);
    });

    test('parseDohJsonAddresses parses A records and filters invalid or duplicate IPs', () {
      const String body = '''
      {
        "Status": 0,
        "Answer": [
          {"name": "upld.e-hentai.org.", "type": 5, "data": "alias.example."},
          {"name": "upld.e-hentai.org.", "type": 1, "data": "198.18.0.118"},
          {"name": "upld.e-hentai.org.", "type": 1, "data": "95.211.142.153"},
          {"name": "upld.e-hentai.org.", "type": 1, "data": "95.211.142.153"},
          {"name": "upld.e-hentai.org.", "type": 1, "data": "85.17.247.144"}
        ]
      }
      ''';
      expect(
        parseDohJsonAddresses(body),
        <String>['95.211.142.153', '85.17.247.144'],
      );
      expect(parseDohJsonAddresses('invalid json'), isEmpty);
    });

    test('FrontedIpAutoUpdater verifies TLS, persists, respects cooldown, and protects exhentai origins', () async {
      final RoundRobinIpProvider provider = RoundRobinIpProvider(
        NetworkSetting.host2IPs,
      );
      final FrontedCertificateVerifier verifier = FrontedCertificateVerifier(
        <String, Set<String>>{},
      );
      String? persistedJson;
      int queryCount = 0;
      DateTime clock = DateTime(2026, 12, 30, 8, 0);

      final FrontedIpAutoUpdater updater = FrontedIpAutoUpdater(
        onHostIpsUpdated: (String host, List<String> ips) {
          provider.updateHostIps(host, ips);
          verifier.registerHostIps(host, ips);
        },
        queryIps: (String host) async {
          queryCount++;
          if (host == 'exhentai.org') {
            return <String>['104.21.56.202', '172.67.187.219'];
          }
          return <String>['198.18.0.10', '95.211.142.153', '1.2.3.4'];
        },
        verifyIp: (String host, String ip) async => ip != '1.2.3.4',
        readPersisted: () async => persistedJson,
        writePersisted: (String json) async => persistedJson = json,
        now: () => clock,
      );

      final List<String> updated = await updater.refreshHost('upld.e-hentai.org');
      expect(updated, <String>['95.211.142.153']);
      expect(provider.currentIps('upld.e-hentai.org'), <String>['95.211.142.153']);
      expect(persistedJson, isNotNull);

      // Cooldown prevents immediate re-query.
      expect(await updater.refreshHost('upld.e-hentai.org'), isEmpty);
      expect(queryCount, 1);

      // exhentai.org preserves built-in direct origin IPs ahead of verified DoH IPs.
      final List<String> exUpdated = await updater.refreshHost('exhentai.org');
      final List<String> origin = NetworkSetting.host2IPs['exhentai.org']!;
      expect(exUpdated.take(origin.length).toList(), origin);
      expect(exUpdated, containsAll(<String>['104.21.56.202', '172.67.187.219']));

      // Persisted overrides reload into a fresh provider.
      final RoundRobinIpProvider reloadedProvider = RoundRobinIpProvider(
        NetworkSetting.host2IPs,
      );
      final FrontedIpAutoUpdater reloadedUpdater = FrontedIpAutoUpdater(
        onHostIpsUpdated: reloadedProvider.updateHostIps,
        readPersisted: () async => persistedJson,
      );
      await reloadedUpdater.loadPersisted();
      expect(
        reloadedProvider.currentIps('upld.e-hentai.org'),
        <String>['95.211.142.153'],
      );
    });
  });
}
