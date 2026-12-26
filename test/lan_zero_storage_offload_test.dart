import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_image_resolver.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/utils/image_cache_util.dart';
import 'package:path/path.dart' as path;

class _MemoryTrustRepository implements LanTrustRepository {
  String? localDeviceId;
  String? localIdentitySeed;
  String? localDeviceName;
  final Map<String, TrustedLanDevice> devices = {};
  final Map<String, LanDeviceCredentials> credentials = {};

  @override
  Future<LanDeviceCredentials?> credentialsFor(String deviceId) async =>
      credentials[deviceId];

  @override
  Future<String> ensureLocalDeviceId(String Function() generator) async =>
      localDeviceId ??= generator();

  @override
  Future<String?> readLocalDeviceName() async => localDeviceName;

  @override
  Future<void> saveLocalDeviceName(String name) async {
    localDeviceName = name;
  }

  @override
  Future<void> init() async {}

  @override
  Future<List<TrustedLanDevice>> loadDevices() async => devices.values.toList();

  @override
  Future<String?> readLocalIdentitySeed() async => localIdentitySeed;

  @override
  Future<void> revokeDevice(String deviceId) async {
    devices.remove(deviceId);
    credentials.remove(deviceId);
  }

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
  Future<void> saveLocalIdentitySeed(String seed) async {
    localIdentitySeed = seed;
  }

  @override
  Future<void> updateDevice(TrustedLanDevice device) async {
    devices[device.deviceId] = device;
  }
}

LanDiscoveredPeer _peerFor(LanDeviceTrustService service, int port) =>
    LanDiscoveredPeer(
      deviceId: service.localDeviceId,
      displayName: service.localDisplayName,
      host: InternetAddress.loopbackIPv4.address,
      port: port,
      identityPublicKey: service.localIdentityPublicKey,
      identityFingerprint: service.localIdentityFingerprint,
    );

