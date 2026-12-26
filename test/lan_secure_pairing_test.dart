import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_identity_resolver.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/lan_secure_pairing.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:path/path.dart' as path;

const Set<LanSharePermission> _permissions = {LanSharePermission.imageCache};

const LanTransportOptions _noSecurePairing = LanTransportOptions(
  disabledCapabilities: {LanSecurePairing.capability},
);

const LanTransportOptions _oldPeer = LanTransportOptions(
  disabledCapabilities: {
    LanSecurePairing.capability,
    LanProtocolV2.tokenRotationCapability,
  },
);

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-pair-logs';
  });
  setUp(() {
    advancedSetting.enableLanSharing.value = true;
    advancedSetting.lanActiveBroadcast.value = false;
  });
  tearDown(() async {
    await _Node.disposeAll();
    advancedSetting.enableLanSharing.value = false;
  });

  group('secure pairing', () {
    test('shows one code on both sides and never sends a token in clear', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      final _HttpProxy proxy = await _HttpProxy.start(host.port);
      addTearDown(proxy.close);

      final LanIncomingPairingRequest request = await _pair(
        client,
        host,
        port: proxy.port,
      );

      expect(request.legacy, isFalse);
      expect(request.verificationCode, matches(RegExp(r'^\d{6}$')));
      expect(client.confirmations.single.legacy, isFalse);
      expect(
        client.confirmations.single.verificationCode,
        request.verificationCode,
      );
      final LanDeviceCredentials atClient = await client.credentials(host);
      final LanDeviceCredentials atHost = await host.credentials(client);
      expect(atClient.remoteAccessToken, atHost.inboundAccessToken);
      expect(atHost.remoteAccessToken, atClient.inboundAccessToken);
      final String wire = proxy.wire.join('\n');
      expect(wire, isNot(contains(atClient.remoteAccessToken)));
      expect(wire, isNot(contains(atClient.inboundAccessToken)));
      expect(proxy.paths, isNot(contains('/v1/pair')));
      for (final TrustedLanDevice device in <TrustedLanDevice>[
        client.trust.deviceById(host.id)!,
        host.trust.deviceById(client.id)!,
      ]) {
        expect(device.securePairing, isTrue);
        expect(device.tokenProtected, isTrue);
      }
    });

    test('rejects every tampered transcript value', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      final _HttpProxy proxy = await _HttpProxy.start(host.port);
      addTearDown(proxy.close);
      final String otherKey = LanProtocolV2.encodeBytes(List<int>.filled(32, 9));

      final List<(String, bool, String, Object)> cases = [
        (LanSecurePairing.startPath, true, 'displayName', 'evil'),
        (LanSecurePairing.startPath, true, 'port', 1),
        (LanSecurePairing.startPath, true, 'commitment', otherKey),
        (LanSecurePairing.startPath, false, 'nonce', otherKey),
        (LanSecurePairing.startPath, false, 'ephemeralPublicKey', otherKey),
        (LanSecurePairing.startPath, false, 'displayName', 'evil'),
        (
          LanSecurePairing.startPath,
          false,
          'capabilities',
          [LanSecurePairing.capability, 'extra'],
        ),
        (LanSecurePairing.revealPath, true, 'ephemeralPublicKey', otherKey),
        (LanSecurePairing.revealPath, false, 'signature', otherKey),
      ];
      for (final (String target, bool isRequest, String key, Object value)
          in cases) {
        proxy.rewrite = (String requestPath, bool request, Map body) {
          if (requestPath == target && request == isRequest) {
            body[key] = value;
          }
        };
        await client.trust.handlePeerDiscovered(host.peer(port: proxy.port));
        await expectLater(
          client.trust.trustDiscoveredDevice(
            deviceId: host.id,
            permissions: _permissions,
            autoConnect: false,
          ),
          throwsA(anything),
          reason: '$target $key',
        );
        expect(client.trust.trustedDevices, isEmpty, reason: '$target $key');
        expect(host.trust.trustedDevices, isEmpty, reason: '$target $key');
        expect(client.confirmations, isEmpty, reason: '$target $key');
        for (final LanIncomingPairingRequest pending
            in host.trust.incomingPairingRequests) {
          host.trust.declineIncomingPairing(pending.peer.deviceId);
        }
      }
    });

    test('a rejected code stores nothing and withdraws the request', () async {
      final _Node client = await _Node.start(confirm: false);
      final _Node host = await _Node.start();
      await client.trust.handlePeerDiscovered(host.peer());

      await expectLater(
        client.trust.trustDiscoveredDevice(
          deviceId: host.id,
          permissions: _permissions,
        ),
        throwsA(isA<LanPairingRejectedException>()),
      );

      await _waitUntil(() => host.trust.incomingPairingRequests.isEmpty);
      expect(client.trust.trustedDevices, isEmpty);
      expect(host.trust.trustedDevices, isEmpty);
    });

    test('the confirmation can be answered without a dialog', () async {
      final _Node client = await _Node.start(confirm: null);
      final _Node host = await _Node.start();
      await client.trust.handlePeerDiscovered(host.peer());
      final Future<LanPairingAcceptance> pairing = client.trust
          .trustDiscoveredDevice(
            deviceId: host.id,
            permissions: _permissions,
            autoConnect: false,
          );
      await _waitUntil(
        () => client.trust.outgoingPairingConfirmations.isNotEmpty,
      );
      await _waitUntil(() => host.trust.incomingPairingRequests.isNotEmpty);
      final LanOutgoingPairingConfirmation outgoing =
          client.trust.outgoingPairingConfirmations.single;
      expect(
        outgoing.verificationCode,
        host.trust.incomingPairingRequests.single.verificationCode,
      );
      final Future<void> accepted = host.accept(client);
      expect(host.trust.trustedDevices, isEmpty);
      expect(
        client.trust.respondOutgoingPairing(outgoing.requestId, true),
        isTrue,
      );
      await accepted;
      await pairing;
      expect(host.trust.deviceById(client.id), isNotNull);
    });
  });

  group('downgrade', () {
    test('a peer advertising secure pairing never gets plaintext', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      final _HttpProxy proxy = await _HttpProxy.start(host.port);
      addTearDown(proxy.close);
      proxy.hideSecureEndpoints = true;

      for (final Set<String> caps in <Set<String>>[
        {LanSecurePairing.capability},
        // A later announcement without the capability does not forget it.
        const <String>{},
      ]) {
        await client.trust.handlePeerDiscovered(
          host.peer(port: proxy.port, capabilities: caps),
        );
        await expectLater(
          client.trust.trustDiscoveredDevice(
            deviceId: host.id,
            permissions: _permissions,
          ),
          throwsA(isA<LanPairingDowngradeException>()),
        );
      }
      expect(proxy.paths, isNot(contains('/v1/pair')));
      expect(client.confirmations, isEmpty);
      expect(client.trust.trustedDevices, isEmpty);
    });

    test('the host refuses plaintext from a peer known to support secure', () async {
      final _Node client = await _Node.start(options: _noSecurePairing);
      final _Node host = await _Node.start();
      await host.trust.handlePeerDiscovered(
        client.peer(capabilities: {LanSecurePairing.capability}),
      );
      await client.trust.handlePeerDiscovered(host.peer());

      await expectLater(
        client.trust.trustDiscoveredDevice(
          deviceId: host.id,
          permissions: _permissions,
        ),
        throwsA(isA<HttpException>()),
      );
      expect(host.trust.incomingPairingRequests, isEmpty);
      expect(host.trust.trustedDevices, isEmpty);
    });
  });

  group('legacy peer', () {
    test('an old host is paired only after the initiator accepts the warning', () async {
      final _Node client = await _Node.start(confirm: false);
      final _Node host = await _Node.start(options: _oldPeer);
      final _HttpProxy proxy = await _HttpProxy.start(host.port);
      addTearDown(proxy.close);
      await client.trust.handlePeerDiscovered(host.peer(port: proxy.port));
      await expectLater(
        client.trust.trustDiscoveredDevice(
          deviceId: host.id,
          permissions: _permissions,
        ),
        throwsA(isA<LanPairingRejectedException>()),
      );
      expect(client.confirmations.single.legacy, isTrue);
      expect(client.confirmations.single.verificationCode, isNull);
      expect(proxy.paths, isNot(contains('/v1/pair')));

      client.confirm = true;
      await _pair(client, host, port: proxy.port);
      expect(proxy.paths, contains('/v1/pair'));
      expect(client.trust.deviceById(host.id)!.tokenProtected, isFalse);
    });

    test('an old initiator needs an explicit legacy approval', () async {
      final _Node client = await _Node.start(options: _oldPeer);
      final _Node host = await _Node.start();
      await client.trust.handlePeerDiscovered(host.peer());
      final Future<LanPairingAcceptance> pairing = client.trust
          .trustDiscoveredDevice(
            deviceId: host.id,
            permissions: _permissions,
            autoConnect: false,
          );
      await _waitUntil(() => host.trust.incomingPairingRequests.isNotEmpty);
      final LanIncomingPairingRequest request =
          host.trust.incomingPairingRequests.single;
      expect(request.legacy, isTrue);
      expect(request.verificationCode, isNull);
      await expectLater(host.accept(client), throwsStateError);
      expect(host.trust.trustedDevices, isEmpty);

      await host.accept(client, insecure: true);
      await pairing;
      expect(host.trust.deviceById(client.id)!.tokenProtected, isFalse);
    });
  });

  group('token rotation', () {
    test('replaces plaintext-era tokens in both directions', () async {
      final (_Node client, _Node host) = await _legacyPaired();
      final LanDeviceCredentials beforeClient = await client.credentials(host);
      final LanDeviceCredentials beforeHost = await host.credentials(client);

      await client.connect(host);
      await _waitUntil(
        () => client.protects(host) && host.protects(client),
      );

      final LanDeviceCredentials afterClient = await client.credentials(host);
      final LanDeviceCredentials afterHost = await host.credentials(client);
      expect(afterClient.remoteAccessToken, afterHost.inboundAccessToken);
      expect(afterHost.remoteAccessToken, afterClient.inboundAccessToken);
      expect(
        afterClient.remoteAccessToken,
        isNot(beforeClient.remoteAccessToken),
      );
      expect(afterHost.remoteAccessToken, isNot(beforeHost.remoteAccessToken));
      expect(await host.pending(client), isNull);
      expect(await host.accepts(client, beforeClient.remoteAccessToken), isFalse);
    });

    test('leaves old peers alone', () async {
      final (_Node client, _Node host) = await _legacyPaired(
        hostOptions: _oldPeer,
      );
      final String before = (await client.credentials(host)).remoteAccessToken;
      await client.connect(host);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect((await client.credentials(host)).remoteAccessToken, before);
      expect(client.protects(host), isFalse);
    });

    for (final _Crash crash in _Crash.values) {
      test('survives an interruption at ${crash.name}', () async {
        final (_Node client, _Node host) = await _legacyPaired();
        final String old = (await client.credentials(host)).remoteAccessToken;
        // Only the client to host token is under test.
        await host.markProtected(client);
        final _Node crashing =
            crash == _Crash.clientStoresToken ? client : host;
        crashing.repository.crash = crash;

        await client.connect(host);
        await _waitUntil(() => crashing.repository.crashes > 0);
        await Future<void>.delayed(const Duration(milliseconds: 100));

        // Both processes die and come back from disk.
        await client.restart();
        await host.restart();
        final String stored =
            (await client.credentials(host)).remoteAccessToken;
        expect(await host.accepts(client, stored), isTrue);
        final bool clientHasNew = stored != old;
        expect(clientHasNew, crash.index >= _Crash.hostPromotes.index);

        await client.connect(host);
        await _waitUntil(() => client.trust.hasOutboundSession(host.id));
        await _waitUntilAsync(() async {
          final String current =
              (await client.credentials(host)).remoteAccessToken;
          return current != old &&
              await host.pending(client) == null &&
              (await host.credentials(client)).inboundAccessToken == current;
        });
        expect(await host.accepts(client, old), isFalse);
      });
    }

    test('the old token stays valid until the new one is confirmed', () async {
      final (_Node client, _Node host) = await _legacyPaired();
      final String old = (await client.credentials(host)).remoteAccessToken;
      final String next = (await host.trust.issueRotatedToken(client.id))!;
      expect(await host.trust.issueRotatedToken(client.id), next);
      expect(await host.accepts(client, old), isTrue);
      expect(
        await host.trust.commitRotatedToken(client.id, 'wrong'),
        isFalse,
      );
      expect(await host.accepts(client, old), isTrue);
      expect(await host.accepts(client, next), isTrue);
      expect(await host.accepts(client, old), isFalse);
      expect(await host.accepts(client, next), isTrue);

      await host.trust.issueRotatedToken(client.id);
      await host.trust.revokeTrust(client.id);
      expect(await host.pending(client), isNull);
      expect(await host.trust.issueRotatedToken(client.id), isNull);
    });
  });

  group('simultaneous dial', () {
    for (final bool revoke in <bool>[true, false]) {
      test('${revoke ? 'revoke' : 'disconnect'} closes every socket', () async {
        final _Node client = await _Node.start(
          retryDelay: const Duration(minutes: 5),
        );
        final _Node host = await _Node.start(
          retryDelay: const Duration(minutes: 5),
        );
        await _pair(client, host);
        await Future.wait(<Future<void>>[
          client.connect(host),
          host.connect(client),
        ]);
        // One dialed and one accepted connection on each side at least.
        await _waitUntil(
          () =>
              client.trust.trackedConnectionCount(host.id) >= 3 &&
              host.trust.trackedConnectionCount(client.id) >= 3,
        );

        if (revoke) {
          await host.trust.revokeTrust(client.id);
        } else {
          await host.trust.disconnect(client.id);
        }

        await _waitUntil(
          () =>
              host.trust.trackedConnectionCount(client.id) == 0 &&
              client.trust.trackedConnectionCount(host.id) == 0,
        );
        expect(host.trust.hasOutboundSession(client.id), isFalse);
        await _waitUntil(() => !host.connectedTo(client));
      });
    }
  });
}

