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

  test('NativeBridgeV3Handlers registers LAN model/TTS handlers on creation', () async {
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
    // Both OCR tiers: the settings pages pick between them, and each needs
    // its own row to download it.
    expect(
      ocrModels.map((m) => m['id']),
      containsAll(<String>[
        OnnxModelStore.ocrManifestId,
        OnnxModelStore.ocrTinyManifestId,
      ]),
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

  test('LanTranslationComputeExecutor uses client engineId and configuration instead of host default', () async {
    final store = LanComputeArtifactStore();
    final payloadBytes = utf8.encode(
      jsonEncode(<String, dynamic>{
        'blocks': <Map<String, dynamic>>[
          <String, dynamic>{
            'text': 'こんにちは',
            'x': 0.1,
            'y': 0.1,
            'width': 0.2,
            'height': 0.1,
          },
        ],
        'containers': const <dynamic>[],
        'targetLanguage': '简体中文',
        'mergeTextBlocks': true,
        'promptVersion': 4,
        'configuration': <String, dynamic>{
          'engineId': 'llama-ffi-translation',
          'translatorEngine': 'localGguf',
          'model': 'hy-mt2-1.8b-q4-k-m',
        },
      }),
    );
    final payloadHash = sha256.convert(payloadBytes).toString();
    expect(
      store.put(
        kind: LanComputeArtifactKind.regions,
        expectedHash: payloadHash,
        bytes: payloadBytes,
      ),
      isTrue,
    );
    final identity = LanComputeExecutorIdentity(
      deviceId: 'host-1',
      executorId: 'exec-1',
      platform: LanComputePlatform.macos,
    );
    final hostDefaultEngine = _RecordingTranslationEngine(
      id: 'apple-translation',
      ready: false,
    );
    final requestedLocalEngine = _RecordingTranslationEngine(
      id: 'llama-ffi-translation',
      ready: true,
    );
    final executor = LanTranslationComputeExecutor(
      executorIdentity: identity,
      artifactStore: store,
      engineResolver: () => hostDefaultEngine,
      engineByIdResolver: (id) =>
          id == 'llama-ffi-translation' ? requestedLocalEngine : hostDefaultEngine,
    );

    final desc = executor.descriptor;
    expect(desc.ready, isTrue);

    final outputRef = await executor
        .execute(
          LanComputeTaskRequest(
            taskId: 'task-client-tr',
            capability: LanComputeCapability.translation,
            modelHash: desc.modelHash!,
            configHash: desc.configHash!,
            input: LanComputeDataRef(
              kind: LanComputeArtifactKind.regions,
              hash: payloadHash,
              sizeBytes: payloadBytes.length,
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

    expect(hostDefaultEngine.lastRequest, isNull);
    expect(requestedLocalEngine.lastRequest, isNotNull);
    expect(
      requestedLocalEngine.lastRequest!.configuration['model'],
      'hy-mt2-1.8b-q4-k-m',
    );
    expect(requestedLocalEngine.lastRequest!.targetLanguage, '简体中文');
    final outBytes = store.get(outputRef.hash);
    expect(outBytes, isNotNull);
    final decoded = jsonDecode(utf8.decode(outBytes!)) as Map<String, dynamic>;
    expect(decoded['lines'], <String>['你好']);
  });

  test('LanOcrComputeExecutor uses client engineId, onnxModelId, and language', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp('lan_ocr_cfg_');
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
    final hostDefaultOcr = _RecordingOcrEngine(
      id: 'apple-live-text-ocr',
      ready: false,
    );
    final requestedOnnxOcr = _RecordingOcrEngine(
      id: 'onnx-ocr',
      ready: true,
    );
    final executor = LanOcrComputeExecutor(
      executorIdentity: identity,
      artifactStore: store,
      engineResolver: () => hostDefaultOcr,
      engineByIdResolver: (id) =>
          id == 'onnx-ocr' ? requestedOnnxOcr : hostDefaultOcr,
      tempDirResolver: () => tempDir,
    );

    final desc = executor.descriptor;
    expect(desc.ready, isTrue);

    final rawRequest = LanComputeTaskRequest(
      taskId: 'task-client-ocr',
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
      configuration: const <String, dynamic>{
        'engineId': 'onnx-ocr',
        'ocrEngine': 'onnx',
        'onnxModelId': 'rapidocr-ppocrv6-small-multilingual',
        'language': 'ja-JP',
      },
    );
    final roundTripped = LanComputeTaskRequest.fromJson(rawRequest.toJson());
    await executor.execute(roundTripped).future;

    expect(hostDefaultOcr.lastRequest, isNull);
    expect(requestedOnnxOcr.lastRequest, isNotNull);
    expect(
      requestedOnnxOcr.lastRequest!.configuration['onnxModelId'],
      'rapidocr-ppocrv6-small-multilingual',
    );
    expect(requestedOnnxOcr.lastRequest!.configuration['language'], 'ja-JP');
  });
}

class _RecordingTranslationEngine implements TranslationEngine {
  _RecordingTranslationEngine({required String id, required this.ready})
    : descriptor = EngineDescriptor(
        id: id,
        kind: EngineKind.translation,
        displayName: id,
        platforms: const <EnginePlatform>{EnginePlatform.macos},
      );

  @override
  final EngineDescriptor descriptor;

  final bool ready;
  TranslationEngineRequest? lastRequest;

  @override
  bool get isReady => ready;

  Future<bool> ensureReady() async => ready;

  @override
  EngineTask<TranslationResult> translate(TranslationEngineRequest request) {
    lastRequest = request;
    return EngineTask<TranslationResult>.start(
      operation: (_) async => const TranslationResult(
        translatedText: '你好',
        lines: <String>['你好'],
        groupTranslations: <String>['你好'],
      ),
    );
  }
}

class _RecordingOcrEngine implements OcrEngine {
  _RecordingOcrEngine({required String id, required this.ready})
    : descriptor = EngineDescriptor(
        id: id,
        kind: EngineKind.ocr,
        displayName: id,
        platforms: const <EnginePlatform>{EnginePlatform.macos},
      );

  @override
  final EngineDescriptor descriptor;

  final bool ready;
  OcrEngineRequest? lastRequest;

  @override
  bool get isReady => ready;

  Future<bool> ensureReady() async => ready;

  @override
  EngineTask<OcrResult> recognize(OcrEngineRequest request) {
    lastRequest = request;
    return EngineTask<OcrResult>.start(
      operation: (_) async => const OcrResult(
        blocks: [],
        imageWidth: 100,
        imageHeight: 100,
      ),
    );
  }
}
