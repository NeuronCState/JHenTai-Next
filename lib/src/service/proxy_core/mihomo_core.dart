import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:path/path.dart' as p;

import '../../utils/proxy_util.dart';
import '../engine/download/download_http.dart';
import '../engine/download/download_proxy.dart';
import '../log.dart';
import 'outbound_interface.dart';

export 'outbound_interface.dart';

enum ProxyCoreFailure { startFailed, noNodes, api }

/// Never carries subscription content, credentials or core output.
class ProxyCoreException implements Exception {
  const ProxyCoreException(this.failure);

  final ProxyCoreFailure failure;

  @override
  String toString() => 'ProxyCoreException(${failure.name})';
}

class ProxyNode {
  const ProxyNode({required this.name, required this.type});

  final String name;
  final String type;
}

/// One local port whose traffic always leaves through the node selected for it.
class ProxyLane {
  const ProxyLane({
    required this.index,
    required this.port,
    required this.username,
    required this.password,
  });

  final int index;
  final int port;
  final String username;
  final String password;

  String get group => 'lane-$index';

  /// A client must not outlive a node switch: its pooled tunnels would keep
  /// using the previous node.
  HttpClient createClient() =>
      createDownloadHttpClient(
          DownloadProxy.http(
            '127.0.0.1:$port',
            username: username,
            password: password,
          ),
        )
        ..autoUncompress = true
        ..connectionTimeout = const Duration(seconds: 10);
}

const String _providerName = 'subscription';
const String _subscriptionFile = 'subscription.txt';

/// Entries that would leave through this device's own address or go nowhere.
const Set<String> _nonProxyTypes = <String>{
  'direct',
  'reject',
  'rejectdrop',
  'compatible',
  'pass',
  'dns',
};

/// The core reads YAML, of which JSON is a subset, so nothing needs escaping.
/// With [directOnly] there are no nodes: lanes leave through [interfaceName].
Map<String, Object> buildMihomoConfig({
  required int controllerPort,
  required String secret,
  required List<ProxyLane> lanes,
  String? interfaceName,
  bool directOnly = false,
}) => <String, Object>{
  'mode': 'rule',
  'log-level': 'silent',
  'allow-lan': false,
  'bind-address': '127.0.0.1',
  'external-controller': '127.0.0.1:$controllerPort',
  'secret': secret,
  'find-process-mode': 'off',
  'geo-auto-update': false,
  if (interfaceName != null && interfaceName.isNotEmpty) ...<String, Object>{
    // Bind mihomo outbound sockets to the physical NIC to bypass macOS utun
    // (e.g. Shadowrocket) and resolve real server IPs instead of Fake-IP.
    'interface-name': interfaceName,
    'dns': <String, Object>{
      'enable': true,
      'enhanced-mode': 'normal',
      'default-nameserver': <String>['223.5.5.5', '119.29.29.29', '1.1.1.1'],
      'nameserver': <String>[
        // Encrypted: plain answers for these sites may be forged on the way.
        'https://223.5.5.5/dns-query',
        'https://1.12.12.12/dns-query',
      ],
      'proxy-server-nameserver': <String>['223.5.5.5', '119.29.29.29'],
    },
  },
  'profile': <String, Object>{'store-selected': false, 'store-fake-ip': false},
  if (!directOnly) ...<String, Object>{
    'proxy-providers': <String, Object>{
      _providerName: <String, Object>{
        'type': 'file',
        'path': './$_subscriptionFile',
        'health-check': <String, Object>{'enable': false},
      },
    },
    'proxy-groups': <Object>[
      for (final ProxyLane lane in lanes)
        <String, Object>{
          'name': lane.group,
          'type': 'select',
          'use': <String>[_providerName],
        },
    ],
  },
  'listeners': <Object>[
    for (final ProxyLane lane in lanes)
      <String, Object>{
        'name': 'in-${lane.index}',
        'type': 'mixed',
        'listen': '127.0.0.1',
        'port': lane.port,
        'udp': false,
        'proxy': directOnly ? 'DIRECT' : lane.group,
        'users': <Object>[
          <String, Object>{
            'username': lane.username,
            'password': lane.password,
          },
        ],
      },
  ],
  // Anything not bound to a lane is refused instead of leaking out directly.
  'rules': <String>['MATCH,REJECT'],
};

/// The selectable nodes in a `GET /providers/proxies/{name}` answer.
List<ProxyNode> parseProviderNodes(Object? json) {
  final Object? proxies = json is Map ? json['proxies'] : null;
  final Map<String, ProxyNode> nodes = <String, ProxyNode>{};
  for (final Object? item in proxies is List ? proxies : const <Object?>[]) {
    final Object? name = item is Map ? item['name'] : null;
    final Object? type = item is Map ? item['type'] : null;
    if (name is String &&
        type is String &&
        name.isNotEmpty &&
        !_nonProxyTypes.contains(type.toLowerCase())) {
      nodes[name] = ProxyNode(name: name, type: type);
    }
  }
  return nodes.values.toList();
}