/// Pairs without auto-connect and returns what the host's user reviewed.
Future<LanIncomingPairingRequest> _pair(
  _Node client,
  _Node host, {
  int? port,
}) async {
  await client.trust.handlePeerDiscovered(host.peer(port: port));
  final Future<LanPairingAcceptance> pairing = client.trust
      .trustDiscoveredDevice(
        deviceId: host.id,
        permissions: _permissions,
        autoConnect: false,
      );
  await _waitUntil(() => host.trust.incomingPairingRequests.isNotEmpty);
  final LanIncomingPairingRequest request =
      host.trust.incomingPairingRequests.single;
  await host.accept(client, insecure: request.legacy);
  await pairing;
  return request;
}

/// Devices paired the old plaintext way that have since both been upgraded.
Future<(_Node, _Node)> _legacyPaired({
  LanTransportOptions hostOptions = const LanTransportOptions(),
}) async {
  final _Node client = await _Node.start(
    options: _noSecurePairing,
    retryDelay: const Duration(minutes: 5),
  );
  final _Node host = await _Node.start(
    options: _noSecurePairing,
    retryDelay: const Duration(minutes: 5),
  );
  await _pair(client, host);
  if (hostOptions.disabledCapabilities.isNotEmpty) {
    host.options = hostOptions;
    await host.restart();
  }
  return (client, host);
}

