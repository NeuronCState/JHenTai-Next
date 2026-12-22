import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/bridge/native_bridge_v3_handlers.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart'
    hide SuperResolutionEngine;
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/lan_compute_executors.dart';
import 'package:jhentai/src/service/lan_compute_protocol.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/reader_page_super_resolution_service.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';

class _NoTextOcrEngine implements OcrEngine {
  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'fake-no-text-ocr',
    kind: EngineKind.ocr,
    displayName: 'Fake No-Text OCR',
    platforms: <EnginePlatform>{
      EnginePlatform.macos,
      EnginePlatform.ios,
      EnginePlatform.android,
      EnginePlatform.linux,
      EnginePlatform.windows,
    },
  );

  @override
  bool get isReady => true;

  @override
  EngineTask<OcrResult> recognize(OcrEngineRequest request) {
    return EngineTask<OcrResult>.start(
      operation: (EngineTaskContext _) async {
        throw const EngineException(
          code: 'no_text',
          message: 'No text detected',
          engineId: 'fake-no-text-ocr',
        );
      },
    );
  }
}

void main() {
  test('SuperResolutionSetting defaults to ONNX and migrates empty legacy ncnnVulkan', () {
    final fresh = SuperResolutionSetting();
    expect(fresh.engine.value, SuperResolutionEngine.onnx);

    final migrated = SuperResolutionSetting()
      ..applyBeanConfig(jsonEncode({'engine': 'ncnnVulkan'}));
    expect(migrated.engine.value, SuperResolutionEngine.onnx);

    if (!Platform.isIOS) {
      final keptCustomPath = SuperResolutionSetting()
        ..applyBeanConfig(
          jsonEncode({
            'engine': 'ncnnVulkan',
            'modelDirectoryPath': '/tmp/custom-ncnn',
          }),
        );
      expect(keptCustomPath.engine.value, SuperResolutionEngine.ncnnVulkan);
    }
  });

  test('LanDeviceTrustService tracks inbound authenticated sessions as connected', () {
    final trust = LanDeviceTrustService(registerWithGet: false);
    final peer = TrustedLanDevice(
      deviceId: 'peer-inbound-1',
      displayName: 'iPhone Duo',
      identityPublicKey: 'pk',
      identityFingerprint: 'fp',
      permissions: const {LanSharePermission.downloads},
      autoConnect: true,
      syncSelectionReviewed: false,
      pairedAt: DateTime.utc(2026, 12, 21),
      lastSeenAt: DateTime.utc(2026, 12, 21),
      lastConnectedAt: null,
      protocolVersion: 2,
    );
    trust.trustedDevices.add(peer);

    expect(
      trust.connectionFor(peer.deviceId).state,
      LanPeerConnectionState.offline,
    );

    trust.registerInboundSession(peer.deviceId);
    expect(
      trust.connectionFor(peer.deviceId).state,
      LanPeerConnectionState.connected,
    );

    trust.unregisterInboundSession(peer.deviceId);
    expect(
      trust.connectionFor(peer.deviceId).state,
      LanPeerConnectionState.offline,
    );
  });

  test('NativeBridgeV3Handlers registers LAN model/TTS handlers on creation and hides ocrTiny', () async {
    final trust = LanDeviceTrustService(registerWithGet: false);
    final runtime = LanSharingRuntime(
      trustService: trust,
      useServiceDiscovery: false,
    );
    final handlers = NativeBridgeV3Handlers(lanRuntime: runtime);

    expect(runtime.remoteModelListHandler, isNotNull);
    expect(runtime.remoteModelDownloadHandler, isNotNull);
    expect(runtime.remoteModelDeleteHandler, isNotNull);
    expect(runtime.remoteModelSelectHandler, isNotNull);
    expect(runtime.remoteTtsSynthesizeHandler, isNotNull);
    expect(runtime.remoteSuperResolveHandler, isNotNull);

    final list = await handlers.handleAIListModels();
    final models = (list['models'] as List).cast<Map<String, dynamic>>();
    final ocrModels = models.where((m) => m['area'] == 'ocr').toList();
    expect(ocrModels.map((m) => m['id']), contains(OnnxModelStore.ocrManifestId));
    expect(
      ocrModels.map((m) => m['id']),
      isNot(contains(OnnxModelStore.ocrTinyManifestId)),
    );
  });

  test('LanOcrComputeExecutor maps no_text to empty blocks instead of failing', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp('lan_ocr_test_');
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final store = LanComputeArtifactStore();
    final List<int> inputBytes = utf8.encode('fake-image');
    final String inputHash = sha256.convert(inputBytes).toString();
    expect(
      store.put(
        kind: LanComputeArtifactKind.image,
        expectedHash: inputHash,
        bytes: inputBytes,
      ),
      isTrue,
    );
    final identity = LanComputeExecutorIdentity(
      deviceId: 'host-1',
      executorId: 'exec-1',
      platform: LanComputePlatform.macos,
    );
    final executor = LanOcrComputeExecutor(
      executorIdentity: identity,
      artifactStore: store,
      engineResolver: _NoTextOcrEngine.new,
      tempDirResolver: () => tempDir,
    );
    final desc = executor.descriptor;
    expect(desc.ready, isTrue);

    final outputRef = await executor
        .execute(
          LanComputeTaskRequest(
            taskId: 'task-no-text',
            capability: LanComputeCapability.ocr,
            modelHash: desc.modelHash!,
            configHash: desc.configHash!,
            input: LanComputeDataRef(
              kind: LanComputeArtifactKind.image,
              hash: inputHash,
              sizeBytes: inputBytes.length,
            ),
            deadlineEpochMs:
                DateTime.now().add(const Duration(seconds: 30)).millisecondsSinceEpoch,
            executor: identity,
            commitGate: LanComputeCommitGate(
              targetId: 't1',
              generation: 1,
              gateId: 'g1',
            ),
            schemaHash: LanComputeProtocol.schemaHash,
          ),
        )
        .future;
    final outBytes = store.get(outputRef.hash);
    expect(outBytes, isNotNull);
    final decoded = jsonDecode(utf8.decode(outBytes!)) as Map<String, dynamic>;
    expect(decoded['blocks'], isEmpty);
  });

  test('ReaderPageSuperResolutionService outputPathFor includes selected SR model id and scale lookup works', () {
    final prevModelId = superResolutionSetting.onnxModelId.value;
    addTearDown(() => superResolutionSetting.onnxModelId.value = prevModelId);

    final service = ReaderPageSuperResolutionService(cacheDirectoryPath: '/tmp/sr_test');
    final img = GalleryImage(url: 'https://example.com/1.png', path: '/tmp/1.png');

    superResolutionSetting.onnxModelId.value = 'span-hfa2k-x2';
    final pathX2 = service.outputPathFor(galleryKey: 'g1', pageIndex: 0, image: img);
    expect(OnnxModelStore.instance.superResolutionScaleFor('span-hfa2k-x2'), 2);

    superResolutionSetting.onnxModelId.value = 'span-x4-nomosuni';
    final pathX4 = service.outputPathFor(galleryKey: 'g1', pageIndex: 0, image: img);
    expect(OnnxModelStore.instance.superResolutionScaleFor('span-x4-nomosuni'), 4);

    expect(pathX2, isNot(equals(pathX4)));
  });
}
