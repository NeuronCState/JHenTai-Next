import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/download/download_engine.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_runtime_store.dart';
import 'package:jhentai/src/service/proxy_core/proxy_exit_checker.dart';
import 'package:jhentai/src/service/proxy_core/proxy_subscription_service.dart';
import 'package:path/path.dart' as p;

const ProxyLane _lane0 = ProxyLane(
  index: 0,
  port: 1,
  username: 'u0',
  password: 'p0',
);
const ProxyLane _lane1 = ProxyLane(
  index: 1,
  port: 2,
  username: 'u1',
  password: 'p1',
);

ProxyNode _node(String name) => ProxyNode(name: name, type: 'Trojan');

ProxyNodeResult _usable(String name, String ip, int ms) => ProxyNodeResult(
  node: _node(name),
  status: ProxyNodeStatus.usable,
  exitIp: ip,
  latency: Duration(milliseconds: ms),
);

class _MemoryVault implements LanSecretStore {
  final Map<String, String> values = <String, String>{};

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String value) async => values[key] = value;

  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _FileEngine implements DownloadEngine {
  _FileEngine(this.bytes);

  final List<int> bytes;
  int starts = 0;

  @override
  DownloadHandle start(DownloadRequest request) {
    starts++;
    return _FileHandle(request.targetFile.writeAsBytes(bytes));
  }

  @override
  String get name => 'file';

  @override
  Future<bool> isAvailable() async => true;

  @override
  bool supports(DownloadRequest request) => true;

  @override
  Future<int> partialBytes(File targetFile) async => 0;

  @override
  Future<void> discardPartial(File targetFile) async {}

  @override
  Future<void> dispose() async {}
}

class _FileHandle implements DownloadHandle {
  _FileHandle(this.result);

  @override
  final Future<File> result;

  @override
  Stream<DownloadProgress> get progress =>
      const Stream<DownloadProgress>.empty();

  @override
  Future<void> pause() async {}

  @override
  Future<void> resume() async {}

  @override
  Future<void> cancel({bool keepPartial = false}) async {}
}

/// An HTTP proxy that answers every tunnelled request with [marker] itself.
Future<ServerSocket> _markerProxy(String marker) async {
  final ServerSocket server = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  server.listen((Socket socket) {
    final StringBuffer buffer = StringBuffer();
    bool tunnelled = false;
    socket.done.ignore();
    socket.listen((List<int> data) {
      buffer.write(latin1.decode(data));
      if (!buffer.toString().contains('\r\n\r\n')) {
        return;
      }
      buffer.clear();
      if (!tunnelled) {
        tunnelled = true;
        socket.write('HTTP/1.1 200 Connection established\r\n\r\n');
      } else {
        socket.write(
          'HTTP/1.1 200 OK\r\nContent-Length: ${marker.length}\r\n'
          'Connection: close\r\n\r\n$marker',
        );
        unawaited(socket.close());
      }
    }, onError: (Object _) {});
  });
  return server;
}