enum _Crash {
  /// Before the host durably records the second token.
  hostBeginsRotation,

  /// After the host answered, before the client stored the token.
  clientStoresToken,

  /// After the client stored it, before the host handled the commit.
  hostPromotes,

  /// Between the two writes of the promotion.
  hostDropsPending,
}

class _CrashingRepository extends FileLanTrustRepository {
  _Crash? crash;
  int crashes = 0;

  _CrashingRepository({required super.directory, required super.secretStore});

  void _maybeCrash(_Crash point) {
    if (crash == point) {
      crashes++;
      throw const FileSystemException('simulated crash');
    }
  }

  @override
  Future<String?> beginInboundRotation(
    String deviceId,
    String Function() generator,
  ) async {
    _maybeCrash(_Crash.hostBeginsRotation);
    return super.beginInboundRotation(deviceId, generator);
  }

  @override
  Future<void> storeRemoteToken(String deviceId, String token) async {
    _maybeCrash(_Crash.clientStoresToken);
    return super.storeRemoteToken(deviceId, token);
  }

  @override
  Future<bool> promoteInboundToken(String deviceId, String token) async {
    _maybeCrash(_Crash.hostPromotes);
    return super.promoteInboundToken(deviceId, token);
  }
}

/// Fails the pending-token delete inside a promotion.
class _CrashingSecretStore extends EncryptedFileLanSecretStore {
  final _CrashingRepository Function() repository;

