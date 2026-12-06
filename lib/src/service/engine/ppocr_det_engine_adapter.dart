import 'ctd_engine_adapter.dart';
import 'engine_contract.dart';

const Set<EnginePlatform> _ppocrDetPlatforms = <EnginePlatform>{
  EnginePlatform.android,
  EnginePlatform.ios,
  EnginePlatform.linux,
  EnginePlatform.macos,
  EnginePlatform.windows,
};

/// Lightweight optional alternative to CTD backed by PP-OCRv6 det small.
class PpocrDetDetectionEngineAdapter implements DetectionEngine {
  PpocrDetDetectionEngineAdapter({this.runner, bool Function()? ready})
    : _ready = ready;

  final CtdDetectionRunner? runner;
  final bool Function()? _ready;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'ppocr-v6-det-small',
    kind: EngineKind.detection,
    displayName: 'PP-OCRv6 det small (lightweight)',
    platforms: _ppocrDetPlatforms,
  );

  @override
  bool get isReady => runner != null && (_ready?.call() ?? true);

  @override
  EngineTask<DetectionResult> detect(
    EngineImageRequest request,
  ) => EngineTask<DetectionResult>.start(
    operation: (EngineTaskContext context) async {
      final CtdDetectionRunner? run = runner;
      if (run == null) {
        throw EngineException(
          code: 'model_unavailable',
          message:
              'PP-OCRv6 det small has no verified model artifact or runner installed.',
          engineId: descriptor.id,
        );
      }
      context.report(EngineTaskStage.loading, 0);
      final CtdDetectionOutput output = await run(
        request.imagePath,
        context.cancellation,
        (double progress) =>
            context.report(EngineTaskStage.processing, progress),
      );
      context.cancellation.throwIfCancelled();
      final List<PolygonMask> masks = output.polygonMasks
          .where((PolygonMask mask) => mask.isValid)
          .toList(growable: false);
      if (masks.length != output.polygonMasks.length) {
        throw EngineException(
          code: 'invalid_output',
          message: 'PP-OCRv6 det returned an invalid polygon mask.',
          engineId: descriptor.id,
        );
      }
      context.report(EngineTaskStage.finalizing, 0.98);
      return DetectionResult(
        regions: masks.map(_regionFor).toList(growable: false),
        polygonMasks: masks,
      );
    },
  );

  static DetectedTextRegion _regionFor(PolygonMask mask) => DetectedTextRegion(
    left: mask.left,
    top: mask.top,
    width: (mask.right - mask.left).clamp(0, double.infinity),
    height: (mask.bottom - mask.top).clamp(0, double.infinity),
    confidence: mask.confidence,
  );
}
