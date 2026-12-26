import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' show AppLifecycleState;

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_identity_resolver.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
import 'package:jhentai/src/service/lan_send_scheduler.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';

/// Makes a runtime behave like a peer from before these capabilities.
const Set<String> _newCapabilities = <String>{
  LanProtocolV2.binaryImageCapability,
  LanProtocolV2.flowAckCapability,
  LanProtocolV2.requestProgressCapability,
};

const LanTransportOptions _oldPeer = LanTransportOptions(
  disabledCapabilities: _newCapabilities,
);

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-test-logs';
  });
  setUp(() {
    advancedSetting.enableLanSharing.value = true;
    advancedSetting.lanActAsServer.value = true;
  });
  tearDown(() async {
    await _Node.disposeAll();
    advancedSetting.enableLanSharing.value = false;
    advancedSetting.lanActAsServer.value = false;
  });

  group('interop', () {
    for (final (String name, LanTransportOptions a, LanTransportOptions b)
        in const [
          ('new-new', LanTransportOptions(), LanTransportOptions()),
          ('new client, old host', LanTransportOptions(), _oldPeer),
          ('old client, new host', _oldPeer, LanTransportOptions()),
        ]) {
      test('$name transfers images in both directions', () async {
        final _Node client = await _Node.start(options: a, imageBytes: 700001);
        final _Node host = await _Node.start(options: b, imageBytes: 1300007);
        await _pair(client, host);

        final List<LanSharedImage?> results = await Future.wait([
          client.fetch(host),
          host.fetch(client),
          client.fetch(host, name: 'second'),
        ]);

        expect(results[0]!.bytes, host.image);
        expect(results[1]!.bytes, client.image);
        expect(results[2]!.bytes, host.image);
      });
    }
  });

  test('control requests overtake a large image transfer', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(imageBytes: 24 * 1024 * 1024);
    await _pair(client, host);

    int? imageDoneAt;
    final Stopwatch watch = Stopwatch()..start();
    final Future<LanSharedImage?> image = client.fetch(host).then((value) {
      imageDoneAt = watch.elapsedMilliseconds;
      return value;
    });
    await Future<void>.delayed(const Duration(milliseconds: 100));
    final List<int> latencies = <int>[];
    for (int i = 0; i < 5; i++) {
      final Stopwatch control = Stopwatch()..start();
      final List<LanSharedGallerySummary> galleries = await client.trust
          .listDownloadedGalleries(sourceDeviceId: host.id);
      expect(galleries, hasLength(1));
      latencies.add(control.elapsedMilliseconds);
    }
    final int controlsDoneAt = watch.elapsedMilliseconds;

    expect((await image)!.bytes, host.image);
    expect(controlsDoneAt, lessThan(imageDoneAt!));
    printOnFailure('control latencies: $latencies');
  });

  test('a page is transferred once however often it is asked for', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      delay: (_) => const Duration(milliseconds: 200),
    );
    await _pair(client, host);
    Future<List<int>?> fetch() async =>
        (await client.runtime.fetchCachedImageBytes(
          'https://e-hentai.org/s/hash/page',
          sourceDeviceId: host.id,
        ))?.bytes;

    expect(await Future.wait([fetch(), fetch()]), [host.image, host.image]);
    expect(await fetch(), host.image);
    expect(host.resolved, ['page']);

    await const LanRequestOptions(refresh: true).run(fetch);
    expect(host.resolved, ['page', 'page']);
  });

  group('page thumbnails', () {
    for (final (String name, LanTransportOptions options) in const [
      ('current host', LanTransportOptions()),
      ('host without binary images', _oldPeer),
    ]) {
      test('are small and do not wait for a full page ($name)', () async {
        final _Node client = await _Node.start();
        final _Node host = await _Node.start(
          options: options,
          delay: (_) => const Duration(milliseconds: 2500),
        );
        host.downloads = {3: _testPage()};
        await _pair(client, host);

        bool pageDone = false;
        final Future<LanSharedImage?> page = client.fetch(host).then((value) {
          pageDone = true;
          return value;
        });
        final List<int>? thumbnail = await client.thumbnail(host, 3);

        expect(pageDone, isFalse);
        final img.Image decoded = img.decodeJpg(
          Uint8List.fromList(thumbnail!),
        )!;
        expect((decoded.width, decoded.height), (240, 360));
        await page;
      });
    }

    test('a page the host does not have is a quick miss', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      await _pair(client, host);

      expect(await client.thumbnail(host, 3), isNull);
      host.downloads = {3: Uint8List.fromList([1, 2, 3])};
      expect(await client.thumbnail(host, 3), isNull);
      expect((await client.fetch(host))?.bytes, host.image);
    });

    test('need the downloads permission', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      host.downloads = {0: _testPage()};
      await _pair(client, host);
      await host.trust.setPermissions(client.id, const {
        LanSharePermission.imageCache,
      });

      expect(await client.thumbnail(host, 0), isNull);
    });
  });

  test('a host slower than 3 s is not a false miss', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      delay: (_) => const Duration(milliseconds: 4500),
    );
    await _pair(client, host);

    expect((await client.fetch(host))?.bytes, host.image);
  });

  test('a request queued behind slow ones survives the wait', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      options: const LanTransportOptions(imageConcurrency: 1),
      delay: (_) => const Duration(milliseconds: 2500),
    );
    await _pair(client, host);

    final List<LanSharedImage?> results = await Future.wait([
      client.fetch(host, name: 'a'),
      client.fetch(host, name: 'b'),
    ]);

    expect(results.map((result) => result?.bytes), [host.image, host.image]);
  });

  test('an old host still times out after 3 s of silence', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      options: _oldPeer,
      delay: (_) => const Duration(milliseconds: 3500),
    );
    await _pair(client, host);

    expect(await client.fetch(host), isNull);
    // The late answer is dropped and the session survives it.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    host.delay = null;
    expect((await client.fetch(host, name: 'after'))?.bytes, host.image);
  });

  test('keepalives cannot hold a request beyond the overall limit', () async {
    final _Node client = await _Node.start(
      options: const LanTransportOptions(
        requestOverallTimeout: Duration(seconds: 2),
      ),
    );
    final _Node host = await _Node.start(
      delay: (_) => const Duration(seconds: 30),
    );
    await _pair(client, host);

    final Stopwatch watch = Stopwatch()..start();
    expect(await client.fetch(host), isNull);
    expect(watch.elapsed, greaterThan(const Duration(seconds: 3)));
    expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
  });

  test('current page is served before queued prefetches', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      options: const LanTransportOptions(imageConcurrency: 1),
      delay: (_) => const Duration(milliseconds: 300),
    );
    await _pair(client, host);

    Future<LanSharedImage?> fetch(String name, LanImageRequestPriority p) =>
        LanRequestOptions(
          priority: p,
        ).run(() => client.fetch(host, name: name));
    final List<Future<LanSharedImage?>> requests = [
      fetch('blocker', LanImageRequestPriority.normal),
      fetch('prefetch1', LanImageRequestPriority.prefetch),
      fetch('prefetch2', LanImageRequestPriority.prefetch),
      fetch('default', LanImageRequestPriority.normal),
      fetch('current', LanImageRequestPriority.current),
    ];
    await Future.wait(requests);

    expect(host.resolved, [
      'blocker',
      'current',
      'default',
      'prefetch1',
      'prefetch2',
    ]);
  });

  test('cancelling a queued request removes its work on the host', () async {
    final _Node client = await _Node.start();
    final _Node host = await _Node.start(
      options: const LanTransportOptions(imageConcurrency: 1),
      delay: (_) => const Duration(milliseconds: 500),
    );
    await _pair(client, host);

    final LanRequestCancellation cancellation = LanRequestCancellation();
    final Future<LanSharedImage?> first = client.fetch(host, name: 'first');
    final Future<LanSharedImage?> abandoned = LanRequestOptions(
      cancellation: cancellation,
    ).run(() => client.fetch(host, name: 'abandoned'));
    await Future<void>.delayed(const Duration(milliseconds: 100));
    cancellation.cancel();

    expect(await abandoned, isNull);
    expect((await first)?.bytes, host.image);
    await Future<void>.delayed(const Duration(milliseconds: 700));
    expect(host.resolved, ['first']);
  });

  for (final (String name, LanTransportOptions hostOptions) in const [
    // The new host stops sending; the old host's late chunks are dropped.
    ('new host', LanTransportOptions()),
    (
      'host without cancel',
      LanTransportOptions(
        disabledCapabilities: {LanProtocolV2.requestProgressCapability},
      ),
    ),
    ('old host', _oldPeer),
  ]) {
    test('cancel mid-transfer keeps the session ($name)', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start(
        options: hostOptions,
        imageBytes: 12 * 1024 * 1024,
      );
      await _pair(client, host);

      final LanRequestCancellation cancellation = LanRequestCancellation();
      final Future<LanSharedImage?> abandoned = LanRequestOptions(
        cancellation: cancellation,
      ).run(() => client.fetch(host, name: 'big'));
      await _waitUntil(() => host.resolved.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      cancellation.cancel();
      expect(await abandoned, isNull);
      final LanPeerConnectionState state =
          client.trust.connectionFor(host.id).state;
      host.image = Uint8List.fromList(List<int>.filled(1000, 7));

      expect((await client.fetch(host, name: 'next'))?.bytes, host.image);
      expect(state, LanPeerConnectionState.connected);
      expect(client.connectCount, 1);
    });
  }

  for (final (String field, Object value) in const [
    ('index', 9),
    ('offset', 1),
    ('final', true),
  ]) {
    test('a chunk with a wrong $field fails only that request', () async {
      bool tamper = true;
      final _Node client = await _Node.start();
      final _Node host = await _Node.start(
        imageBytes: 900000,
        options: LanTransportOptions(
          tamperImageChunk: (meta) {
            if (tamper && meta['index'] == 0) {
              meta[field] = value;
            }
          },
        ),
      );
      await _pair(client, host);

      expect(await client.fetch(host), isNull);
      tamper = false;
      expect((await client.fetch(host, name: 'again'))?.bytes, host.image);
      expect(client.connectCount, 1);
    });
  }

  group('cached endpoints', () {
    test('a restarted client reconnects without mDNS', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      await _pair(client, host);
      expect(client.repository.endpoints[host.id], [
        LanEndpoint(host: '127.0.0.1', port: host.port),
      ]);

      await client.stop();
      await client.boot();

      await _waitUntil(() => client.connectedTo(host));
      expect((await client.fetch(host))?.bytes, host.image);
    });

    test('a restarted host keeps its port and is found again', () async {
      final _Node client = await _Node.start(retryDelay: _short);
      final _Node host = await _Node.start(retryDelay: _short);
      await _pair(client, host);
      final int port = host.port;

      await host.stop();
      await _waitUntil(() => !client.connectedTo(host));
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await host.boot();

      expect(host.port, port);
      await _waitUntil(() => client.connectedTo(host));
      expect((await client.fetch(host))?.bytes, host.image);
    });

    test('removed, manual and disabled devices are left alone', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      await _pair(client, host, autoConnectBack: false);

      await client.trust.setAutoConnect(host.id, false);
      await client.trust.reconnectTrustedDiscoveredPeers();
      expect(client.connectedTo(host), isFalse);

      await client.trust.setAutoConnect(host.id, true);
      await client.trust.setEnabled(false);
      await client.trust.reconnectTrustedDiscoveredPeers();
      expect(client.connectedTo(host), isFalse);

      await client.trust.setEnabled(true);
      await client.trust.revokeTrust(host.id);
      await client.trust.reconnectTrustedDiscoveredPeers();
      expect(client.connectedTo(host), isFalse);
      expect(client.trust.endpointsFor(host.id), isEmpty);
      expect(client.repository.endpoints, isEmpty);
      expect(client.connectCount, 1);
    });

    test('another device at the cached address is rejected', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      final _Node impostor = await _Node.start();
      await _pair(client, host);
      await client.stop();
      client.repository.endpoints[host.id] = [
        LanEndpoint(host: '127.0.0.1', port: impostor.port),
      ];

      await client.boot();
      await _waitUntil(
        () =>
            client.trust.connectionFor(host.id).state ==
            LanPeerConnectionState.failed,
      );

      expect(client.connectedTo(host), isFalse);
    });

    test('the file repository stays backward compatible', () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'jh-lan-repo-',
      );
      addTearDown(() => directory.delete(recursive: true));
      FileLanTrustRepository open() => FileLanTrustRepository(
        directory: directory,
        secretStore: EncryptedFileLanSecretStore(directory: directory),
      );
      final TrustedLanDevice device = TrustedLanDevice(
        deviceId: 'peer_device_123456',
        displayName: 'Mac',
        identityPublicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        identityFingerprint: TrustedLanDevice.fingerprintForPublicKey(
          'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        ),
        permissions: const {},
        autoConnect: true,
        pairedAt: DateTime.utc(2026),
        lastSeenAt: DateTime.utc(2026),
      );
      // A file written without endpoints loads as before.
      final FileLanTrustRepository first = open();
      await first.init();
      await first.updateDevice(device);
      expect(await first.loadEndpoints(), isEmpty);
      expect(await first.readListenPort(), isNull);

      const LanEndpoint endpoint = LanEndpoint(host: '10.0.0.2', port: 4000);
      await Future.wait([
        first.saveEndpoints(device.deviceId, [endpoint]),
        first.saveListenPort(5000),
        first.updateDevice(device),
      ]);
      final FileLanTrustRepository second = open();
      await second.init();
      expect(await second.loadDevices(), hasLength(1));
      expect(await second.loadEndpoints(), {
        device.deviceId: [endpoint],
      });
      expect(await second.readListenPort(), 5000);
      await second.revokeDevice(device.deviceId);
      await second.saveEndpoints(device.deviceId, [endpoint]);
      expect(await second.loadEndpoints(), isEmpty);
    });

    test('an old pairing of a connected phone is not dialled', () async {
      final _FakeScheduler scheduler = _FakeScheduler();
      final _FailingConnector connector = _FailingConnector();
      final _MemoryRepository repository = _MemoryRepository();
      TrustedLanDevice phone(String id, {required bool autoConnect}) =>
          TrustedLanDevice(
            deviceId: id,
            displayName: 'iPhone',
            identityPublicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
            identityFingerprint: 'a' * 64,
            permissions: const {},
            autoConnect: autoConnect,
            pairedAt: DateTime.utc(2026),
            lastSeenAt: DateTime.utc(2026),
          );
      const String oldId = 'old_phone_123456789';
      const String newId = 'new_phone_123456789';
      for (final TrustedLanDevice device in [
        phone(oldId, autoConnect: true),
        phone(newId, autoConnect: false),
      ]) {
        await repository.saveDevice(
          device,
          remoteAccessToken: 'remote',
          inboundAccessToken: 'inbound',
        );
      }
      repository.endpoints[oldId] = const [
        LanEndpoint(host: '192.168.31.118', port: 4000),
      ];
      final LanDeviceTrustService trust = LanDeviceTrustService(
        repository: repository,
        connector: connector,
        timerScheduler: scheduler,
        deviceIdentityResolver: () async => const LanDeviceIdentityInfo(),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      await trust.doInitBean();
      await trust.reconnectTrustedDiscoveredPeers();
      expect(connector.attempts, 1);

      trust.registerInboundSession(newId);
      trust.rememberEndpoint(
        newId,
        const LanEndpoint(host: '192.168.31.118', port: 5000),
      );
      for (int i = 0; i < 3; i++) {
        final int before = scheduler.delays.length;
        scheduler.fireLast();
        await _waitUntil(() => scheduler.delays.length > before);
      }
      expect(connector.attempts, 1);
      expect(trust.deviceById(oldId), isNotNull);

      trust.unregisterInboundSession(newId);
      scheduler.fireLast();
      await _waitUntil(() => connector.attempts == 2);
      await trust.close();
    });

    test('a lost trusted device is retried forever, slowly', () async {
      final _FakeScheduler scheduler = _FakeScheduler();
      final _FailingConnector connector = _FailingConnector();
      final _MemoryRepository repository = _MemoryRepository();
      final TrustedLanDevice device = TrustedLanDevice(
        deviceId: 'peer_device_123456',
        displayName: 'Mac',
        identityPublicKey: 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA',
        identityFingerprint: 'a' * 64,
        permissions: const {},
        autoConnect: true,
        pairedAt: DateTime.utc(2026),
        lastSeenAt: DateTime.utc(2026),
      );
      await repository.saveDevice(
        device,
        remoteAccessToken: 'remote',
        inboundAccessToken: 'inbound',
      );
      repository.endpoints[device.deviceId] = const [
        LanEndpoint(host: '192.168.1.2', port: 4000),
      ];
      final LanDeviceTrustService trust = LanDeviceTrustService(
        repository: repository,
        connector: connector,
        timerScheduler: scheduler,
        deviceIdentityResolver: () async => const LanDeviceIdentityInfo(),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      await trust.doInitBean();

      await trust.reconnectTrustedDiscoveredPeers();
      for (int i = 0; i < 20; i++) {
        final int before = connector.attempts;
        scheduler.fireLast();
        await _waitUntil(
          () => connector.attempts > before && scheduler.delays.length > i + 1,
        );
      }

      expect(connector.attempts, 21);
      expect(scheduler.delays.take(5).map((d) => d.inSeconds), [
        3,
        6,
        12,
        24,
        30,
      ]);
      for (final Duration delay in scheduler.delays.skip(5)) {
        expect(delay, greaterThanOrEqualTo(const Duration(seconds: 48)));
        expect(delay, lessThanOrEqualTo(const Duration(minutes: 6)));
      }
      expect(scheduler.delays.last, greaterThan(const Duration(minutes: 3)));
      expect(scheduler.delays.skip(10).toSet().length, greaterThan(1));
      await trust.close();
      expect(scheduler.active, 0);
    });
  });

  group('network change', () {
    test('an address change drops a dead session and reconnects', () async {
      List<String> addresses = ['192.168.1.10'];
      final _Node client = await _Node.start(
        options: const LanTransportOptions(
          maintenanceInterval: Duration(milliseconds: 100),
          networkChangeDebounce: Duration(milliseconds: 50),
          sessionProbeTimeout: Duration(milliseconds: 500),
        ),
        addresses: () async => addresses,
      );
      final _Node host = await _Node.start();
      final _Proxy proxy = await _Proxy.start(host.port);
      addTearDown(proxy.close);
      await _pair(client, host, port: proxy.port);
      expect(client.runtime.connectionRefreshCount, 0);

      // The old path goes silent without closing, as after switching Wi-Fi.
      proxy.blackholeExisting();
      addresses = ['10.0.0.10'];

      await _waitUntil(() => client.connectCount == 2);
      await _waitUntil(() => client.connectedTo(host));
      expect((await client.fetch(host))?.bytes, host.image);
      expect(client.runtime.connectionRefreshCount, 1);
    });

    test('refreshes are debounced and healthy sessions are kept', () async {
      final _Node client = await _Node.start(
        options: const LanTransportOptions(
          networkChangeDebounce: Duration(milliseconds: 50),
          sessionProbeTimeout: Duration(milliseconds: 500),
        ),
      );
      final _Node host = await _Node.start();
      await _pair(client, host);

      await Future.wait([
        for (int i = 0; i < 5; i++) client.runtime.notifyNetworkChanged(),
      ]);
      expect(client.runtime.connectionRefreshCount, 1);

      client.runtime.lifecycleObserver
        ..didChangeAppLifecycleState(AppLifecycleState.inactive)
        ..didChangeAppLifecycleState(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(client.runtime.connectionRefreshCount, 1);

      client.runtime.lifecycleObserver
        ..didChangeAppLifecycleState(AppLifecycleState.paused)
        ..didChangeAppLifecycleState(AppLifecycleState.resumed);
      await _waitUntil(() => client.runtime.connectionRefreshCount == 2);
      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(client.connectCount, 1);
      expect(client.connectedTo(host), isTrue);
    });

    test('a refresh resets the backoff and reconnects at once', () async {
      const Duration never = Duration(minutes: 10);
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(retryDelay: never);
      await _pair(client, host);
      await host.stop();
      await _waitUntil(() => !client.connectedTo(host));
      await host.boot(autoReconnect: false);

      await client.runtime.refreshConnections();

      await _waitUntil(() => client.connectedTo(host));
    });
  });

  group('dropped connection', () {
    const Duration never = Duration(minutes: 10);

    test('a request waits for the reconnect instead of failing', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(retryDelay: never);
      await _pair(client, host);
      await host.stop();
      await _waitUntil(() => !client.connectedTo(host));
      await host.boot(autoReconnect: false);

      expect((await client.fetch(host))?.bytes, host.image);
      expect(client.connectedTo(host), isTrue);
    });

    test('a request cut off half way is repeated once', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(
        retryDelay: never,
        delay: (_) => const Duration(milliseconds: 600),
      );
      // One session only, so the repeat has exactly one place to land.
      await _pair(client, host, autoConnectBack: false);

      final Future<LanSharedImage?> image = client.fetch(host);
      await _waitUntil(() => host.resolved.isNotEmpty);
      await host.stop();
      await host.boot(autoReconnect: false);

      expect((await image)?.bytes, host.image);
      // Once before the drop and once on the session that replaced it.
      expect(host.resolved.length, 2);
    });

    test('the repeat survives the second session dropping as well', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(
        retryDelay: never,
        delay: (_) => const Duration(milliseconds: 600),
      );
      await _pair(client, host);

      // A host that goes away closes both sessions of the pair, one after the
      // other, and the repeat lands on the one closing next.
      final Future<LanSharedImage?> image = client.fetch(host);
      await _waitUntil(() => host.resolved.isNotEmpty);
      await host.stop();
      await host.boot(autoReconnect: false);

      expect((await image)?.bytes, host.image);
    });

    test('a device the user disconnected is not dialled again', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(retryDelay: never);
      await _pair(client, host, autoConnectBack: false);
      final int before = client.connectCount;
      await client.trust.disconnect(host.id);

      expect(await client.fetch(host), isNull);
      expect(client.connectCount, before);
    });

    test('reconnect reports whether the host answered', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(retryDelay: never);
      await _pair(client, host);
      await host.stop();
      await _waitUntil(() => !client.connectedTo(host));

      expect(await client.trust.reconnect(host.id), isFalse);
      expect(
        client.trust.connectionFor(host.id).issue,
        LanConnectionIssue.hostUnreachable,
      );

      await host.boot(autoReconnect: false);
      expect(await client.trust.reconnect(host.id), isTrue);
      expect(client.trust.connectionFor(host.id).issue, isNull);
    });

    test('a host that revoked the pairing is reported as such', () async {
      final _Node client = await _Node.start(retryDelay: never);
      final _Node host = await _Node.start(retryDelay: never);
      await _pair(client, host);
      await host.trust.revokeTrust(client.id);
      await _waitUntil(() => !client.connectedTo(host));

      expect(await client.trust.reconnect(host.id), isFalse);
      expect(
        client.trust.connectionFor(host.id).issue,
        LanConnectionIssue.pairingRejected,
      );
    });
  });

  group('candidate hosts', () {
    test('a silent first host does not delay the next one', () async {
      final _Node client = await _Node.start();
      final _Node host = await _Node.start();
      await _pair(client, host);
      await client.trust.disconnect(host.id);
      final ServerSocket silent = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        host.port,
      );
      final List<Socket> accepted = <Socket>[];
      silent.listen(accepted.add);
      addTearDown(() async {
        for (final Socket socket in accepted) {
          socket.destroy();
        }
        await silent.close();
      });

      final Stopwatch watch = Stopwatch()..start();
      final LanPeerSession session = await client.connectTo(host, [
        '::1',
        '127.0.0.1',
      ]);

      expect(watch.elapsed, lessThan(const Duration(seconds: 3)));
      expect(accepted, isNotEmpty);
      await session.close();
    });

    test('racing hosts authenticate only one session', () async {
      final _Node client = await _Node.start(
        options: const LanTransportOptions(connectStagger: Duration.zero),
      );
      final _Node host = await _Node.start();
      await _pair(client, host, autoConnectBack: false);
      await client.trust.disconnect(host.id);
      await _waitUntil(() => !host.connectedTo(client));
      final int before = host.trust.authentications;

      final LanPeerSession session = await client.connectTo(host, [
        '127.0.0.1',
        'localhost',
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(host.trust.authentications, before + 1);

      await session.close();
      // No second session is left behind on the host.
      await _waitUntil(() => !host.connectedTo(client));
    });
  });

  test('stopping leaves no timers behind', () async {
    final _CountingScheduler scheduler = _CountingScheduler();
    final _Node client = await _Node.start(scheduler: scheduler);
    final _Node host = await _Node.start(
      scheduler: scheduler,
      imageBytes: 3 * 1024 * 1024,
      delay:
          (name) =>
              name == 'stuck' ? const Duration(seconds: 30) : Duration.zero,
    );
    await _pair(client, host);
    expect((await client.fetch(host))?.bytes, host.image);
    final Future<LanSharedImage?> stuck = client.fetch(host, name: 'stuck');
    await _waitUntil(() => host.resolved.contains('stuck'));
    await client.runtime.refreshConnections().timeout(
      const Duration(seconds: 12),
    );

    await _Node.disposeAll();
    await stuck;
    await _waitUntil(() => scheduler.active == 0);
  });

  group('send scheduler', () {
    test('keeps sequence order, bounds bulk data, favours control', () async {
      final (LanSecureSession sender, LanSecureSession receiver) =
          await _sessionPair();
      final List<Object> wire = <Object>[];
      final LanSendScheduler scheduler = LanSendScheduler(
        session: sender,
        write: wire.add,
        onFatal: (error) => fail('$error'),
        timerScheduler: const RealLanTimerScheduler(),
        flowControl: true,
        windowBytes: 512 * 1024,
      );
      final Uint8List bulk = _bytes(3 * 1024 * 1024);
      final Future<void> bulkSent = scheduler.enqueue(
        sender.prepareBinaryRecords({'kind': 'bulk'}, bulk),
        bulk: true,
      );
      await _waitUntil(() => scheduler.inFlightBytes >= scheduler.windowBytes);
      final int blockedAt = wire.length;

      await scheduler.enqueue(
        sender.prepareRecords({'kind': 'control'}),
        bulk: false,
      );
      expect(wire.length, blockedAt + 1);

      bool done = false;
      unawaited(bulkSent.then((_) => done = true));
      while (!done) {
        scheduler.acknowledge(sender.nextSendSequence - 1);
        await Future<void>.delayed(const Duration(milliseconds: 1));
      }
      expect(
        scheduler.maxObservedInFlightBytes,
        lessThanOrEqualTo(
          scheduler.windowBytes + LanProtocolV2.maxBinaryChunkBytes,
        ),
      );
      // The receiver rejects any sequence gap or reordering.
      final List<String> seen = <String>[];
      for (final Object frame in wire) {
        if (frame is Uint8List) {
          final LanBinaryEnvelope? envelope = await receiver.decryptBinaryFrame(
            frame,
          );
          if (envelope != null) {
            expect(envelope.payload, bulk);
            seen.add('bulk');
          }
        } else {
          final Map<String, dynamic>? message = await receiver.decrypt(
            Map<String, dynamic>.from(jsonDecode(frame as String) as Map),
          );
          seen.add(message!['kind'] as String);
        }
      }
      expect(seen, ['control', 'bulk']);
      scheduler.close();
    });

    test('closing fails queued messages', () async {
      final (LanSecureSession sender, _) = await _sessionPair();
      final LanSendScheduler scheduler = LanSendScheduler(
        session: sender,
        write: (_) => throw StateError('socket gone'),
        onFatal: (_) {},
        timerScheduler: const RealLanTimerScheduler(),
      );
      final Future<void> first = scheduler.enqueue(
        sender.prepareRecords({'n': 1}),
        bulk: false,
      );
      final Future<void> second = scheduler.enqueue(
        sender.prepareRecords({'n': 2}),
        bulk: false,
      );
      await expectLater(first, throwsStateError);
      await expectLater(second, throwsStateError);
      await expectLater(
        scheduler.enqueue(sender.prepareRecords({'n': 3}), bulk: false),
        throwsStateError,
      );
    });
  });

  test('concurrency follows the device', () {
    expect(LanTaskQueue.concurrencyFor(processors: 2, mobile: false), 2);
    expect(LanTaskQueue.concurrencyFor(processors: 8, mobile: false), 4);
    expect(LanTaskQueue.concurrencyFor(processors: 32, mobile: false), 6);
    expect(LanTaskQueue.concurrencyFor(processors: 8, mobile: true), 2);
    expect(LanTaskQueue.concurrencyFor(processors: 12, mobile: true), 3);
  });

  test(
    'benchmark: single image over loopback, old path vs new path',
    () async {
      for (final int size in const [
        256 * 1024,
        2 * 1024 * 1024,
        8 * 1024 * 1024,
      ]) {
        for (final (String name, LanTransportOptions options) in const [
          ('old', _oldPeer),
          ('new', LanTransportOptions()),
        ]) {
          final _Node client = await _Node.start(options: options);
          final _Node host = await _Node.start(
            options: options,
            imageBytes: size,
          );
          await _pair(client, host);
          await client.fetch(host, name: 'warmup');
          final List<int> micros = <int>[];
          for (int i = 0; i < 9; i++) {
            final Stopwatch watch = Stopwatch()..start();
            final LanSharedImage? result = await client.fetch(host, name: '$i');
            micros.add(watch.elapsedMicroseconds);
            expect(result?.bytes.length, size);
          }
          micros.sort();
          final double median = micros[micros.length ~/ 2] / 1000;
          final double throughput = size / 1048576 / (median / 1000);
          // ignore: avoid_print
          print(
            'LAN_BENCH $name size=${size ~/ 1024}KiB '
            'median=${median.toStringAsFixed(1)}ms '
            'min=${(micros.first / 1000).toStringAsFixed(1)}ms '
            'throughput=${throughput.toStringAsFixed(1)}MiB/s',
          );
          await _Node.disposeAll();
        }
      }
    },
    skip:
        Platform.environment['LAN_BENCH'] == '1'
            ? false
            : 'opt-in: LAN_BENCH=1',
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

const Duration _short = Duration(milliseconds: 100);

Uint8List _bytes(int length) {
  final Uint8List bytes = Uint8List(length);
  for (int i = 0; i < length; i++) {
    bytes[i] = (i * 31 + (i >> 11)) & 0xff;
  }
  return bytes;
}

Future<void> _waitUntil(bool Function() condition) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 10)) {
      throw TimeoutException('condition not met');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

Future<(LanSecureSession, LanSecureSession)> _sessionPair() async {
  final SimpleKeyPair a = await X25519().newKeyPair();
  final SimpleKeyPair b = await X25519().newKeyPair();
  Future<LanSecureSession> derive(
    SimpleKeyPair mine,
    SimpleKeyPair theirs,
    bool isClient,
  ) async => LanSecureSession.derive(
    localEphemeralKeyPair: mine,
    remoteEphemeralPublicKey: await theirs.extractPublicKey(),
    clientNonce: List<int>.filled(32, 1),
    serverNonce: List<int>.filled(32, 2),
    transcript: const [3],
    isClient: isClient,
  );
  return (await derive(a, b, true), await derive(b, a, false));
}

/// Pairs [client] with [host]; [port] can point at a proxy in front of it.
Future<void> _pair(
  _Node client,
  _Node host, {
  int? port,
  bool autoConnectBack = true,
}) async {
  const Set<LanSharePermission> permissions = {
    LanSharePermission.imageCache,
    LanSharePermission.downloads,
  };
  await client.trust.handlePeerDiscovered(host.peer(port: port));
  final Future<LanPairingAcceptance> pairing = client.trust
      .trustDiscoveredDevice(
        deviceId: host.id,
        permissions: permissions,
        syncSelectionReviewed: true,
      );
  await _waitUntil(() => host.trust.incomingPairingRequests.isNotEmpty);
  await host.trust.acceptIncomingPairing(
    deviceId: client.id,
    permissions: permissions,
    autoConnect: autoConnectBack,
    syncSelectionReviewed: true,
  );
  await pairing;
  await _waitUntil(() => client.connectedTo(host));
  await _waitUntil(() => host.connectedTo(client));
}

/// A device: persistent repository plus a restartable trust service/runtime.
class _Node {
  static final List<_Node> _all = <_Node>[];
  static int _seed = 1;

  final _MemoryRepository repository = _MemoryRepository();
  final LanTransportOptions options;
  final Duration retryDelay;
  final LanTimerScheduler? scheduler;
  final Future<List<String>> Function()? addresses;
  Duration Function(String name)? delay;
  Uint8List image;
  final List<String> resolved = <String>[];
  Map<int, Uint8List> downloads = const <int, Uint8List>{};
  late _Trust trust;
  late LanSharingRuntime runtime;
  int connectCount = 0;
  bool _running = false;

  _Node._(
    this.options,
    this.retryDelay,
    this.scheduler,
    this.addresses,
    this.delay,
    this.image,
  );

  static Future<_Node> start({
    LanTransportOptions options = const LanTransportOptions(),
    Duration retryDelay = LanDeviceTrustService.retryCooldown,
    LanTimerScheduler? scheduler,
    Future<List<String>> Function()? addresses,
    Duration Function(String name)? delay,
    int imageBytes = 2048,
  }) async {
    final _Node node = _Node._(
      options,
      retryDelay,
      scheduler,
      addresses,
      delay,
      _bytes(imageBytes),
    );
    _all.add(node);
    await node.boot();
    return node;
  }

  static Future<void> disposeAll() async {
    final List<_Node> nodes = _all.toList();
    _all.clear();
    for (final _Node node in nodes) {
      await node.stop();
    }
  }

  Future<void> boot({bool autoReconnect = true}) async {
    trust = _Trust(
      repository: repository,
      secureRandom: Random(_seed++),
      retryDelay: retryDelay,
      timerScheduler: scheduler,
    );
    await trust.doInitBean();
    runtime = LanSharingRuntime(
      trustService: trust,
      useServiceDiscovery: false,
      bindAddress: InternetAddress.loopbackIPv4,
      secureRandom: Random(_seed++),
      timerScheduler: scheduler,
      transportOptions: options,
      networkAddresses: addresses ?? () async => const ['127.0.0.1'],
      galleryListOverride:
          () => [
            const LanSharedGallerySummary(
              deviceId: 'x',
              deviceName: 'x',
              gid: 1,
              token: 't',
              title: 'g',
              galleryUrl: 'https://e-hentai.org/g/1/t/',
              pageCount: 1,
              category: 'Manga',
              publishTime: '',
            ),
          ],
      downloadResolver: (_, int pageIndex) async {
        final Uint8List? bytes = downloads[pageIndex];
        return bytes == null
            ? null
            : LanSharedImage(image: const {}, bytes: bytes);
      },
      imageCacheResolver: (href) async {
        final String name = Uri.parse(href).pathSegments.last;
        resolved.add(name);
        final Duration? wait = delay?.call(name);
        if (wait != null) {
          // Not a Future.delayed of the full time: tests must not leave a
          // long timer behind once the node is stopped.
          final Stopwatch watch = Stopwatch()..start();
          while (watch.elapsed < wait && _running) {
            await Future<void>.delayed(const Duration(milliseconds: 20));
          }
        }
        return LanSharedImage(
          image: const {
            'url': 'https://example.test/i.jpg',
            'height': 1.0,
            'width': 1.0,
            'originalImageUrl': null,
            'originalImageHeight': null,
            'originalImageWidth': null,
            'reloadKey': null,
            'imageHash': null,
            'path': null,
            'downloadStatus': 0,
          },
          bytes: image,
        );
      },
    );
    trust.attachConnector(_CountingConnector(this));
    _running = true;
    if (autoReconnect) {
      await runtime.doInitBean();
    } else {
      // Start listening without this device dialling out first.
      final List<TrustedLanDevice> devices = trust.trustedDevices.toList();
      trust.trustedDevices.clear();
      await runtime.doInitBean();
      trust.trustedDevices.addAll(devices);
    }
    trust.attachConnector(_CountingConnector(this));
  }

  Future<void> stop() async {
    if (!_running) {
      return;
    }
    _running = false;
    await runtime.stop();
    await trust.close();
  }

  String get id => trust.localDeviceId;

  int get port => runtime.serverPort!;

  bool connectedTo(_Node other) =>
      trust.connectionFor(other.id).state == LanPeerConnectionState.connected;

  LanDiscoveredPeer peer({int? port, List<String> hosts = const []}) =>
      LanDiscoveredPeer(
        deviceId: id,
        displayName: 'node',
        host: hosts.isEmpty ? '127.0.0.1' : hosts.first,
        candidateHosts: hosts,
        port: port ?? this.port,
        protocolVersion: 2,
        identityFingerprint: trust.localIdentityFingerprint,
        identityPublicKey: trust.localIdentityPublicKey,
      );

  Future<LanPeerSession> connectTo(_Node host, List<String> hosts) async =>
      runtime.connect(
        peer: host.peer(hosts: hosts),
        accessToken:
            (await repository.credentialsFor(host.id))!.remoteAccessToken,
        expectedIdentityPublicKey: host.trust.localIdentityPublicKey,
        expectedIdentityFingerprint: host.trust.localIdentityFingerprint,
      );

  Future<List<int>?> thumbnail(_Node host, int pageIndex) =>
      runtime.fetchPageThumbnail(
        galleryUrl: 'https://e-hentai.org/g/1/t/',
        pageIndex: pageIndex,
        sourceDeviceId: host.id,
      );

  Future<LanSharedImage?> fetch(_Node host, {String name = 'page'}) =>
      trust.requestImageCache(
        'https://e-hentai.org/s/hash/$name',
        sourceDeviceId: host.id,
      );
}

/// A 1200x1800 page.
Uint8List _testPage() =>
    img.encodePng(img.Image(width: 1200, height: 1800, numChannels: 3));

class _CountingConnector implements LanPeerConnector {
  final _Node node;

  _CountingConnector(this.node);

  @override
  Future<LanPeerSession> connect({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    final LanPeerSession session = await node.runtime.connect(
      peer: peer,
      accessToken: accessToken,
      expectedIdentityPublicKey: expectedIdentityPublicKey,
      expectedIdentityFingerprint: expectedIdentityFingerprint,
    );
    node.connectCount++;
    return session;
  }
}

class _Trust extends LanDeviceTrustService {
  int authentications = 0;

  _Trust({
    required LanTrustRepository repository,
    required Random secureRandom,
    required Duration retryDelay,
    LanTimerScheduler? timerScheduler,
  }) : super(
         repository: repository,
         secureRandom: secureRandom,
         retryDelay: retryDelay,
         timerScheduler: timerScheduler,
         deviceIdentityResolver: () async => const LanDeviceIdentityInfo(),
         registerWithGet: false,
         pairingConfirmationPresenter: (_) async => true,
       );

  @override
  Future<bool> authenticateInbound({
    required String deviceId,
    required String identityFingerprint,
    required String presentedToken,
    required List<int> challenge,
    required List<int> challengeSignature,
  }) {
    authentications++;
    return super.authenticateInbound(
      deviceId: deviceId,
      identityFingerprint: identityFingerprint,
      presentedToken: presentedToken,
      challenge: challenge,
      challengeSignature: challengeSignature,
    );
  }
}

/// TCP forwarder whose existing connections can be made to go silent.
class _Proxy {
  final ServerSocket _server;
  final List<Socket> _sockets = <Socket>[];
  int _generation = 0;
  int _deadBelow = 0;

  _Proxy._(this._server);

  int get port => _server.port;

  static Future<_Proxy> start(int target) async {
    final _Proxy proxy = _Proxy._(
      await ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
    );
    proxy._server.listen((Socket inbound) async {
      final int generation = proxy._generation++;
      final Socket outbound = await Socket.connect('127.0.0.1', target);
      proxy._sockets.addAll([inbound, outbound]);
      void forward(Socket from, Socket to) {
        from.listen(
          (data) {
            if (generation >= proxy._deadBelow) {
              to.add(data);
            }
          },
          onError: (Object _) => to.destroy(),
          onDone: to.destroy,
        );
        unawaited(to.done.catchError((Object _) {}));
      }

      forward(inbound, outbound);
      forward(outbound, inbound);
    });
    return proxy;
  }

  void blackholeExisting() => _deadBelow = _generation;

  Future<void> close() async {
    for (final Socket socket in _sockets) {
      socket.destroy();
    }
    await _server.close();
  }
}

class _FailingConnector implements LanPeerConnector {
  int attempts = 0;

  @override
  Future<LanPeerSession> connect({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    attempts++;
    throw const SocketException('unreachable');
  }
}

class _FakeTask implements LanScheduledTask {
  final void Function() callback;
  void Function()? onCancel;
  bool done = false;

  _FakeTask(this.callback);

  @override
  void cancel() {
    done = true;
    onCancel?.call();
  }
}

class _FakeScheduler implements LanTimerScheduler {
  final List<Duration> delays = <Duration>[];
  final List<_FakeTask> tasks = <_FakeTask>[];

  int get active => tasks.where((task) => !task.done).length;

  @override
  LanScheduledTask schedule(Duration delay, void Function() callback) {
    delays.add(delay);
    final _FakeTask task = _FakeTask(callback);
    tasks.add(task);
    return task;
  }

  void fireLast() {
    final _FakeTask task = tasks.last;
    task.done = true;
    task.callback();
  }
}

class _CountingScheduler implements LanTimerScheduler {
  int active = 0;

  @override
  LanScheduledTask schedule(Duration delay, void Function() callback) {
    active++;
    bool done = false;
    void finish() {
      if (!done) {
        done = true;
        active--;
      }
    }

    final Timer timer = Timer(delay, () {
      finish();
      callback();
    });
    return _FakeTask(() {})
      ..onCancel = () {
        timer.cancel();
        finish();
      };
  }
}

class _MemoryRepository implements LanTrustRepository, LanEndpointRepository {
  String? localDeviceId;
  String? localIdentitySeed;
  String? localDeviceName;
  int? listenPort;
  final Map<String, TrustedLanDevice> devices = <String, TrustedLanDevice>{};
  final Map<String, LanDeviceCredentials> credentials =
      <String, LanDeviceCredentials>{};
  final Map<String, List<LanEndpoint>> endpoints =
      <String, List<LanEndpoint>>{};

  @override
  Future<void> init() async {}

  @override
  Future<String> ensureLocalDeviceId(String Function() generator) async =>
      localDeviceId ??= generator();

  @override
  Future<String?> readLocalDeviceName() async => localDeviceName;

  @override
  Future<void> saveLocalDeviceName(String name) async => localDeviceName = name;

  @override
  Future<String?> readLocalIdentitySeed() async => localIdentitySeed;

  @override
  Future<void> saveLocalIdentitySeed(String seed) async =>
      localIdentitySeed = seed;

  @override
  Future<List<TrustedLanDevice>> loadDevices() async => devices.values.toList();

  @override
  Future<void> saveDevice(
    TrustedLanDevice device, {
    required String remoteAccessToken,
    required String inboundAccessToken,
  }) async {
    devices[device.deviceId] = device;
    credentials[device.deviceId] = LanDeviceCredentials(
      remoteAccessToken: remoteAccessToken,
      inboundAccessToken: inboundAccessToken,
    );
  }

  @override
  Future<void> updateDevice(TrustedLanDevice device) async =>
      devices[device.deviceId] = device;

  @override
  Future<LanDeviceCredentials?> credentialsFor(String deviceId) async =>
      credentials[deviceId];

  @override
  Future<void> revokeDevice(String deviceId) async {
    devices.remove(deviceId);
    credentials.remove(deviceId);
    endpoints.remove(deviceId);
  }

  @override
  Future<Map<String, List<LanEndpoint>>> loadEndpoints() async => {
    ...endpoints,
  };

  @override
  Future<void> saveEndpoints(String deviceId, List<LanEndpoint> value) async =>
      endpoints[deviceId] = value;

  @override
  Future<int?> readListenPort() async => listenPort;

  @override
  Future<void> saveListenPort(int port) async => listenPort = port;
}