  _CrashingSecretStore({required super.directory, required this.repository});

  @override
  Future<void> delete(String key) async {
    if (key.startsWith('lan.pending.') &&
        repository().crash == _Crash.hostDropsPending) {
      // Saving a new device also deletes; only interrupt a real rotation.
      if (await read(key) != null) {
        repository()._maybeCrash(_Crash.hostDropsPending);
      }
    }
    return super.delete(key);
  }
}

class _Node {
  static final List<_Node> _all = <_Node>[];

  final Directory directory;
  LanTransportOptions options;
  final Duration retryDelay;
  bool? confirm;
  final List<LanOutgoingPairingConfirmation> confirmations = [];
  late _CrashingRepository repository;
  late LanDeviceTrustService trust;
  late LanSharingRuntime runtime;

  _Node._(this.directory, this.options, this.retryDelay, this.confirm);

  static Future<_Node> start({
    LanTransportOptions options = const LanTransportOptions(),
    Duration retryDelay = LanDeviceTrustService.retryCooldown,
    bool? confirm = true,
  }) async {
    final _Node node = _Node._(
      await Directory.systemTemp.createTemp('jh-lan-pair-'),
      options,
      retryDelay,
      confirm,
    );
    _all.add(node);
    await node.boot();
    return node;
  }

