import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_identity_resolver.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/path_service.dart';

class _InMemorySecretStore implements LanSecretStore {
  final Map<String, String> _values = <String, String>{};

  @override
  Future<void> delete(String key) async => _values.remove(key);

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async => _values[key] = value;
}

class _FakeSession implements LanPeerSession {
  @override
  Future<void> close() async {}

  @override
  Future<void> get closed => Future<void>.value();

  @override
  Future<List<LanSharedGallerySummary>> listDownloadedGalleries() async =>
      const <LanSharedGallerySummary>[];

  @override
  Future<LanSharedGalleryPage> listDownloadedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) async => const LanSharedGalleryPage(
    revision: '',
    nextCursor: null,
    galleries: <LanSharedGallerySummary>[],
  );

  @override
  Future<LanSharedGalleryPage> listCachedGalleriesPage({
    String? cursor,
    int limit = 50,
    String? knownRevision,
  }) async => const LanSharedGalleryPage(
    revision: '',
    nextCursor: null,
    galleries: <LanSharedGallerySummary>[],
  );

  @override
  Future<List<LanCachedGalleryPageInfo>> fetchCachedGalleryPages(
    int gid,
  ) async => const <LanCachedGalleryPageInfo>[];

  @override
  Future<bool> pushCacheFile(String key, List<int> bytes) async => false;

  @override
  Future<bool> pushHistory(dynamic payload) async => false;

  @override
  Future<bool> pushLoginState(dynamic snapshot) async => false;

  @override
  Future<bool> requestDownloadGallery(LanRemoteDownloadRequest request) async =>
      false;

  @override
  Future<LanSharedImage?> requestImageCache(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
  }) async => null;

  @override
  Future<({
    String host,
    int port,
    String path,
    int size,
    Map<String, dynamic> image,
    String? contentType,
    String? token,
    String? certSha256,
  })?> requestImageStreamUrl(
    String imagePageHref, {
    String? galleryUrl,
    int? pageIndex,
  }) async => null;

  @override
  Future<bool> uploadLogs({
    required List<Map<String, String>> files,
    String? deviceName,
  }) async => false;
}

class _FakeConnector implements LanPeerConnector {
  final List<LanDiscoveredPeer> connectedPeers = <LanDiscoveredPeer>[];

  @override
  Future<LanPeerSession> connect({
    required LanDiscoveredPeer peer,
    required String accessToken,
    required String expectedIdentityPublicKey,
    required String expectedIdentityFingerprint,
  }) async {
    connectedPeers.add(peer);
    return _FakeSession();
  }
}

