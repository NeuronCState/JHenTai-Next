import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';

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
    await Future<void>.delayed(const Duration(milliseconds: 25));
  }
}

void main() {
  setUpAll(() {
    log.logDirPath = Directory.systemTemp.path;
  });

  test(
    'Host-initiated LAN connection establishes reverse session for model list and SR',
    () async {
      final bool prevEnableLan = advancedSetting.enableLanSharing.value;
      final bool prevActAsServer = advancedSetting.lanActAsServer.value;
      final bool prevServerMode = advancedSetting.lanServerMode.value;
      final Directory tempDir = await Directory.systemTemp.createTemp(
        'jh-lan-bidir-e2e-',
      );

      final LanDeviceTrustService hostTrust = LanDeviceTrustService(
        repository: _MemoryTrustRepository(),
        secureRandom: Random(101),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      final _MemoryTrustRepository mobileRepository = _MemoryTrustRepository();
      final LanDeviceTrustService mobileTrust = LanDeviceTrustService(
        repository: mobileRepository,
        secureRandom: Random(202),
        registerWithGet: false,
        pairingConfirmationPresenter: (_) async => true,
      );
      await hostTrust.doInitBean();
      await mobileTrust.doInitBean();

      final LanSharingRuntime hostRuntime = LanSharingRuntime(
        trustService: hostTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(303),
        imageCacheDirectory: tempDir.path,
      );
      final LanSharingRuntime mobileRuntime = LanSharingRuntime(
        trustService: mobileTrust,
        useServiceDiscovery: false,
        bindAddress: InternetAddress.loopbackIPv4,
        secureRandom: Random(404),
        imageCacheDirectory: tempDir.path,
      );
      await hostRuntime.doInitBean();
      await mobileRuntime.doInitBean();

      final List<int> samplePng = <int>[
        137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82,
      ];
      final List<int> fakeUpscaledPng = <int>[
        ...samplePng,
        1, 2, 3, 4, 5, 6, 7, 8, 9, 10,
      ];

      const String smallOcrId = 'rapidocr-ppocrv6-small-multilingual';
      hostRuntime.remoteModelListHandler = () async => <Map<String, dynamic>>[
        <String, dynamic>{
          'id': smallOcrId,
          'area': 'ocr',
          'name': 'PP-OCRv6 small',
          'isInstalled': true,
          'isDownloading': false,
          'isSelected': true,
          'progress': 1.0,
        },
        <String, dynamic>{
          'id': OnnxModelStore.ocrTinyManifestId,
          'area': 'ocr',
          'name': 'PP-OCRv6 tiny',
          'isInstalled': false,
          'isDownloading': false,
          'isSelected': false,
          'progress': 0.0,
        },
        <String, dynamic>{
          'id': 'span-hfa2k-x2',
          'area': 'superResolution',
          'architecture': 'SPAN',
          'name': 'HFA2k SPAN (x2)',
          'isInstalled': true,
          'isDownloading': false,
          'isSelected': true,
          'progress': 1.0,
        },
      ];
      hostRuntime.remoteSuperResolveHandler = (Map<String, dynamic> params) async {
        expect(params['imageBytes'] ?? params['imageData'], isNotEmpty);
        return fakeUpscaledPng;
      };

      try {
        advancedSetting.enableLanSharing.value = true;
        advancedSetting.lanActAsServer.value = false;
        advancedSetting.lanServerMode.value = false;

        // Reproduce the exact bug: HOST initiates outbound pairing/connection -> MOBILE!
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

        // Wait for mobile to open the reverse outbound session to host via auth['serverPort'].
        await _waitUntil(
          () => mobileTrust.hasOutboundSession(hostTrust.localDeviceId),
        );
        expect(
          hostTrust.hasOutboundSession(mobileTrust.localDeviceId),
          isTrue,
        );
        expect(
          mobileTrust.hasOutboundSession(hostTrust.localDeviceId),
          isTrue,
        );

        // Mobile lists remote models on Host (must include PP-OCRv6 small, tiny, and SR).
        final List<Map<String, dynamic>>? models = await mobileTrust
            .listRemoteModels(hostTrust.localDeviceId);
        expect(models, isNotNull);
        final Set<String> ids =
            models!.map((m) => m['id'].toString()).toSet();
        expect(ids, contains(smallOcrId));
        expect(ids, contains(OnnxModelStore.ocrTinyManifestId));
        expect(ids, contains('span-hfa2k-x2'));

        // Mobile triggers remote super-resolution on Host.
        final List<int>? upscaled = await mobileTrust.requestRemoteSuperResolve(
          deviceId: hostTrust.localDeviceId,
          params: <String, dynamic>{
            'imageData': 'iVBORw0KGgoAAAANSUhEUg',
            'modelId': 'span-hfa2k-x2',
          },
        );
        expect(upscaled, equals(fakeUpscaledPng));

        // A phone that reconnects has two sessions for a while. The end of the
        // old one must not cancel work requested over the new one.
        Future<LanPeerSession> dial() => mobileRuntime.connect(
          peer: _peerFor(hostTrust, hostRuntime.serverPort!),
          accessToken:
              mobileRepository
                  .credentials[hostTrust.localDeviceId]!
                  .remoteAccessToken,
          expectedIdentityPublicKey: hostTrust.localIdentityPublicKey,
          expectedIdentityFingerprint: hostTrust.localIdentityFingerprint,
        );
        final LanPeerSession oldSession = await dial();
        final LanPeerSession newSession = await dial();
        final List<String> ended = <String>[];
        hostRuntime.onPeerSessionClosed = ended.add;
        final Completer<String> started = Completer<String>();
        final Completer<void> gate = Completer<void>();
        hostRuntime.remoteSuperResolveHandler =
            (Map<String, dynamic> params) async {
              started.complete(params['_sessionKey'] as String);
              await gate.future;
              return fakeUpscaledPng;
            };
        final Future<List<int>?> work = (newSession
                as LanModelManagementSession)
            .requestRemoteSuperResolve(<String, dynamic>{
              'imageBytes': samplePng,
            });
        final String workingSession = await started.future;
        await oldSession.close();
        await _waitUntil(() => ended.isNotEmpty);
        expect(ended, isNot(contains(workingSession)));
        gate.complete();
        expect(await work, equals(fakeUpscaledPng));
        await newSession.close();
        await _waitUntil(() => ended.contains(workingSession));

        // Verify Host recorded both received and sent traffic bytes.
        expect(hostTrust.receivedBytesFor(mobileTrust.localDeviceId), greaterThan(0));
        expect(hostTrust.sentBytesFor(mobileTrust.localDeviceId), greaterThan(0));
      } finally {
        await hostRuntime.stop();
        await mobileRuntime.stop();
        hostTrust.onClose();
        mobileTrust.onClose();
        advancedSetting.enableLanSharing.value = prevEnableLan;
        advancedSetting.lanActAsServer.value = prevActAsServer;
        advancedSetting.lanServerMode.value = prevServerMode;
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      }
    },
  );
}
