import 'dart:async';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_protocol_v2.dart';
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

Future<void> _waitUntil(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('Timed out waiting for condition');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  setUpAll(() {
    log.logDirPath = Directory.systemTemp.path;
  });

  group('LanSecureSession encrypted binary frames', () {
    Future<(LanSecureSession client, LanSecureSession server)> makePair() async {
      final SimpleKeyPair clientKp = await X25519().newKeyPair();
      final SimpleKeyPair serverKp = await X25519().newKeyPair();
      final List<int> clientNonce = List<int>.generate(32, (i) => i + 1);
      final List<int> serverNonce = List<int>.generate(32, (i) => i + 50);
      final List<int> transcript = <int>[1, 2, 3, 4, 5];
      final LanSecureSession client = await LanSecureSession.derive(
        localEphemeralKeyPair: clientKp,
        remoteEphemeralPublicKey: await serverKp.extractPublicKey(),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        transcript: transcript,
        isClient: true,
      );
      final LanSecureSession server = await LanSecureSession.derive(
        localEphemeralKeyPair: serverKp,
        remoteEphemeralPublicKey: await clientKp.extractPublicKey(),
        clientNonce: clientNonce,
        serverNonce: serverNonce,
        transcript: transcript,
        isClient: false,
      );
      return (client, server);
    }

    test('round-trips single, chunked 1.2 MiB, and interleaved text frames', () async {
      final (client, server) = await makePair();
      try {
        // Single binary frame (< 256 KiB)
        final Uint8List small = Uint8List.fromList(
          List<int>.generate(4096, (i) => (i * 13) & 0xff),
        );
        final List<Uint8List> smallFrames = await client.encryptBinaryChunked(
          <String, dynamic>{'op': 'super_resolve_image', 'id': 'sr1'},
          small,
        );
        expect(smallFrames.length, 1);
        final LanBinaryEnvelope? smallEnv = await server.decryptBinaryFrame(
          smallFrames.single,
        );
        expect(smallEnv, isNotNull);
        expect(smallEnv!.meta['op'], 'super_resolve_image');
        expect(smallEnv.payload, equals(small));

        // Interleaved JSON text record sharing unified sequence counter
        final Map<String, dynamic> textRec = await client.encrypt(
          <String, dynamic>{'type': 'ping', 'seqCheck': true},
        );
        final Map<String, dynamic>? decodedText = await server.decrypt(textRec);
        expect(decodedText?['type'], 'ping');

        // Multi-chunk 1.2 MiB binary frame
        final Uint8List large = Uint8List.fromList(
          List<int>.generate(1200 * 1024, (i) => (i * 31 + 7) & 0xff),
        );
        final List<Uint8List> largeFrames = await client.encryptBinaryChunked(
          <String, dynamic>{'op': 'fetch_url_image', 'mimeType': 'image/png'},
          large,
        );
        expect(largeFrames.length, greaterThan(4));
        LanBinaryEnvelope? reassembled;
        for (int i = 0; i < largeFrames.length; i++) {
          final LanBinaryEnvelope? env = await server.decryptBinaryFrame(
            largeFrames[i],
          );
          if (i < largeFrames.length - 1) {
            expect(env, isNull);
          } else {
            reassembled = env;
          }
        }
        expect(reassembled, isNotNull);
        expect(reassembled!.meta['mimeType'], 'image/png');
        expect(reassembled.payload, equals(large));
        expect(client.nextSendSequence, server.nextReceiveSequence);
      } finally {
        client.close();
        server.close();
      }
    });

    test('rejects tampered binary frame MAC', () async {
      final (client, server) = await makePair();
      try {
        final List<Uint8List> frames = await client.encryptBinaryChunked(
          <String, dynamic>{'op': 'tts_synthesize'},
          Uint8List.fromList(<int>[1, 2, 3, 4, 5, 6, 7, 8]),
        );
        final Uint8List tampered = Uint8List.fromList(frames.single);
        tampered[tampered.length - 1] ^= 0xFF;
        await expectLater(
          () => server.decryptBinaryFrame(tampered),
          throwsA(isA<LanProtocolException>()),
        );
      } finally {
        client.close();
        server.close();
      }
    });
  });

  test(
    'Single bidirectional WS serves binary SR, TTS, image fetch, and model list in BOTH directions',
    () async {
      final bool prevEnableLan = advancedSetting.enableLanSharing.value;
      final bool prevActAsServer = advancedSetting.lanActAsServer.value;
      final bool prevServerMode = advancedSetting.lanServerMode.value;
      final Directory hostCache = await Directory.systemTemp.createTemp(
        'jh-bidir-bin-host-',
      );
      final Directory mobileCache = await Directory.systemTemp.createTemp(
        'jh-bidir-bin-mobile-',
      );

      final LanDeviceTrustService hostTrust = LanDeviceTrustService(
        repository: _MemoryTrustRepository(),
        secureRandom: Random(51),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      final LanDeviceTrustService mobileTrust = LanDeviceTrustService(
        repository: _MemoryTrustRepository(),
        secureRandom: Random(62),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      await hostTrust.doInitBean();
      await mobileTrust.doInitBean();

      final LanSharingRuntime hostRuntime = LanSharingRuntime(
        trustService: hostTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(73),
        imageCacheDirectory: hostCache.path,
      );
      final LanSharingRuntime mobileRuntime = LanSharingRuntime(
        trustService: mobileTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(84),
        imageCacheDirectory: mobileCache.path,
      );
      await hostRuntime.doInitBean();
      await mobileRuntime.doInitBean();

      final Uint8List bigInput = Uint8List.fromList(
        List<int>.generate(600 * 1024, (i) => (i * 17) & 0xff),
      );
      final Uint8List bigOutput = Uint8List.fromList(
        List<int>.generate(900 * 1024, (i) => (i * 23 + 3) & 0xff),
      );
      final Uint8List fakeWav = Uint8List.fromList(
        List<int>.generate(320 * 1024, (i) => (i * 5) & 0xff),
      );
      final Uint8List coverBytes = Uint8List.fromList(
        List<int>.generate(300 * 1024, (i) => (i * 11) & 0xff),
      );
      const String coverUrl = 'https://ehgt.org/t/aa/bb/big.png';
      await File(
        path.join(hostCache.path, normalizedImageCacheKey(coverUrl)),
      ).writeAsBytes(coverBytes, flush: true);

      hostRuntime.remoteModelListHandler = () async => <Map<String, dynamic>>[
        <String, dynamic>{'id': 'rapidocr-ppocrv6-small-multilingual', 'area': 'ocr'},
        <String, dynamic>{'id': 'rapidocr-ppocrv6-tiny-multilingual', 'area': 'ocr'},
      ];
      hostRuntime.remoteSuperResolveHandler = (Map<String, dynamic> params) async {
        // Confirm zero Base64: raw binary Uint8List arrived directly!
        expect(params['imageBytes'], isA<Uint8List>());
        expect(params['imageData'], isNull);
        expect(params['imageBytes'], equals(bigInput));
        return bigOutput;
      };
      hostRuntime.remoteTtsSynthesizeHandler = (Map<String, dynamic> params) async {
        return fakeWav;
      };
      mobileRuntime.remoteModelListHandler = () async => <Map<String, dynamic>>[
        <String, dynamic>{'id': 'mobile-local-model', 'area': 'ocr'},
      ];

      try {
        advancedSetting.enableLanSharing.value = true;
        advancedSetting.lanActAsServer.value = false;
        advancedSetting.lanServerMode.value = false;

        // Only HOST connects outbound -> MOBILE.
        await hostTrust.handlePeerDiscovered(
          _peerFor(mobileTrust, mobileRuntime.serverPort!),
        );
        final Future<LanPairingAcceptance> pairing = hostTrust
            .trustDiscoveredDevice(
              deviceId: mobileTrust.localDeviceId,
              permissions: const {
                LanSharePermission.imageCache,
                LanSharePermission.downloads,
                LanSharePermission.ocrCompute,
                LanSharePermission.translationCompute,
                LanSharePermission.superResolutionCompute,
              },
            );
        await _waitUntil(() => mobileTrust.incomingPairingRequests.isNotEmpty);
        await mobileTrust.acceptIncomingPairing(
          deviceId: hostTrust.localDeviceId,
          permissions: const {
            LanSharePermission.imageCache,
            LanSharePermission.downloads,
            LanSharePermission.ocrCompute,
            LanSharePermission.translationCompute,
            LanSharePermission.superResolutionCompute,
          },
        );
        await pairing;

        // BOTH directions become immediately usable over the SINGLE WebSocket!
        await _waitUntil(
          () =>
              hostTrust.hasOutboundSession(mobileTrust.localDeviceId) &&
              mobileTrust.hasOutboundSession(hostTrust.localDeviceId),
        );

        // Mobile -> Host: list models
        final List<Map<String, dynamic>>? hostModels = await mobileTrust
            .listRemoteModels(hostTrust.localDeviceId);
        expect(hostModels?.length, 2);

        // Host -> Mobile: reverse RPC over the SAME socket
        final List<Map<String, dynamic>>? mobileModels = await hostTrust
            .listRemoteModels(mobileTrust.localDeviceId);
        expect(mobileModels?.single['id'], 'mobile-local-model');

        // Mobile -> Host: 600 KiB SR input -> 900 KiB SR output via binary frames
        final List<int>? srOut = await mobileTrust.requestRemoteSuperResolve(
          deviceId: hostTrust.localDeviceId,
          params: <String, dynamic>{
            'imageBytes': bigInput,
            'modelId': 'span-hfa2k-x2',
          },
        );
        expect(srOut, equals(bigOutput));

        // Mobile -> Host: 320 KiB TTS WAV via binary frames
        final List<int>? ttsOut = await mobileTrust.requestRemoteTts(
          deviceId: hostTrust.localDeviceId,
          params: <String, dynamic>{'text': 'hello'},
        );
        expect(ttsOut, equals(fakeWav));

        // Computing for a peer does not let it manage the host's models.
        bool deleted = false;
        hostRuntime.remoteModelDeleteHandler = (String id, String? area) async {
          deleted = true;
          return true;
        };
        expect(
          await mobileTrust.requestRemoteModelDelete(
            hostTrust.localDeviceId,
            id: 'span-hfa2k-x2',
          ),
          isFalse,
        );
        expect(deleted, isFalse);

        // A gallery the host does not hold is never reported as complete.
        expect(
          await mobileTrust.peerHasCompleteGallery(
            hostTrust.localDeviceId,
            gid: 123456,
            pageCount: 3,
            original: false,
          ),
          isFalse,
        );

        // Mobile -> Host: 300 KiB URL image fetch via binary frames
        final ({List<int> bytes, String? mimeType})? fetched =
            await mobileTrust.requestUrlImage(url: coverUrl);
        expect(fetched?.mimeType, 'image/png');
        expect(fetched?.bytes, equals(coverBytes));

        expect(
          hostTrust.receivedBytesFor(mobileTrust.localDeviceId),
          greaterThanOrEqualTo(bigInput.length),
        );
        expect(
          hostTrust.sentBytesFor(mobileTrust.localDeviceId),
          greaterThanOrEqualTo(
            bigOutput.length + fakeWav.length + coverBytes.length,
          ),
        );
        // Large results travel over the TLS port and count on both sides.
        expect(
          mobileTrust.receivedBytesFor(hostTrust.localDeviceId),
          greaterThanOrEqualTo(
            bigOutput.length + fakeWav.length + coverBytes.length,
          ),
        );
        // What the phone sends is counted on the phone as well.
        expect(
          mobileTrust.sentBytesFor(hostTrust.localDeviceId),
          greaterThanOrEqualTo(bigInput.length),
        );

        // Cached images pushed to the host used to be counted on neither side.
        final List<int> pushed = List<int>.filled(200 * 1024, 5);
        final int sentBefore = mobileTrust.sentBytesFor(
          hostTrust.localDeviceId,
        );
        final int receivedBefore = hostTrust.receivedBytesFor(
          mobileTrust.localDeviceId,
        );
        await mobileTrust.pushCacheFileToServer('traffic-test', pushed);
        expect(
          mobileTrust.sentBytesFor(hostTrust.localDeviceId) - sentBefore,
          greaterThanOrEqualTo(pushed.length),
        );
        expect(
          hostTrust.receivedBytesFor(mobileTrust.localDeviceId) -
              receivedBefore,
          greaterThanOrEqualTo(pushed.length),
        );
        expect(
          hostTrust.receiveRateFor(mobileTrust.localDeviceId),
          greaterThan(0),
        );
      } finally {
        await hostRuntime.stop();
        await mobileRuntime.stop();
        hostTrust.onClose();
        mobileTrust.onClose();
        advancedSetting.enableLanSharing.value = prevEnableLan;
        advancedSetting.lanActAsServer.value = prevActAsServer;
        advancedSetting.lanServerMode.value = prevServerMode;
        if (await hostCache.exists()) {
          await hostCache.delete(recursive: true);
        }
        if (await mobileCache.exists()) {
          await mobileCache.delete(recursive: true);
        }
      }
    },
  );

  test(
    'bidirectional encrypted session syncs account pool when syncAccountPool is granted',
    () async {
      final bool prevEnableLan = advancedSetting.enableLanSharing.value;
      final List<Map<String, dynamic>> hostImported = [];
      final List<Map<String, dynamic>> mobileImported = [];
      final LanDeviceTrustService hostTrust = LanDeviceTrustService(
        repository: _MemoryTrustRepository(),
        exportAccountPoolForLan:
            () async => <Map<String, dynamic>>[
              <String, dynamic>{'slotNumber': 2, 'ipbMemberId': 2222},
            ],
        importAccountPoolFromLan: (entries) async {
          hostImported.addAll(entries);
          return entries.length;
        },
        secureRandom: Random(21),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      final LanDeviceTrustService mobileTrust = LanDeviceTrustService(
        repository: _MemoryTrustRepository(),
        exportAccountPoolForLan:
            () async => <Map<String, dynamic>>[
              <String, dynamic>{'slotNumber': 3, 'ipbMemberId': 3333},
            ],
        importAccountPoolFromLan: (entries) async {
          mobileImported.addAll(entries);
          return entries.length;
        },
        secureRandom: Random(22),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      await hostTrust.doInitBean();
      await mobileTrust.doInitBean();
      final LanSharingRuntime hostRuntime = LanSharingRuntime(
        trustService: hostTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(23),
      );
      final LanSharingRuntime mobileRuntime = LanSharingRuntime(
        trustService: mobileTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(24),
      );
      await hostRuntime.doInitBean();
      await mobileRuntime.doInitBean();

      try {
        advancedSetting.enableLanSharing.value = true;
        await hostTrust.handlePeerDiscovered(
          _peerFor(mobileTrust, mobileRuntime.serverPort!),
        );
        final Future<LanPairingAcceptance> pairing = hostTrust
            .trustDiscoveredDevice(
              deviceId: mobileTrust.localDeviceId,
              permissions: const {LanSharePermission.syncAccountPool},
            );
        await _waitUntil(() => mobileTrust.incomingPairingRequests.isNotEmpty);
        await mobileTrust.acceptIncomingPairing(
          deviceId: hostTrust.localDeviceId,
          permissions: const {LanSharePermission.syncAccountPool},
        );
        await pairing;
        await _waitUntil(
          () => hostImported.isNotEmpty && mobileImported.isNotEmpty,
        );
        expect(hostImported.any((e) => e['ipbMemberId'] == 3333), isTrue);
        expect(mobileImported.any((e) => e['ipbMemberId'] == 2222), isTrue);
      } finally {
        await hostRuntime.stop();
        await mobileRuntime.stop();
        hostTrust.onClose();
        mobileTrust.onClose();
        advancedSetting.enableLanSharing.value = prevEnableLan;
      }
    },
  );
}
