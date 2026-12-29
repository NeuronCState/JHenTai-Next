import 'dart:io';

import 'package:jhentai/src/service/inference_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';

import 'api_translation_engine.dart';
import 'apple_engine_adapters.dart';
import 'ctd_engine_adapter.dart';
import 'bubble_segmentation_engine_adapter.dart';
import 'context_translation_contract.dart';
import 'engine_contract.dart';
import 'gguf_model_store.dart';
import 'llama_cpp_ffi_engine.dart';
import 'llama_server_translation_engine.dart';
import 'local_translation_model_catalog.dart';
import 'migan_inpaint_engine.dart';
import 'model_catalog.dart';
import 'manga_ocr_engine_adapter.dart';
import 'onnx_engine_adapters.dart';
import 'ppocr_det_engine_adapter.dart';
import '../inference/inference_task.dart';
import '../inference/onnx_model_store.dart';
import '../inference/onnx_vision_worker.dart';

EnginePlatform get currentEnginePlatform {
  if (Platform.isAndroid) {
    return EnginePlatform.android;
  }
  if (Platform.isIOS) {
    return EnginePlatform.ios;
  }
  if (Platform.isLinux) {
    return EnginePlatform.linux;
  }
  if (Platform.isMacOS) {
    return EnginePlatform.macos;
  }
  if (Platform.isWindows) {
    return EnginePlatform.windows;
  }
  return EnginePlatform.unknown;
}

class EngineCapabilityDecision {
  const EngineCapabilityDecision({
    required this.supported,
    required this.reason,
  });

  final bool supported;
  final String reason;
}

/// Capability is calculated from registered adapters. There is no OCR-specific
/// translation branch here, so a future adapter can be added without changing
/// the read-page service or pretending an unavailable model exists.
class EngineCapabilityMatrix {
  const EngineCapabilityMatrix();

  EngineCapabilityDecision evaluate({
    required OcrEngine? ocr,
    required TranslationEngine? translation,
    EnginePlatform? platform,
  }) {
    if (ocr == null || translation == null) {
      return const EngineCapabilityDecision(
        supported: false,
        reason: 'Required engine adapter is not registered.',
      );
    }
    final EnginePlatform resolvedPlatform = platform ?? currentEnginePlatform;
    if (!ocr.descriptor.supports(resolvedPlatform) ||
        !translation.descriptor.supports(resolvedPlatform)) {
      return const EngineCapabilityDecision(
        supported: false,
        reason:
            'The selected engine combination is unavailable on this platform.',
      );
    }
    if (!ocr.isReady || !translation.isReady) {
      return const EngineCapabilityDecision(
        supported: false,
        reason: 'The selected engine is not ready for execution.',
      );
    }
    return const EngineCapabilityDecision(
      supported: true,
      reason: 'The selected OCR and translation engines can be composed.',
    );
  }
}