Future<void> _waitUntil(bool Function() condition) async {
  final DateTime deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(() {
    log.logDirPath = '${Directory.systemTemp.path}/jhentai-lan-zero-test-logs';
  });

  test('NativeImageResolver zero-storage mode returns base64 with zero local files', () async {
    final Directory mobileCache = await Directory.systemTemp.createTemp(
      'jh-mobile-zero-',
    );
    try {
      final List<int> fakePng = <int>[137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4];
      final NativeImageResolver resolver = NativeImageResolver(
        cacheDirectoryProvider: () async => mobileCache,
        isZeroStorageMode: () => true,
        lanUrlImageFetcher: (String url, bool forceRefresh) async {
          return (bytes: fakePng, mimeType: 'image/png');
        },
        downloadFn: (_, __, ___) async {
          fail('Should not download directly when LAN host returns bytes');
        },
      );

      final NativeImageResolveResult result = await resolver.resolveImagePath(
        url: 'https://ehgt.org/t/ab/cd/sample.png',
      );
      expect(result.filePath, isEmpty);
      expect(result.cached, isTrue);
      expect(result.mimeType, 'image/png');
      expect(base64Decode(result.imageBase64!), fakePng);
      expect(await mobileCache.list().toList(), isEmpty);
    } finally {
      await mobileCache.delete(recursive: true);
    }
  });

  test('LAN v2 fetch_url_image and upload_translation_result keep mobile disk empty', () async {
    final bool prevEnableLan = advancedSetting.enableLanSharing.value;
    final bool prevActAsServer = advancedSetting.lanActAsServer.value;
    final bool prevServerMode = advancedSetting.lanServerMode.value;
    final Directory hostImageCache = await Directory.systemTemp.createTemp(
      'jh-host-img-cache-',
    );
    final Directory hostTranslationCache = await Directory.systemTemp.createTemp(
      'jh-host-tr-cache-',
    );
    final Directory mobileImageCache = await Directory.systemTemp.createTemp(
      'jh-mobile-img-cache-',
    );
    final Directory mobileTranslationCache = await Directory.systemTemp.createTemp(
      'jh-mobile-tr-cache-',
    );

    final LanDeviceTrustService mobileTrust = LanDeviceTrustService(
      repository: _MemoryTrustRepository(),
      secureRandom: Random(11),
      registerWithGet: false,
      pairingConfirmationPresenter: (_) async => true,
    );
    final LanDeviceTrustService hostTrust = LanDeviceTrustService(
      repository: _MemoryTrustRepository(),
      secureRandom: Random(22),
      registerWithGet: false,
      pairingConfirmationPresenter: (_) async => true,
    );
    await mobileTrust.doInitBean();
    await hostTrust.doInitBean();

    final LanSharingRuntime mobileRuntime = LanSharingRuntime(
      trustService: mobileTrust,
      useServiceDiscovery: false,
      bindAddress: InternetAddress.loopbackIPv4,
      secureRandom: Random(33),
      imageCacheDirectory: mobileImageCache.path,
    );
    final LanSharingRuntime hostRuntime = LanSharingRuntime(
      trustService: hostTrust,
      useServiceDiscovery: false,
      bindAddress: InternetAddress.loopbackIPv4,
      secureRandom: Random(44),
      imageCacheDirectory: hostImageCache.path,
    );
    await mobileRuntime.doInitBean();
    await hostRuntime.doInitBean();

    try {
      advancedSetting.enableLanSharing.value = true;
      advancedSetting.lanActAsServer.value = false;
      advancedSetting.lanServerMode.value = false;

      imageTranslationService.setTranslationCacheDirectoryForTesting(
        hostTranslationCache,
      );

      // Seed an image on the host's autotemp cache directory.
      const String imageUrl = 'https://ehgt.org/t/11/22/cover.webp';
      final List<int> coverBytes = List<int>.generate(128, (i) => (i * 7) & 0xff);
      final File hostCover = File(
        path.join(hostImageCache.path, normalizedImageCacheKey(imageUrl)),
      );
      await hostCover.writeAsBytes(coverBytes, flush: true);

      // Pair mobile <-> host.
      await mobileTrust.handlePeerDiscovered(_peerFor(hostTrust, hostRuntime.serverPort!));
      final Future<LanPairingAcceptance> pairing = mobileTrust
          .trustDiscoveredDevice(
            deviceId: hostTrust.localDeviceId,
            permissions: const {
              LanSharePermission.imageCache,
              LanSharePermission.translationResults,
            },
          );
      await _waitUntil(() => hostTrust.incomingPairingRequests.isNotEmpty);
      await hostTrust.acceptIncomingPairing(
        deviceId: mobileTrust.localDeviceId,
        permissions: const {
          LanSharePermission.imageCache,
          LanSharePermission.translationResults,
        },
      );
      await pairing;

      // 1. Mobile fetches cover via encrypted LAN v2 `fetch_url_image`.
      final ({List<int> bytes, String? mimeType})? fetchedCover =
          await mobileRuntime.fetchUrlImageBytes(url: imageUrl);
      expect(fetchedCover, isNotNull);
      expect(fetchedCover!.bytes, coverBytes);
      expect(fetchedCover.mimeType, 'image/webp');
      expect(await mobileImageCache.list().toList(), isEmpty);

      // 2. Mobile uploads a translation result via `upload_translation_result`.
      final String sourceHash = sha256.convert(coverBytes).toString();
      final String persistentKey =
          sha256.convert(utf8.encode('p|$sourceHash|zh-CN')).toString();
      const ImageTranslationResult tr = ImageTranslationResult(
        status: ImageTranslationStatus.success,
        sourceText: 'テスト',
        translatedText: '测试',
        translatedGroups: <String>['测试'],
        imageWidth: 800,
        imageHeight: 1200,
      );
      final bool pushed = await mobileRuntime.pushTranslationResult(
        persistentKey: persistentKey,
        sourceHash: sourceHash,
        targetLanguage: 'zh-CN',
        result: tr,
      );
      expect(pushed, isTrue);
      expect(await mobileTranslationCache.list().toList(), isEmpty);

      // 3. Host now owns the persisted JSON & hash index and serves it back!
      expect(
        await File(path.join(hostTranslationCache.path, '$persistentKey.json')).exists(),
        isTrue,
      );
      final ({String persistentKey, ImageTranslationResult result})? roundTrip =
          await mobileRuntime.fetchTranslationResult(
            sourceHash: sourceHash,
            persistentKey: persistentKey,
            targetLanguage: 'zh-CN',
          );
      expect(roundTrip, isNotNull);
      expect(roundTrip!.result.translatedText, '测试');
    } finally {
      imageTranslationService.setTranslationCacheDirectoryForTesting(null);
      advancedSetting.enableLanSharing.value = prevEnableLan;
      advancedSetting.lanActAsServer.value = prevActAsServer;
      advancedSetting.lanServerMode.value = prevServerMode;
      await mobileRuntime.stop();
      await hostRuntime.stop();
      mobileTrust.onClose();
      hostTrust.onClose();
      await hostImageCache.delete(recursive: true);
      await hostTranslationCache.delete(recursive: true);
      await mobileImageCache.delete(recursive: true);
      await mobileTranslationCache.delete(recursive: true);
    }
  });
}