/// A running mihomo child process that listens on loopback only.
class MihomoCore {
  MihomoCore._(this._process, this._api, this._directory, this.lanes) {
    unawaited(_process.exitCode.then<void>((_) => _exited = true));
  }

  final Process _process;
  final _ControllerApi _api;
  final Directory _directory;
  final List<ProxyLane> lanes;
  List<ProxyNode> nodes = const <ProxyNode>[];
  bool _exited = false;

  bool get isRunning => !_exited;

  Future<void> get done => _process.exitCode.then<void>((_) {});

  static Future<MihomoCore> start({
    required File executable,
    required Directory runtimeDirectory,
    required String subscription,
    int laneCount = 4,
  }) async => _start(
    executable: executable,
    runtimeDirectory: runtimeDirectory,
    subscription: subscription,
    laneCount: laneCount,
    interfaceName: await detectPhysicalOutboundInterface(),
  );

  /// A core without nodes, whose only lane goes past a VPN by leaving through
  /// [interfaceName].
  static Future<MihomoCore> startDirect({
    required File executable,
    required Directory runtimeDirectory,
    required String interfaceName,
  }) => _start(
    executable: executable,
    runtimeDirectory: runtimeDirectory,
    subscription: null,
    laneCount: 1,
    interfaceName: interfaceName,
  );

  static Future<MihomoCore> _start({
    required File executable,
    required Directory runtimeDirectory,
    required String? subscription,
    required int laneCount,
    required String? interfaceName,
  }) async {
    await reclaim(runtimeDirectory);
    await runtimeDirectory.create(recursive: true);
    if (!Platform.isWindows) {
      final ProcessResult chmod = await Process.run('chmod', <String>[
        '700',
        runtimeDirectory.path,
      ]);
      if (chmod.exitCode != 0) {
        throw const ProxyCoreException(ProxyCoreFailure.startFailed);
      }
    }

    final List<int> ports = await _freePorts(laneCount + 1);
    final String secret = _randomHex();
    final List<ProxyLane> lanes = <ProxyLane>[
      for (int i = 0; i < laneCount; i++)
        ProxyLane(
          index: i,
          port: ports[i + 1],
          username: _randomHex(),
          password: _randomHex(),
        ),
    ];
    final _ControllerApi api = _ControllerApi(ports.first, secret);
    Process? process;
    try {
      if (subscription != null) {
        await File(
          p.join(runtimeDirectory.path, _subscriptionFile),
        ).writeAsString(subscription, flush: true);
      }
      final File config = File(p.join(runtimeDirectory.path, 'config.yaml'));
      await config.writeAsString(
        jsonEncode(
          buildMihomoConfig(
            controllerPort: ports.first,
            secret: secret,
            lanes: lanes,
            interfaceName: interfaceName,
            directOnly: subscription == null,
          ),
        ),
        flush: true,
      );
      final Map<String, String> env = Map<String, String>.from(
        Platform.environment,
      )..removeWhere((String key, String _) {
        final String lower = key.toLowerCase();
        return lower == 'http_proxy' ||
            lower == 'https_proxy' ||
            lower == 'all_proxy';
      });
      process = await Process.start(
        executable.path,
        <String>['-d', runtimeDirectory.path, '-f', config.path],
        environment: env,
        includeParentEnvironment: false,
      );
      // Drained so a full pipe cannot block it; the output may name servers.
      unawaited(process.stdout.drain<void>());
      unawaited(process.stderr.drain<void>());
      await _sessionFile(runtimeDirectory).writeAsString(
        jsonEncode(<String, Object>{
          'pid': process.pid,
          'port': ports.first,
          'secret': secret,
        }),
        flush: true,
      );
      final MihomoCore core = MihomoCore._(
        process,
        api,
        runtimeDirectory,
        lanes,
      );
      if (subscription == null) {
        await core._waitForAnswer();
      } else {
        core.nodes = await core._waitForNodes();
      }
      log.info(
        '[Route] mihomo started: interface=${interfaceName ?? 'auto'}, nodes=${core.nodes.length}',
      );
      return core;
    } on Object catch (error) {
      api.close();
      if (process != null) {
        await _terminate(process);
      }
      await _deleteQuietly(runtimeDirectory);
      if (error is ProxyCoreException) {
        rethrow;
      }
      throw const ProxyCoreException(ProxyCoreFailure.startFailed);
    }
  }