void main() {
  test('isGenericLanHostname detects blank and localhost names', () {
    expect(isGenericLanHostname(null), isTrue);
    expect(isGenericLanHostname(''), isTrue);
    expect(isGenericLanHostname('  localhost  '), isTrue);
    expect(isGenericLanHostname('LOCALHOST.localdomain'), isTrue);
    expect(isGenericLanHostname('iPhone 17 Pro'), isFalse);
    expect(isGenericLanHostname('Mac mini'), isFalse);
  });

  test('deriveDeviceBoundLanId is deterministic and valid', () {
    final String? idA1 = deriveDeviceBoundLanId(
      platform: 'ios',
      hardwareIdentifier: 'UUID-1234-ABCD',
    );
    final String? idA2 = deriveDeviceBoundLanId(
      platform: 'ios',
      hardwareIdentifier: 'UUID-1234-ABCD',
    );
    final String? idB = deriveDeviceBoundLanId(
      platform: 'ios',
      hardwareIdentifier: 'UUID-9999-ZYXW',
    );

    expect(idA1, isNotNull);
    expect(idA1, equals(idA2));
    expect(idA1, isNot(equals(idB)));
    expect(TrustedLanDevice.deviceIdPattern.hasMatch(idA1!), isTrue);
    expect(
      deriveDeviceBoundLanId(platform: 'ios', hardwareIdentifier: '   '),
      isNull,
    );
  });

  test('friendlyAppleDeviceModel maps known identifiers cleanly', () {
    expect(friendlyAppleDeviceModel('Mac16,10'), 'Mac mini');
    expect(friendlyAppleDeviceModel('iPhone18,1'), 'iPhone 17 Pro');
    expect(
      friendlyAppleDeviceModel('iPhone99,1', fallback: 'iPhone Duo'),
      'iPhone Duo',
    );
  });

  test(
    'doInitBean migrates legacy localhost name to device model and binds deviceId',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'jhentai_lan_id_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      pathService.tempDir = tempDir;

      final FileLanTrustRepository repo = FileLanTrustRepository(
        directory: tempDir,
        secretStore: _InMemorySecretStore(),
      );
      await repo.init();
      await repo.saveLocalDeviceName('localhost');

      final LanDeviceTrustService service = LanDeviceTrustService(
        repository: repo,
        registerWithGet: false,
        deviceIdentityResolver:
            () async => const LanDeviceIdentityInfo(
              deviceModelName: 'iPhone 17 Pro',
              hardwareIdentifier: 'HW-VENDOR-001',
            ),
      );
      await service.doInitBean();

      final String? expectedId = deriveDeviceBoundLanId(
        platform: Platform.operatingSystem,
        hardwareIdentifier: 'HW-VENDOR-001',
      );
      expect(service.localDeviceId, expectedId);
      expect(service.localDisplayName, 'iPhone 17 Pro');
      expect(await repo.readLocalDeviceName(), 'iPhone 17 Pro');
    },
  );

  test(
    'trusted peer rename updates persisted displayName immediately and auto-connects',
    () async {
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'jhentai_lan_rename_test_',
      );
      addTearDown(() => tempDir.delete(recursive: true));
      pathService.tempDir = tempDir;

      final FileLanTrustRepository repo = FileLanTrustRepository(
        directory: tempDir,
        secretStore: _InMemorySecretStore(),
      );
      final _FakeConnector connector = _FakeConnector();
      final DateTime now = DateTime.utc(2026, 12, 20, 12, 0, 0);

      final LanDeviceTrustService service = LanDeviceTrustService(
        repository: repo,
        connector: connector,
        registerWithGet: false,
        secureRandom: Random(42),
        clock: () => now,
        deviceIdentityResolver:
            () async => const LanDeviceIdentityInfo(
              deviceModelName: 'Mac mini',
              hardwareIdentifier: 'MAC-GUID-001',
            ),
      );
      await service.doInitBean();
      service.isEnabled = true;

      final SimpleKeyPair peerKeyPair = await Ed25519().newKeyPair();
      final SimplePublicKey peerPublicKey = await peerKeyPair.extractPublicKey();
      final String peerPubB64 = base64UrlEncode(
        peerPublicKey.bytes,
      ).replaceAll('=', '');
      final String peerFingerprint = TrustedLanDevice.fingerprintForPublicKey(
        peerPubB64,
      );
      const String peerId = 'jht_peer_device_0123456789';

      final LanDiscoveredPeer originalPeer = LanDiscoveredPeer(
        deviceId: peerId,
        displayName: 'iPhone 17 Pro',
        host: '192.168.1.50',
        port: 50239,
        identityPublicKey: peerPubB64,
        identityFingerprint: peerFingerprint,
        protocolVersion: 2,
      );

      await service.completePairing(
        peer: originalPeer,
        remoteAccessToken: 'a' * 48,
        permissions: const {LanSharePermission.downloads},
        autoConnect: true,
      );

      final LanDiscoveredPeer renamedPeer = LanDiscoveredPeer(
        deviceId: peerId,
        displayName: 'My Renamed Phone',
        host: '192.168.1.51',
        port: 50240,
        identityPublicKey: peerPubB64,
        identityFingerprint: peerFingerprint,
        protocolVersion: 2,
      );

      // Same timestamp (within 5-minute window) — rename must still persist.
      await service.handlePeerDiscovered(renamedPeer);

      expect(service.deviceById(peerId)?.displayName, 'My Renamed Phone');
      final List<TrustedLanDevice> persisted = await repo.loadDevices();
      expect(
        persisted.firstWhere((d) => d.deviceId == peerId).displayName,
        'My Renamed Phone',
      );
      expect(connector.connectedPeers.map((p) => p.deviceId), [peerId]);
      expect(connector.connectedPeers.first.displayName, 'My Renamed Phone');

      await service.close();
      peerKeyPair.destroy();
    },
  );
}