  static Future<void> disposeAll() async {
    for (final _Node node in _all.toList()) {
      await node.stop();
      await node.directory.delete(recursive: true);
    }
    _all.clear();
  }

  Future<void> boot() async {
    repository = _CrashingRepository(
      directory: directory,
      secretStore: _CrashingSecretStore(
        directory: Directory(path.join(directory.path, 'secrets')),
        repository: () => repository,
      ),
    );
    trust = LanDeviceTrustService(
      repository: repository,
      retryDelay: retryDelay,
      registerWithGet: false,
      deviceIdentityResolver: () async => const LanDeviceIdentityInfo(),
      trustDialogPresenter: (_) async => null,
      pairingConfirmationPresenter: (confirmation) async {
        confirmations.add(confirmation);
        return confirm;
      },
    );
    await trust.doInitBean();
    runtime = LanSharingRuntime(
      trustService: trust,
      useServiceDiscovery: false,
      bindAddress: InternetAddress.loopbackIPv4,
      transportOptions: options,
      networkAddresses: () async => const ['127.0.0.1'],
    );
    // A restarted node must not dial before the test says so.
    final List<TrustedLanDevice> devices = trust.trustedDevices.toList();
    trust.trustedDevices.clear();
    await runtime.doInitBean();
    trust.trustedDevices.addAll(devices);
  }

  Future<void> stop() async {
    await runtime.stop();
    await trust.close();
  }

  Future<void> restart() async {
    await stop();
    await boot();
  }

  String get id => trust.localDeviceId;

  int get port => runtime.serverPort!;