class EngineRegistry {
  EngineRegistry({
    InferenceService Function()? inferenceResolver,
    ImageTranslationSetting? setting,
    CtdDetectionRunner? ctdRunner,
    CtdDetectionRunner? ppocrDetRunner,
    BubbleDetectionRunner? bubbleRunner,
    DetectionEngine? detectionEngine,
    DetectionEngine? ppocrDetDetectionEngine,
    DetectionEngine? bubbleDetectionEngine,
    InpaintEngine? inpaintEngine,
    this.capabilityMatrix = const EngineCapabilityMatrix(),
  }) : _inferenceResolver = inferenceResolver ?? (() => inferenceService),
       _setting = setting ?? imageTranslationSetting {
    registerOcr(
      OnnxOcrEngineAdapter(resolver: () => _inferenceResolver().ocrEngine),
    );
    registerOcr(
      MangaOcrEngineAdapter(fallbackResolver: () => _ocr['onnx-ocr']!),
    );
    registerOcr(AppleLiveTextOcrEngine());
    final ApiTranslationEngine apiTranslation = ApiTranslationEngine(
      setting: _setting,
    );
    registerTranslation(apiTranslation);
    registerContextTranslation(apiTranslation);
    registerTranslation(AppleTranslationEngine());
    final LlamaServerTranslationEngine llamaServer =
        LlamaServerTranslationEngine(setting: _setting);
    registerTranslation(llamaServer);
    registerContextTranslation(llamaServer);
    final LlamaCppFfiTranslationEngine llamaFfi = LlamaCppFfiTranslationEngine(
      setting: _setting,
    );
    registerTranslation(llamaFfi);
    registerContextTranslation(llamaFfi);
    registerSuperResolution(
      OnnxSuperResolutionEngineAdapter(
        resolver: () => _inferenceResolver().superResolutionEngine,
      ),
    );
    final OnnxVisionIsolateRunner visionRunner = OnnxVisionIsolateRunner(
      detectionProviderResolver:
          () => _inferenceResolver().providersFor(InferenceDomain.detection),
      inpaintingProviderResolver:
          () => _inferenceResolver().providersFor(InferenceDomain.inpainting),
      detectionSafetyConfigResolver:
          (String hash) =>
              _inferenceResolver().sessionConfigFor(InferenceDomain.detection, hash),
      inpaintingSafetyConfigResolver:
          (String hash) => _inferenceResolver().sessionConfigFor(
            InferenceDomain.inpainting,
            hash,
          ),
      onDetectionCanaryStarted:
          (String hash, providers) => _inferenceResolver().recordCanaryStarted(
            InferenceDomain.detection,
            hash,
            providers,
          ),
      onDetectionCanarySucceeded:
          (String hash, providers) => _inferenceResolver()
              .recordCanarySucceeded(InferenceDomain.detection, hash, providers),
      onDetectionCanaryFailed:
          (String hash, providers, Object error) => _inferenceResolver()
              .recordCanaryFailed(
                InferenceDomain.detection,
                hash,
                providers,
                error,
              ),
      onInpaintingCanaryStarted:
          (String hash, providers) => _inferenceResolver().recordCanaryStarted(
            InferenceDomain.inpainting,
            hash,
            providers,
          ),
      onInpaintingCanarySucceeded:
          (String hash, providers) =>
              _inferenceResolver().recordCanarySucceeded(
                InferenceDomain.inpainting,
                hash,
                providers,
              ),
      onInpaintingCanaryFailed:
          (String hash, providers, Object error) => _inferenceResolver()
              .recordCanaryFailed(
                InferenceDomain.inpainting,
                hash,
                providers,
                error,
              ),
    );
    _inferenceResolver().registerVisionLifecycle(
      closeSessions: visionRunner.closeSessions,
      dispose: visionRunner.dispose,
    );
    registerDetection(
      detectionEngine ??
          CtdDetectionEngineAdapter(
            ready:
                ctdRunner == null
                    ? () =>
                        visionRunner.isModelReady(
                          OnnxModelStore.ctdDetectionManifestId,
                        ) &&
                        visionRunner.detectionProviderResolver().isNotEmpty
                    : null,
            runner:
                ctdRunner ??
                (
                  String imagePath,
                  EngineCancellationToken cancellation,
                  void Function(double progress) onProgress,
                ) async {
                  final InferenceCancellationToken token =
                      InferenceCancellationToken();
                  final subscription = cancellation.onCancel.listen(
                    token.cancel,
                  );
                  try {
                    return await visionRunner.detectCtd(
                      imagePath: imagePath,
                      cancellationToken: token,
                      onProgress: onProgress,
                    );
                  } finally {
                    await subscription.cancel();
                  }
                },
          ),
    );
    registerDetection(
      ppocrDetDetectionEngine ??
          PpocrDetDetectionEngineAdapter(
            ready:
                ppocrDetRunner == null
                    ? () =>
                        visionRunner.isPpocrDetReady() &&
                        visionRunner.detectionProviderResolver().isNotEmpty
                    : null,
            runner:
                ppocrDetRunner ??
                (
                  String imagePath,
                  EngineCancellationToken cancellation,
                  void Function(double progress) onProgress,
                ) async {
                  final InferenceCancellationToken token =
                      InferenceCancellationToken();
                  final subscription = cancellation.onCancel.listen(
                    token.cancel,
                  );
                  try {
                    return await visionRunner.detectPpocrDet(
                      imagePath: imagePath,
                      cancellationToken: token,
                      onProgress: onProgress,
                    );
                  } finally {
                    await subscription.cancel();
                  }
                },
          ),
    );
    registerDetection(
      bubbleDetectionEngine ??
          BubbleSegmentationEngineAdapter(
            ready:
                bubbleRunner == null
                    ? () =>
                        visionRunner.isModelReady(
                          OnnxModelStore.bubbleSegmentationManifestId,
                        ) &&
                        visionRunner.detectionProviderResolver().isNotEmpty
                    : null,
            runner:
                bubbleRunner ??
                (
                  String imagePath,
                  EngineCancellationToken cancellation,
                  void Function(double progress) onProgress,
                ) async {
                  final InferenceCancellationToken token =
                      InferenceCancellationToken();
                  final subscription = cancellation.onCancel.listen(
                    token.cancel,
                  );
                  try {
                    return await visionRunner.detectBubbles(
                      imagePath: imagePath,
                      cancellationToken: token,
                      onProgress: onProgress,
                    );
                  } finally {
                    await subscription.cancel();
                  }
                },
          ),
    );
    final OnnxVisionInpaintingEngine miganInference =
        OnnxVisionInpaintingEngine(runner: visionRunner);
    final OnnxVisionBigLamaInpaintingEngine bigLamaInference =
        OnnxVisionBigLamaInpaintingEngine(runner: visionRunner);
    registerInpaint(
      inpaintEngine ??
          MiganOnnxInpaintEngineAdapter(resolver: () => miganInference),
    );
    registerInpaint(
      BigLamaInt8OnnxInpaintEngineAdapter(resolver: () => bigLamaInference),
    );
    final OnnxModelCatalog onnxCatalog = OnnxModelCatalog();
    final OnnxModelDownloadManager onnxDownloads = OnnxModelDownloadManager();
    final LocalTranslationModelCatalog localCatalog =
        LocalTranslationModelCatalog();
    final GgufModelDownloadManager localDownloads = GgufModelDownloadManager();
    _modelCatalog = CompositeModelCatalog(<ModelCatalog>[
      onnxCatalog,
      localCatalog,
    ]);
    _modelDownloadManager = CompositeModelDownloadManager(
      catalog: _modelCatalog,
      routes: <String, ModelDownloadManager>{
        for (final ModelDescriptor model in onnxCatalog.models)
          model.id: onnxDownloads,
        for (final ModelDescriptor model in localCatalog.models)
          model.id: localDownloads,
      },
    );
  }