  /// Stops a core left behind by a crash. The process id alone could belong to
  /// another program by now, so it must first answer with our own secret.
  static Future<void> reclaim(Directory runtimeDirectory) async {
    try {
      final File session = _sessionFile(runtimeDirectory);
      if (await session.exists()) {
        final Map<String, dynamic> record =
            jsonDecode(await session.readAsString()) as Map<String, dynamic>;
        final _ControllerApi api = _ControllerApi(
          record['port'] as int,
          record['secret'] as String,
        );
        try {
          final Object? version = await api.get(<String>['version']);
          if (version is Map && version['version'] is String) {
            Process.killPid(record['pid'] as int, ProcessSignal.sigkill);
          }
        } finally {
          api.close();
        }
      }
    } on Object {
      // Nothing answered: the previous core is gone.
    }
    await _deleteQuietly(runtimeDirectory);
  }

  Future<void> select(ProxyLane lane, ProxyNode node) =>
      _api.put(<String>['proxies', lane.group], <String, String>{
        'name': node.name,
      });

  Future<void> stop() async {
    _api.close();
    await _terminate(_process);
    await _deleteQuietly(_directory);
  }

  Future<void> _waitForAnswer() async {
    final Stopwatch total = Stopwatch()..start();
    while (total.elapsed < const Duration(seconds: 10) && !_exited) {
      try {
        await _api.get(<String>['version']);
        return;
      } on Object {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    throw const ProxyCoreException(ProxyCoreFailure.startFailed);
  }

  Future<List<ProxyNode>> _waitForNodes() async {
    final Stopwatch total = Stopwatch()..start();
    final Stopwatch answering = Stopwatch();
    while (total.elapsed < const Duration(seconds: 20)) {
      if (_exited) {
        throw const ProxyCoreException(ProxyCoreFailure.startFailed);
      }
      try {
        final List<ProxyNode> found = parseProviderNodes(
          await _api.get(<String>['providers', 'proxies', _providerName]),
        );
        if (found.isNotEmpty) {
          return found;
        }
        answering.start();
      } on Object {
        // Not listening yet.
      }
      if (answering.elapsed > const Duration(seconds: 5)) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    throw ProxyCoreException(
      answering.isRunning
          ? ProxyCoreFailure.noNodes
          : ProxyCoreFailure.startFailed,
    );
  }

  static File _sessionFile(Directory directory) =>
      File(p.join(directory.path, 'session.json'));

  static Future<void> _terminate(Process process) async {
    process.kill();
    try {
      await process.exitCode.timeout(const Duration(seconds: 2));
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      await process.exitCode;
    }
  }

  static Future<void> _deleteQuietly(Directory directory) async {
    try {
      if (await directory.exists()) {
        await directory.delete(recursive: true);
      }
    } on FileSystemException {
      // Windows may hold the files briefly; the next start clears them.
    }
  }

  /// All sockets stay open until every port is known, so they are distinct.
  static Future<List<int>> _freePorts(int count) async {
    final List<ServerSocket> sockets = <ServerSocket>[];
    try {
      for (int i = 0; i < count; i++) {
        sockets.add(await ServerSocket.bind(InternetAddress.loopbackIPv4, 0));
      }
      return <int>[for (final ServerSocket socket in sockets) socket.port];
    } finally {
      for (final ServerSocket socket in sockets) {
        await socket.close();
      }
    }
  }

  static String _randomHex() {
    final Random random = Random.secure();
    return <String>[
      for (int i = 0; i < 16; i++)
        random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ].join();
  }
}

class _ControllerApi {
  _ControllerApi(this._port, this._secret);

  static const Duration _timeout = Duration(seconds: 3);

  final int _port;
  final String _secret;
  final HttpClient _client = createLanHttpClient(connectionTimeout: _timeout);

  Future<Object?> get(List<String> path) => _send('GET', path, null);

  Future<void> put(List<String> path, Object body) => _send('PUT', path, body);

  Future<Object?> _send(String method, List<String> path, Object? body) async {
    final HttpClientRequest request = await _client
        .openUrl(
          method,
          Uri(
            scheme: 'http',
            host: '127.0.0.1',
            port: _port,
            pathSegments: path,
          ),
        )
        .timeout(_timeout);
    request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_secret');
    if (body != null) {
      final List<int> bytes = utf8.encode(jsonEncode(body));
      request.headers.contentType = ContentType.json;
      request.contentLength = bytes.length;
      request.add(bytes);
    }
    final HttpClientResponse response = await request.close().timeout(_timeout);
    final String text = await utf8.decoder
        .bind(response)
        .join()
        .timeout(_timeout);
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw const ProxyCoreException(ProxyCoreFailure.api);
    }
    return text.isEmpty ? null : jsonDecode(text);
  }

  void close() => _client.close(force: true);
}