  LanDiscoveredPeer peer({
    int? port,
    Set<String> capabilities = const <String>{},
  }) => LanDiscoveredPeer(
    deviceId: id,
    displayName: 'node',
    host: '127.0.0.1',
    port: port ?? this.port,
    identityPublicKey: trust.localIdentityPublicKey,
    identityFingerprint: trust.localIdentityFingerprint,
    capabilities: capabilities,
  );

  Future<void> connect(_Node other) =>
      trust.handlePeerDiscovered(other.peer(), connectNow: true);

  Future<void> accept(_Node other, {bool insecure = false}) =>
      trust.acceptIncomingPairing(
        deviceId: other.id,
        permissions: _permissions,
        autoConnect: false,
        acceptInsecureLegacy: insecure,
      );

  bool connectedTo(_Node other) =>
      trust.connectionFor(other.id).state == LanPeerConnectionState.connected;

  bool protects(_Node other) =>
      trust.deviceById(other.id)?.tokenProtected ?? false;

  Future<void> markProtected(_Node other) async {
    final TrustedLanDevice device = trust
        .deviceById(other.id)!
        .copyWith(tokenProtected: true);
    await repository.updateDevice(device);
    trust.trustedDevices
      ..removeWhere((entry) => entry.deviceId == device.deviceId)
      ..add(device);
  }

  Future<LanDeviceCredentials> credentials(_Node other) async =>
      (await repository.credentialsFor(other.id))!;

  Future<String?> pending(_Node other) =>
      repository.pendingInboundToken(other.id);

  /// Whether [other] would pass authentication with [token].
  Future<bool> accepts(_Node other, String token) async {
    final List<int> challenge = List<int>.filled(32, 5);
    return trust.authenticateInbound(
      deviceId: other.id,
      identityFingerprint: other.trust.localIdentityFingerprint,
      presentedToken: token,
      challenge: challenge,
      challengeSignature: await other.trust.signChallenge(challenge),
    );
  }
}

/// Forwards pairing requests and lets a test observe or rewrite them.
class _HttpProxy {
  final HttpServer _server;
  final int _target;
  final List<String> paths = <String>[];
  final List<String> wire = <String>[];
  bool hideSecureEndpoints = false;
  void Function(String path, bool request, Map<String, dynamic> body)? rewrite;

  _HttpProxy._(this._server, this._target);

  int get port => _server.port;

  static Future<_HttpProxy> start(int target) async {
    final _HttpProxy proxy = _HttpProxy._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      target,
    );
    proxy._server.listen((HttpRequest request) => proxy._handle(request));
    return proxy;
  }

  Future<void> _handle(HttpRequest request) async {
    final String requestPath = request.uri.path;
    paths.add(requestPath);
    final String body = await utf8.decoder.bind(request).join();
    if (hideSecureEndpoints && requestPath.startsWith('/v1/pair/secure/')) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest forwarded = await client.post(
        '127.0.0.1',
        _target,
        requestPath,
      );
      forwarded.headers.contentType = ContentType.json;
      forwarded.write(_apply(requestPath, true, body));
      final HttpClientResponse response = await forwarded.close();
      final String answer = await utf8.decoder.bind(response).join();
      request.response.statusCode = response.statusCode;
      request.response.headers.contentType = ContentType.json;
      request.response.write(_apply(requestPath, false, answer));
      await request.response.close();
    } finally {
      client.close(force: true);
    }
  }

  String _apply(String requestPath, bool request, String body) {
    wire.add(body);
    if (rewrite == null || body.isEmpty) {
      return body;
    }
    final Map<String, dynamic> decoded = Map<String, dynamic>.from(
      jsonDecode(body) as Map,
    );
    rewrite!(requestPath, request, decoded);
    return jsonEncode(decoded);
  }

  Future<void> close() => _server.close(force: true);
}

Future<void> _waitUntil(bool Function() condition) =>
    _waitUntilAsync(() async => condition());

Future<void> _waitUntilAsync(Future<bool> Function() condition) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!await condition()) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('condition not met');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