  final InferenceService Function() _inferenceResolver;
  final ImageTranslationSetting _setting;
  final EngineCapabilityMatrix capabilityMatrix;
  final Map<String, OcrEngine> _ocr = <String, OcrEngine>{};
  final Map<String, TranslationEngine> _translations =
      <String, TranslationEngine>{};
  final Map<String, ContextTranslationEngine> _contextTranslations =
      <String, ContextTranslationEngine>{};
  final Map<String, DetectionEngine> _detection = <String, DetectionEngine>{};
  final Map<String, InpaintEngine> _inpaint = <String, InpaintEngine>{};
  final Map<String, SuperResolutionEngine> _superResolution =
      <String, SuperResolutionEngine>{};
  late final ModelCatalog _modelCatalog;
  late final ModelDownloadManager _modelDownloadManager;

  void registerOcr(OcrEngine engine) =>
      _put(_ocr, engine.descriptor.id, engine);
  void registerTranslation(TranslationEngine engine) =>
      _put(_translations, engine.descriptor.id, engine);
  void registerContextTranslation(ContextTranslationEngine engine) =>
      _put(_contextTranslations, engine.descriptor.id, engine);
  void registerDetection(DetectionEngine engine) =>
      _put(_detection, engine.descriptor.id, engine);
  void registerInpaint(InpaintEngine engine) =>
      _put(_inpaint, engine.descriptor.id, engine);
  void registerSuperResolution(SuperResolutionEngine engine) =>
      _put(_superResolution, engine.descriptor.id, engine);

  void _put<T>(Map<String, T> target, String id, T engine) {
    if (target.containsKey(id)) {
      throw StateError('Engine adapter already registered: $id');
    }
    target[id] = engine;
  }

  OcrEngine? findOcr(String id) => _ocr[id];
  TranslationEngine? findTranslation(String id) => _translations[id];
  ContextTranslationEngine? findContextTranslation(String id) =>
      _contextTranslations[id];
  DetectionEngine? findDetection(String id) => _detection[id];
  InpaintEngine? findInpaint(String id) => _inpaint[id];
  SuperResolutionEngine? findSuperResolution(String id) => _superResolution[id];
  ModelCatalog get modelCatalog => _modelCatalog;
  ModelDownloadManager get modelDownloadManager => _modelDownloadManager;

  OcrEngine get selectedOcr {
    final String id = switch (_setting.ocrEngine.value) {
      ImageOcrEngine.appleLiveText => 'apple-live-text-ocr',
      ImageOcrEngine.onnx => 'onnx-ocr',
      ImageOcrEngine.mangaOcr => 'manga-ocr',
    };
    return _ocr[id]!;
  }

  TranslationEngine get selectedTranslation {
    final String id;
    switch (_setting.translatorEngine.value) {
      case ImageTranslationEngine.appleOnDevice:
        id = 'apple-translation';
      case ImageTranslationEngine.api:
        id = 'api-translation';
      case ImageTranslationEngine.localGguf:
        // On desktop, prefer the resident GPU llama-server when available
        // (bundled in Full packages or user-configured) for continuous batching
        // and zero per-page reload; fall back to in-process llama.cpp FFI.
        final bool isDesktop =
            Platform.isLinux || Platform.isMacOS || Platform.isWindows;
        final TranslationEngine? server = _translations['llama-server-translation'];
        id =
            (isDesktop &&
                    server is LlamaServerTranslationEngine &&
                    server.hasExecutable)
                ? 'llama-server-translation'
                : 'llama-ffi-translation';
    }
    return _translations[id]!;
  }

  /// Context translation is an independent capability. A regular
  /// [TranslationEngine] is never treated as context-capable implicitly.
  ContextTranslationEngine? get selectedContextTranslation =>
      findContextTranslation(selectedTranslation.descriptor.id);

  EngineCapabilityDecision evaluateSelected({EnginePlatform? platform}) =>
      capabilityMatrix.evaluate(
        ocr: selectedOcr,
        translation: selectedTranslation,
        platform: platform,
      );
}

final EngineRegistry engineRegistry = EngineRegistry();