void main() {
  late Directory root;

  setUp(() async => root = await Directory.systemTemp.createTemp('jh-proxy-'));
  tearDown(() => root.delete(recursive: true));

  group('core configuration', () {
    test('binds every lane to its own group on loopback with credentials', () {
      final Map<String, Object> config = buildMihomoConfig(
        controllerPort: 9,
        secret: 's',
        lanes: const <ProxyLane>[_lane0, _lane1],
      );
      expect(config['external-controller'], '127.0.0.1:9');
      expect(config['secret'], 's');
      expect(config['allow-lan'], isFalse);
      expect(config['rules'], <String>['MATCH,REJECT']);
      final List<Object> listeners = config['listeners']! as List<Object>;
      expect(listeners, hasLength(2));
      for (int i = 0; i < 2; i++) {
        final Map<String, Object> listener =
            listeners[i] as Map<String, Object>;
        expect(listener['listen'], '127.0.0.1');
        expect(listener['proxy'], 'lane-$i');
        expect(listener['users'], <Object>[
          <String, Object>{'username': 'u$i', 'password': 'p$i'},
        ]);
      }
    });

    test('skips built-in entries that are not real proxies', () {
      final List<ProxyNode> nodes = parseProviderNodes(<String, Object>{
        'proxies': <Object>[
          <String, Object>{'name': 'a', 'type': 'Trojan'},
          <String, Object>{'name': 'a', 'type': 'Trojan'},
          <String, Object>{'name': 'COMPATIBLE', 'type': 'Compatible'},
          <String, Object>{'name': 'home', 'type': 'Direct'},
          'broken',
        ],
      });
      expect(nodes.map((ProxyNode n) => n.name), <String>['a']);
      expect(parseProviderNodes(null), isEmpty);
    });

    test('finds the physical interface behind a VPN on Linux', () {
      String? find(String used) => parseLinuxOutboundInterface(
        used: '1.1.1.1 dev $used table 2022 src 198.18.0.1 uid 1000 \n cache',
        defaults:
            'default dev tun0 scope link\n'
            'default via 192.168.1.1 dev wlan0 proto dhcp metric 600\n'
            'default via 192.168.1.1 dev eth0 proto dhcp metric 100\n',
        isTunnel: (String name) => name.startsWith('tun'),
      );
      expect(find('tun1'), 'eth0');
      expect(find('eth0'), isNull);
    });

    test('finds the physical interface behind a VPN on Windows', () {
      String? find(int used, List<int> physical) =>
          parseWindowsOutboundInterface(
            '\uFEFF${jsonEncode(<String, Object>{
              'used': used,
              'physical': physical,
              'routes': <Object>[
                <String, Object>{'index': 40, 'name': 'Meta', 'metric': 0},
                <String, Object>{'index': 9, 'name': 'WLAN', 'metric': 50},
                <String, Object>{'index': 7, 'name': '以太网', 'metric': 25},
              ],
            })}\r\n',
          );
      expect(find(40, <int>[7, 9]), '以太网');
      expect(find(7, <int>[7, 9]), isNull);
      // Hyper-V: the virtual switch has the route, the adapter has none.
      expect(find(40, <int>[12]), isNull);
    });

    test('a direct core has no nodes and is bound to the interface', () {
      final Map<String, Object> config = buildMihomoConfig(
        controllerPort: 1,
        secret: 's',
        lanes: const <ProxyLane>[_lane0],
        interfaceName: 'eth0',
        directOnly: true,
      );
      expect(config['interface-name'], 'eth0');
      expect(config.containsKey('proxy-providers'), isFalse);
      expect(((config['listeners']! as List).single as Map)['proxy'], 'DIRECT');
    });

    test('detects physical outbound interface when utun default route is active', () {
      const String withShadowrocket = '''
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            link#39            UCSg                utun4
default            192.168.31.1       UGScIg                en1
''';
      const String normal = '''
Routing tables

Internet:
Destination        Gateway            Flags               Netif Expire
default            192.168.31.1       UGScg                 en1
''';
      expect(parsePhysicalOutboundInterface(withShadowrocket), 'en1');
      expect(parsePhysicalOutboundInterface(normal), isNull);

      final Map<String, Object> config = buildMihomoConfig(
        controllerPort: 9090,
        secret: 's',
        lanes: const <ProxyLane>[_lane0],
        interfaceName: 'en1',
      );
      expect(config['interface-name'], 'en1');
      final Map<String, Object> dns = config['dns']! as Map<String, Object>;
      expect(dns['enable'], isTrue);
      expect(dns['proxy-server-nameserver'], isNotEmpty);
    });
  });

  group('exits', () {
    test('reads the trace answer', () {
      expect(parseTraceIp('fl=1\nip=203.0.113.7\nts=2\n'), '203.0.113.7');
      expect(parseTraceIp('ip=not-an-ip'), isNull);
      expect(parseTraceIp('<html></html>'), isNull);
    });

    test('keeps the fastest node per exit and merges an IPv6 /64', () {
      final List<ProxyNodeResult> exits = distinctExits(<ProxyNodeResult>[
        _usable('slow', '203.0.113.7', 300),
        _usable('fast', '203.0.113.7', 100),
        _usable('v6a', '2001:db8:0:1::1', 200),
        _usable('v6b', '2001:db8:0:1::2', 250),
        _usable('v6c', '2001:db8:0:2::1', 260),
        ProxyNodeResult(
          node: _node('blocked'),
          status: ProxyNodeStatus.blocked,
          exitIp: '203.0.113.8',
        ),
      ]);
      expect(exits.map((ProxyNodeResult r) => r.node.name), <String>[
        'fast',
        'v6a',
        'v6c',
      ]);
    });
  });

  group('ranking', () {
    ProxyNodeResult result(String name, {double? speed, int ms = 100}) =>
        ProxyNodeResult(
          node: _node(name),
          status: ProxyNodeStatus.usable,
          exitIp: '203.0.113.${name.codeUnitAt(0)}',
          latency: Duration(milliseconds: ms),
          bytesPerSecond: speed,
        );

    test('orders by speed, then by latency when it is unknown', () {
      expect(
        distinctExits(<ProxyNodeResult>[
          result('c', ms: 300),
          result('b', ms: 50),
          result('s', speed: 10, ms: 1),
          result('f', speed: 90, ms: 900),
        ]).map((ProxyNodeResult r) => r.node.name),
        <String>['f', 's', 'b', 'c'],
      );
    });

    test('weighs latency against speed', () {
      expect(
        distinctExits(<ProxyNodeResult>[
          result('l', speed: 6000000, ms: 2000),
          result('n', speed: 5000000, ms: 100),
        ]).map((ProxyNodeResult r) => r.node.name),
        <String>['n', 'l'],
      );
    });

    test('survives being saved', () {
      final ProxyNodeResult restored =
          ProxyNodeResult.fromJson(
            jsonDecode(jsonEncode(result('a', speed: 12.5).toJson())),
          )!;
      expect(restored.node.name, 'a');
      expect(restored.exitIp, '203.0.113.97');
      expect(restored.latency, const Duration(milliseconds: 100));
      expect(restored.bytesPerSecond, 12.5);
      expect(ProxyNodeResult.fromJson('a'), isNull);
      expect(ProxyNodeResult.fromJson(<String, Object>{}), isNull);
    });
  });

  group('checker', () {
    late HttpServer server;
    late String mode;

    setUp(() async {
      mode = 'ok';
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((HttpRequest request) async {
        expect(request.headers.value(HttpHeaders.cookieHeader), isNull);
        final HttpResponse response = request.response;
        if (request.uri.path == '/backup') {
          response.add(List<int>.filled(200000, 1));
        } else if (request.uri.path == '/speed' && mode == 'refused') {
          response.statusCode = HttpStatus.forbidden;
        } else if (request.uri.path == '/speed') {
          response.add(List<int>.filled(mode == 'tiny' ? 10 : 200000, 1));
        } else if (request.uri.path == '/cdn-cgi/trace') {
          response.write(mode == 'noTrace' ? '<html>' : 'ip=203.0.113.7\n');
        } else if (mode == 'forbidden') {
          response.statusCode = HttpStatus.forbidden;
        } else {
          response.write(
            mode == 'banned'
                ? 'Your IP address has been temporarily banned'
                : 'home',
          );
        }
        await response.close();
      });
    });

    tearDown(() => server.close(force: true));

    Future<List<ProxyNodeResult>> check({
      String? site,
      int nodes = 1,
      bool speed = false,
    }) async {
      final String local = 'http://127.0.0.1:${server.port}';
      final List<ProxyNodeResult> results = <ProxyNodeResult>[];
      await ProxyExitChecker(
        lanes: const <ProxyLane>[_lane0, _lane1],
        select: (ProxyLane _, ProxyNode _) async {},
        clientFactory: (_) => HttpClient(),
        site: site ?? local,
        exSite: local,
        fallbackTrace: '$local/cdn-cgi/trace',
        speedUrl: '$local/speed',
        fallbackSpeedUrl: mode == 'refused' ? '$local/backup' : '$local/speed',
        measureSpeed: speed,
        timeout: const Duration(seconds: 3),
      ).run(<ProxyNode>[
        for (int i = 0; i < nodes; i++) _node('n$i'),
      ], results.add);
      return results;
    }

    test('reports every node once with its exit', () async {
      final List<ProxyNodeResult> results = await check(nodes: 5);
      expect(results.map((ProxyNodeResult r) => r.node.name).toSet(), {
        'n0',
        'n1',
        'n2',
        'n3',
        'n4',
      });
      expect(results.first.status, ProxyNodeStatus.usable);
      expect(results.first.exitIp, '203.0.113.7');
      expect(results.first.exReachable, isTrue);
    });

    test('measures speed only when asked and with enough data', () async {
      expect((await check()).single.bytesPerSecond, isNull);
      expect((await check(speed: true)).single.bytesPerSecond, greaterThan(0));
      mode = 'tiny';
      expect((await check(speed: true)).single.bytesPerSecond, isNull);
      mode = 'refused';
      expect((await check(speed: true)).single.bytesPerSecond, greaterThan(0));
      // More nodes than downloads at once: all of them get their turn.
      expect(
        (await check(nodes: 6, speed: true)).every(
          (ProxyNodeResult r) => r.bytesPerSecond != null,
        ),
        isTrue,
      );
    });

    test('contacts a fronted host at its fixed address', () async {
      final ProxyNodeResult result = await ProxyExitChecker(
        lanes: const <ProxyLane>[],
        select: (_, _) async {},
        site: 'http://site.test:${server.port}',
        exSite: 'http://site.test:${server.port}',
        fallbackTrace: 'http://site.test:${server.port}/cdn-cgi/trace',
        addresses: const <String, String>{'site.test': '127.0.0.1'},
        timeout: const Duration(seconds: 3),
      ).probe(_node('local'), HttpClient());
      expect(result.status, ProxyNodeStatus.usable);
    });

    test('latencies are all known before speeds, tested side by side', () async {
      int open = 0;
      int most = 0;
      final HttpServer slow = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => slow.close(force: true));
      slow.listen((HttpRequest request) async {
        if (request.uri.path == '/') {
          most = ++open > most ? open : most;
          await Future<void>.delayed(const Duration(milliseconds: 200));
          open--;
        } else if (request.uri.path == '/speed') {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          request.response.add(List<int>.filled(64 * 1024, 0));
        } else {
          request.response.write('ip=203.0.113.7');
        }
        await request.response.close();
      });
      final String url = 'http://127.0.0.1:${slow.port}';
      final List<String> events = <String>[];
      await ProxyExitChecker(
        lanes: List<ProxyLane>.filled(16, _lane0),
        select: (_, _) async {},
        clientFactory: (_) => HttpClient(),
        site: url,
        exSite: url,
        speedUrl: '$url/speed',
        fallbackSpeedUrl: '$url/speed',
        measureSpeed: true,
      ).run(
        <ProxyNode>[for (int i = 0; i < 16; i++) _node('n$i')],
        (ProxyNodeResult r) {
          expect(r.bytesPerSecond, isNotNull);
          events.add('done');
        },
        onReached: (_) => events.add('reached'),
      );
      expect(most, greaterThan(8));
      expect(events.take(16), everyElement('reached'));
      expect(events.skip(16), List<String>.filled(16, 'done'));
    });

    test('cancelling ends lanes that wait for work', () async {
      final ProxyExitChecker checker = ProxyExitChecker(
        lanes: const <ProxyLane>[_lane0, _lane1],
        select: (_, ProxyNode node) =>
            node.name == 'stuck'
                ? Future<void>.delayed(const Duration(milliseconds: 300))
                : Future<void>.error('gone'),
        measureSpeed: true,
      );
      final List<ProxyNodeResult> results = <ProxyNodeResult>[];
      final Future<void> run = checker.run(<ProxyNode>[
        _node('stuck'),
        _node('gone'),
      ], results.add);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      checker.cancel();
      await run.timeout(const Duration(seconds: 5));
      expect(results.single.node.name, 'gone');
    });

    test('separates blocked, unknown and unreachable exits', () async {
      mode = 'banned';
      expect((await check()).single.status, ProxyNodeStatus.blocked);
      mode = 'forbidden';
      expect((await check()).single.status, ProxyNodeStatus.blocked);
      mode = 'noTrace';
      expect((await check()).single.status, ProxyNodeStatus.unknownExit);
      final ServerSocket closed = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = closed.port;
      await closed.close();
      expect(
        (await check(site: 'http://127.0.0.1:$port')).single.status,
        ProxyNodeStatus.unreachable,
      );
    });
  });

  group('runtime store', () {
    test('every desktop artifact has a checksum and mobile has none', () {
      for (final String os in <String>['macos', 'windows', 'linux']) {
        for (final String arch in <String>['arm64', 'x64']) {
          final MihomoArtifact artifact =
              selectMihomoArtifact(operatingSystem: os, architecture: arch)!;
          expect(artifact.sha256, hasLength(64));
          expect(artifact.isZip, os == 'windows');
        }
      }
      expect(
        selectMihomoArtifact(operatingSystem: 'ios', architecture: 'arm64'),
        isNull,
      );
    });

    test('unpacks once and removes the archive', () async {
      final List<int> archive = gzip.encode(utf8.encode('core'));
      final _FileEngine engine = _FileEngine(archive);
      final MihomoRuntimeStore store = MihomoRuntimeStore(
        rootDirectory: root,
        engine: engine,
        artifact: MihomoArtifact(
          fileName: 'core.gz',
          sizeBytes: archive.length,
          sha256: sha256.convert(archive).toString(),
        ),
      );
      final File executable = await store.ensureInstalled();
      expect(await executable.readAsString(), 'core');
      expect(await File(p.join(root.path, 'core.gz')).exists(), isFalse);
      await store.ensureInstalled();
      expect(engine.starts, 1);
    }, skip: Platform.isWindows);

    test('prefers bundled executable without triggering download', () async {
      final File bundled = File(p.join(root.path, 'bundled-mihomo'));
      await bundled.writeAsString('bundled');
      final _FileEngine engine = _FileEngine(const <int>[]);
      final MihomoRuntimeStore store = MihomoRuntimeStore(
        rootDirectory: Directory(p.join(root.path, 'downloads')),
        engine: engine,
        bundledExecutableOverride: bundled,
      );
      expect(await store.isInstalled(), isTrue);
      final File resolved = await store.ensureInstalled();
      expect(resolved.path, bundled.path);
      expect(engine.starts, 0);
    });
  });

  group('subscription import', () {
    late _MemoryVault vault;
    late ProxySubscriptionService service;

    setUp(() {
      vault = _MemoryVault();
      service = ProxySubscriptionService(vault: vault, dataDirectory: root);
    });

    test('rejects links that are not http(s)', () async {
      await service.importFrom('file:///etc/passwd');
      expect(service.error, ProxySubscriptionError.invalidUrl);
      expect(vault.values, isEmpty);
    });

    test('stores only a link that could be downloaded', () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      int status = HttpStatus.notFound;
      server.listen((HttpRequest request) async {
        request.response.statusCode = status;
        request.response.write('proxies: []');
        await request.response.close();
      });
      final String url = 'http://127.0.0.1:${server.port}/sub?token=secret';

      await service.importFrom(url);
      expect(service.error, ProxySubscriptionError.importFailed);
      expect(service.hasSubscription, isFalse);
      expect(vault.values, isEmpty);

      status = HttpStatus.ok;
      await service.importFrom(url);
      expect(service.error, isNull);
      expect(service.host, '127.0.0.1');
      expect(service.isBusy, isFalse);
      expect(vault.values, hasLength(2));

      await service.remove();
      expect(service.hasSubscription, isFalse);
      expect(service.subscriptionUrl, isNull);
      expect(vault.values, isEmpty);
    });

    test('keeps existing subscription and exits when new import fails', () async {
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => server.close(force: true));
      int status = HttpStatus.ok;
      server.listen((HttpRequest request) async {
        request.response.statusCode = status;
        request.response.write('proxies: []');
        await request.response.close();
      });
      final String goodUrl = 'http://127.0.0.1:${server.port}/good';
      final String badUrl = 'http://127.0.0.1:${server.port}/bad';

      await service.importFrom(goodUrl);
      expect(service.subscriptionUrl, goodUrl);
      service.exits = <ProxyNodeResult>[_usable('n1', '1.1.1.1', 100)];

      status = HttpStatus.notFound;
      await service.importFrom(badUrl);
      expect(service.error, ProxySubscriptionError.importFailed);
      expect(service.subscriptionUrl, goodUrl);
      expect(service.host, '127.0.0.1');
      expect(service.exits, hasLength(1));

      final ProxySubscriptionService reloaded = ProxySubscriptionService(
        vault: vault,
        dataDirectory: root,
      );
      await reloaded.load();
      expect(reloaded.subscriptionUrl, goodUrl);
    });
  });

  // MIHOMO_BIN=/path/to/mihomo flutter test test/proxy_subscription_test.dart
  final String? binary = Platform.environment['MIHOMO_BIN'];
  test(
    'the real core sends each lane through its own node',
    () async {
      final ServerSocket a = await _markerProxy('A');
      final ServerSocket b = await _markerProxy('B');
      addTearDown(a.close);
      addTearDown(b.close);
      final Directory run = Directory(p.join(root.path, 'run'));
      final MihomoCore core = await MihomoCore.start(
        executable: File(binary!),
        runtimeDirectory: run,
        subscription: jsonEncode(<String, Object>{
          'proxies': <Object>[
            for (final (String, int) node in <(String, int)>[
              ('a', a.port),
              ('b', b.port),
            ])
              <String, Object>{
                'name': node.$1,
                'type': 'http',
                'server': '127.0.0.1',
                'port': node.$2,
              },
          ],
        }),
        laneCount: 2,
      );
      addTearDown(core.stop);

      Future<String> fetch(ProxyLane lane) async {
        final HttpClient client = lane.createClient();
        try {
          final HttpClientRequest request = await client.getUrl(
            Uri.parse('http://example.test/'),
          );
          return await utf8.decoder.bind(await request.close()).join();
        } finally {
          client.close(force: true);
        }
      }

      final ProxyNode nodeA = core.nodes.firstWhere((n) => n.name == 'a');
      final ProxyNode nodeB = core.nodes.firstWhere((n) => n.name == 'b');
      await core.select(core.lanes[0], nodeA);
      await core.select(core.lanes[1], nodeB);
      expect(
        await Future.wait(<Future<String>>[
          fetch(core.lanes[0]),
          fetch(core.lanes[1]),
        ]),
        <String>['A', 'B'],
      );
      await core.select(core.lanes[0], nodeB);
      expect(await fetch(core.lanes[0]), 'B');

      await core.stop();
      expect(core.isRunning, isFalse);
      expect(await run.exists(), isFalse);
    },
    skip: binary == null ? 'set MIHOMO_BIN to run' : false,
  );
}
