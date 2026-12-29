import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show Rect, Size;

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:get/get.dart';
import 'package:path/path.dart';

import '../model/image_translation.dart';
import '../setting/image_translation_setting.dart';
import 'image_translation_service.dart';
import 'inference/onnx_model_store.dart';
import 'engine/engine.dart';
import 'inference_service.dart';
import 'jh_service.dart';
import 'path_service.dart';

enum InpaintingStatus { idle, queued, running, success, canceled, failed }

class InpaintingResult {
  const InpaintingResult({
    required this.status,
    this.outputPath,
    this.translatedImagePath,
    this.errorCode,
    this.fromCache = false,
    this.fallbackToOverlay = false,
    this.sourceHash,
    this.outputHash,
  });

  const InpaintingResult.idle() : this(status: InpaintingStatus.idle);

  final InpaintingStatus status;
  final String? outputPath;
  final String? translatedImagePath;
  final String? errorCode;
  final bool fromCache;
  final bool fallbackToOverlay;
  final String? sourceHash;
  final String? outputHash;

  InpaintingResult copyWith({
    InpaintingStatus? status,
    String? outputPath,
    String? translatedImagePath,
    String? errorCode,
    bool? fromCache,
    bool? fallbackToOverlay,
    String? sourceHash,
  }) => InpaintingResult(
    status: status ?? this.status,
    outputPath: outputPath ?? this.outputPath,
    translatedImagePath: translatedImagePath ?? this.translatedImagePath,
    errorCode: errorCode,
    fromCache: fromCache ?? this.fromCache,
    fallbackToOverlay: fallbackToOverlay ?? this.fallbackToOverlay,
    sourceHash: sourceHash ?? this.sourceHash,
    outputHash: outputHash,
  );
}

/// Owns only derived inpainting artifacts. It never replaces or writes the
/// source image, so switching display modes cannot destroy the original page.
class ImageInpaintingService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  ImageInpaintingService({EngineRegistry? registry})
    : engineRegistry = registry ?? EngineRegistry();

  final EngineRegistry engineRegistry;
  final Map<String, InpaintingResult> _results = <String, InpaintingResult>{};
  final Map<String, String> _artifactKeys = <String, String>{};
  final Map<String, EngineTask<String>> _activeTasks =
      <String, EngineTask<String>>{};
  final Map<String, EngineTask<DetectionResult>> _activeDetectionTasks =
      <String, EngineTask<DetectionResult>>{};
  Directory? _cacheDirectoryOverride;

  ImageProcessingDisplayMode displayMode = ImageProcessingDisplayMode.overlay;

  Directory get _cacheDirectory =>
      _cacheDirectoryOverride ??
      Directory(join(pathService.jhOcrModelDir.path, 'inpainting-cache'));

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..add(inferenceService);

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  InpaintingResult resultFor(String requestKey) =>
      _results[requestKey] ?? const InpaintingResult.idle();

  @visibleForTesting
  void setCacheDirectoryForTesting(Directory? directory) {
    _cacheDirectoryOverride = directory;
  }

  void setDisplayMode(ImageProcessingDisplayMode mode) {
    displayMode = mode;
    update();
  }

  /// Returns the derived image for the selected display mode, or null when
  /// normal overlay rendering must remain the fallback.
  String? displayPathFor(String requestKey) {
    final InpaintingResult result = resultFor(requestKey);
    if (displayMode == ImageProcessingDisplayMode.overlay) {
      return null;
    }
    final String? translated = result.translatedImagePath;
    if (translated != null && File(translated).existsSync()) {
      return translated;
    }
    final String? repaired = result.outputPath;
    return result.status == InpaintingStatus.success &&
            repaired != null &&
            File(repaired).existsSync()
        ? repaired
        : null;
  }

  bool shouldDrawTranslationOverlay(String requestKey) =>
      displayMode == ImageProcessingDisplayMode.overlay ||
      displayPathFor(requestKey) != resultFor(requestKey).translatedImagePath ||
      resultFor(requestKey).translatedImagePath == null;

  void publishTranslatedImage(String requestKey, String path) {
    if (!File(path).existsSync()) {
      return;
    }
    final InpaintingResult current = resultFor(requestKey);
    _results[requestKey] = current.copyWith(translatedImagePath: path);
    update([requestKey]);
  }

  /// Runs the complete optional CTD -> MI-GAN pipeline. CTD polygons are the
  /// only accepted masks: OCR rectangles are never substituted because that
  /// would erase artwork outside the actual text glyphs.
  Future<InpaintingResult> detectAndRepair({
    required String requestKey,
    required String sourcePath,
    ImageTranslationResult? translation,
    bool cacheOnly = false,
    bool force = false,
    bool Function()? isCancelled,
  }) async {
    final previous = resultFor(requestKey);
    if (!cacheOnly) {
      _set(requestKey, const InpaintingResult(status: InpaintingStatus.queued));
    }
    bool canceled() =>
        isCancelled?.call() == true ||
        (cacheOnly && !identical(previous, resultFor(requestKey)));
    final File source = File(sourcePath);
    if (!await source.exists()) {
      return cacheOnly ? previous : _fail(requestKey, 'source_unavailable');
    }
    if (canceled()) {
      return const InpaintingResult(status: InpaintingStatus.canceled);
    }
    final bool usePpocrDet =
        imageTranslationSetting.inpaintingDetectionEngine.value ==
        InpaintingDetectionEngine.ppocrV6DetSmall;
    final String engineId =
        usePpocrDet ? 'ppocr-v6-det-small' : 'ctd-detection';
    final String notReadyCode =
        usePpocrDet ? 'ppocr_det_not_ready' : 'ctd_not_ready';
    final String failedCode = usePpocrDet ? 'ppocr_det_failed' : 'ctd_failed';

    final sourceHash = await _sha256(source);
    final modelFingerprint = _inpaintModelFingerprint;
    final detectorModelId =
        usePpocrDet
            ? OnnxModelStore.ppocrDetDetectionManifestId
            : OnnxModelStore.ctdDetectionManifestId;
    final detectorFingerprint =
        engineRegistry.modelCatalog.find(detectorModelId)?.fingerprint ??
        detectorModelId;
    final bubbleRects =
        translation == null
            ? null
            : translationBubbleEntries(
              translation,
              Size(
                (translation.imageWidth ?? 0).toDouble(),
                (translation.imageHeight ?? 0).toDouble(),
              ),
            ).map((entry) => entry.$1).toList();
    if (bubbleRects?.isEmpty == true) {
      if (cacheOnly) {
        return previous;
      }
      return _fail(
        requestKey,
        'embed_layout_unavailable',
        sourceHash: sourceHash,
      );
    }
    final selection = [
      'detector',
      engineId,
      detectorFingerprint,
      if (bubbleRects != null)
        for (final rect in bubbleRects)
          [rect.left, rect.top, rect.right, rect.bottom],
    ];
    final artifactKey = _artifactKey(
      sourceHash,
      jsonEncode(selection),
      modelFingerprint,
    );
    final output = File(join(_cacheDirectory.path, '$artifactKey.png'));
    final metadata = File(join(_cacheDirectory.path, '$artifactKey.json'));
    if (!force || cacheOnly) {
      final cached = await _readCache(
        metadata,
        output,
        sourceHash: sourceHash,
        modelFingerprint: modelFingerprint,
      );
      if (cached != null && !canceled()) {
        _artifactKeys[requestKey] = artifactKey;
        return _finishRepair(requestKey, cached, translation, canceled);
      }
    }
    if (cacheOnly) {
      return previous;
    }
    if (canceled()) {
      return const InpaintingResult(status: InpaintingStatus.canceled);
    }

    _artifactKeys[requestKey] = artifactKey;
    final DetectionEngine? detector = engineRegistry.findDetection(engineId);
    if (detector == null || !detector.isReady) {
      return _fail(requestKey, notReadyCode);
    }
    final EngineTask<DetectionResult> task = detector.detect(
      EngineImageRequest(imagePath: sourcePath),
    );
    _activeDetectionTasks[requestKey] = task;
    _set(requestKey, const InpaintingResult(status: InpaintingStatus.running));
    try {
      final DetectionResult detection = await task.future;
      if (isCancelled?.call() == true) {
        return const InpaintingResult(status: InpaintingStatus.canceled);
      }
      final masks =
          bubbleRects == null
              ? detection.polygonMasks
              : [
                for (final mask in detection.polygonMasks)
                  if (mask.isValid &&
                      _overlapsTranslatedBubble(mask, bubbleRects))
                    mask,
              ];
      if (masks.isEmpty) {
        return _fail(requestKey, 'ctd_no_text');
      }
      final repaired = await _repair(
        requestKey: requestKey,
        sourcePath: sourcePath,
        polygonMasks: masks,
        sourceHash: sourceHash,
        modelFingerprint: modelFingerprint,
        detectionArtifactKey: artifactKey,
        force: force,
        isCancelled: isCancelled,
      );
      return await _finishRepair(
        requestKey,
        repaired,
        translation,
        isCancelled,
      );
    } on EngineTaskCancelledException {
      const InpaintingResult result = InpaintingResult(
        status: InpaintingStatus.canceled,
        errorCode: 'canceled',
        fallbackToOverlay: true,
      );
      _set(requestKey, result);
      return result;
    } on EngineException catch (error) {
      return _fail(requestKey, error.code);
    } catch (_) {
      return _fail(requestKey, failedCode);
    } finally {
      if (identical(_activeDetectionTasks[requestKey], task)) {
        _activeDetectionTasks.remove(requestKey);
      }
    }
  }

  bool _overlapsTranslatedBubble(PolygonMask mask, List<Rect> bubbles) {
    final bounds = Rect.fromLTRB(mask.left, mask.top, mask.right, mask.bottom);
    final minArea = bounds.width * bounds.height * 0.5;
    return bubbles.any((bubble) {
      final intersection = bounds.intersect(bubble);
      return !intersection.isEmpty &&
          intersection.width * intersection.height >= minArea;
    });
  }

  Future<InpaintingResult> _finishRepair(
    String requestKey,
    InpaintingResult repaired,
    ImageTranslationResult? translation,
    bool Function()? isCancelled,
  ) async {
    if (isCancelled?.call() == true) {
      return const InpaintingResult(status: InpaintingStatus.canceled);
    }
    var result = repaired;
    if (translation != null &&
        repaired.status == InpaintingStatus.success &&
        repaired.outputPath != null &&
        repaired.outputHash != null) {
      try {
        final embedded =
            await ImageTranslationService.renderEmbeddedTranslation(
              repairedPath: repaired.outputPath!,
              repairedHash: repaired.outputHash!,
              result: translation,
            );
        result = repaired.copyWith(translatedImagePath: embedded.path);
      } catch (_) {
        result = repaired.copyWith(
          fallbackToOverlay: true,
          errorCode: 'embed_failed',
        );
      }
    }
    if (isCancelled?.call() == true) {
      return const InpaintingResult(status: InpaintingStatus.canceled);
    }
    _set(requestKey, result);
    return result;
  }

  String get _activeInpaintManifestId =>
      imageTranslationSetting.inpaintingModelId.value ==
              OnnxModelStore.bigLamaInt8InpaintManifestId
          ? OnnxModelStore.bigLamaInt8InpaintManifestId
          : OnnxModelStore.miganInpaintManifestId;

  String get _activeInpaintEngineId =>
      _activeInpaintManifestId == OnnxModelStore.bigLamaInt8InpaintManifestId
          ? 'onnx-biglama-int8-inpaint'
          : 'onnx-migan-inpaint';

  String get _inpaintModelFingerprint =>
      engineRegistry.modelCatalog.find(_activeInpaintManifestId)?.fingerprint ??
      _activeInpaintManifestId;

  Future<InpaintingResult> repair({
    required String requestKey,
    required String sourcePath,
    required List<PolygonMask> polygonMasks,
    bool force = false,
    bool Function()? isCancelled,
  }) async {
    _set(requestKey, const InpaintingResult(status: InpaintingStatus.queued));
    final File source = File(sourcePath);
    if (!await source.exists()) {
      return _fail(requestKey, 'source_unavailable');
    }
    if (polygonMasks.isEmpty ||
        polygonMasks.any((PolygonMask mask) => !mask.isValid)) {
      return _fail(requestKey, 'polygon_mask_required');
    }

    return _repair(
      requestKey: requestKey,
      sourcePath: sourcePath,
      polygonMasks: polygonMasks,
      sourceHash: await _sha256(source),
      modelFingerprint: _inpaintModelFingerprint,
      force: force,
      isCancelled: isCancelled,
    );
  }

  Future<InpaintingResult> _repair({
    required String requestKey,
    required String sourcePath,
    required List<PolygonMask> polygonMasks,
    required String sourceHash,
    required String modelFingerprint,
    String? detectionArtifactKey,
    required bool force,
    bool Function()? isCancelled,
  }) async {
    if (polygonMasks.isEmpty || polygonMasks.any((mask) => !mask.isValid)) {
      return _fail(requestKey, 'polygon_mask_required');
    }
    final maskHash = _maskHash(polygonMasks);
    final artifactKey =
        detectionArtifactKey ??
        _artifactKey(sourceHash, maskHash, modelFingerprint);
    _artifactKeys[requestKey] = artifactKey;
    final File output = File(join(_cacheDirectory.path, '$artifactKey.png'));
    final File metadata = File(join(_cacheDirectory.path, '$artifactKey.json'));

    if (!force && detectionArtifactKey == null) {
      final InpaintingResult? cached = await _readCache(
        metadata,
        output,
        sourceHash: sourceHash,
        maskHash: maskHash,
        modelFingerprint: modelFingerprint,
      );
      if (cached != null) {
        _set(requestKey, cached);
        return cached;
      }
    }

    if (isCancelled?.call() == true) {
      return const InpaintingResult(status: InpaintingStatus.canceled);
    }
    final InpaintEngine? engine = engineRegistry.findInpaint(
      _activeInpaintEngineId,
    );
    if (engine == null || !engine.isReady) {
      return _fail(requestKey, 'inpaint_not_ready', sourceHash: sourceHash);
    }
    final EngineTask<String> task = engine.inpaint(
      ImageProcessingRequest(
        imagePath: sourcePath,
        outputPath: output.path,
        polygonMasks: polygonMasks,
        configuration: <String, dynamic>{
          'modelFingerprint': modelFingerprint,
          'maskFingerprint': maskHash,
        },
      ),
    );
    _activeTasks[requestKey] = task;
    _set(
      requestKey,
      InpaintingResult(
        status: InpaintingStatus.running,
        sourceHash: sourceHash,
      ),
    );
    try {
      final String outputPath = await task.future;
      if (!await File(outputPath).exists()) {
        return _fail(requestKey, 'output_missing', sourceHash: sourceHash);
      }
      final String outputHash = await _sha256(File(outputPath));
      await _writeMetadata(metadata, <String, dynamic>{
        'schemaVersion': 1,
        'sourceHash': sourceHash,
        'maskHash': maskHash,
        'modelFingerprint': modelFingerprint,
        'outputHash': outputHash,
        'outputPath': outputPath,
      });
      final InpaintingResult result = InpaintingResult(
        status: InpaintingStatus.success,
        outputPath: outputPath,
        sourceHash: sourceHash,
        outputHash: outputHash,
      );
      if (detectionArtifactKey == null) {
        _set(requestKey, result);
      }
      return result;
    } on EngineTaskCancelledException {
      final InpaintingResult result = InpaintingResult(
        status: InpaintingStatus.canceled,
        sourceHash: sourceHash,
        errorCode: 'canceled',
        fallbackToOverlay: true,
      );
      _set(requestKey, result);
      return result;
    } on EngineException catch (error) {
      return _fail(requestKey, error.code, sourceHash: sourceHash);
    } catch (_) {
      return _fail(requestKey, 'inpaint_failed', sourceHash: sourceHash);
    } finally {
      if (identical(_activeTasks[requestKey], task)) {
        _activeTasks.remove(requestKey);
      }
    }
  }

  /// Releases per-reader state. The content-addressed repair remains on disk.
  void forgetResult(String requestKey) {
    _results.remove(requestKey);
    _artifactKeys.remove(requestKey);
  }

  void cancel(String requestKey) {
    _activeDetectionTasks[requestKey]?.cancel('detection cancelled');
    _activeTasks[requestKey]?.cancel('inpainting cancelled');
  }

  Future<void> clearCache({String? requestKey}) async {
    if (requestKey == null) {
      if (await _cacheDirectory.exists()) {
        await for (final FileSystemEntity entity in _cacheDirectory.list()) {
          if (entity is File &&
              (entity.path.endsWith('.png') || entity.path.endsWith('.json'))) {
            await entity.delete();
          }
        }
      }
      _results.clear();
      _artifactKeys.clear();
      update();
      return;
    }
    final embeddedPath = resultFor(requestKey).translatedImagePath;
    if (embeddedPath != null &&
        dirname(embeddedPath) == _cacheDirectory.path &&
        basename(embeddedPath).contains('.embedded.')) {
      final embedded = File(embeddedPath);
      if (await embedded.exists()) {
        await embedded.delete();
      }
    }
    final String? artifactKey = _artifactKeys.remove(requestKey);
    if (artifactKey != null) {
      for (final String suffix in const <String>['.png', '.json']) {
        final File file = File(
          join(_cacheDirectory.path, '$artifactKey$suffix'),
        );
        if (await file.exists()) {
          await file.delete();
        }
      }
    }
    _results.remove(requestKey);
    update([requestKey]);
  }

  InpaintingResult _fail(String requestKey, String code, {String? sourceHash}) {
    final InpaintingResult result = InpaintingResult(
      status: InpaintingStatus.failed,
      errorCode: code,
      sourceHash: sourceHash,
      fallbackToOverlay: true,
    );
    _set(requestKey, result);
    return result;
  }

  void _set(String requestKey, InpaintingResult result) {
    _results[requestKey] = result;
    update([requestKey]);
  }

  Future<InpaintingResult?> _readCache(
    File metadata,
    File output, {
    required String sourceHash,
    String? maskHash,
    required String modelFingerprint,
  }) async {
    if (!await metadata.exists() || !await output.exists()) {
      return null;
    }
    try {
      final dynamic decoded = jsonDecode(await metadata.readAsString());
      if (decoded is! Map ||
          decoded['sourceHash'] != sourceHash ||
          (maskHash != null && decoded['maskHash'] != maskHash) ||
          decoded['modelFingerprint'] != modelFingerprint ||
          decoded['outputPath'] != output.path) {
        return null;
      }
      final outputHash = await _sha256(output);
      if (decoded['outputHash'] != outputHash) {
        return null;
      }
      return InpaintingResult(
        status: InpaintingStatus.success,
        outputPath: output.path,
        fromCache: true,
        sourceHash: sourceHash,
        outputHash: outputHash,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeMetadata(File file, Map<String, dynamic> value) async {
    await file.parent.create(recursive: true);
    final temporary = await file.parent.createTemp('.inpaint-');
    try {
      final staged = File(join(temporary.path, 'metadata.json'));
      await staged.writeAsString(jsonEncode(value), flush: true);
      await staged.rename(file.path);
    } finally {
      await temporary.delete(recursive: true);
    }
  }

  Future<String> _sha256(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  String _maskHash(List<PolygonMask> masks) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode(
                masks.map((PolygonMask mask) => mask.toJson()).toList(),
              ),
            ),
          )
          .toString();

  String _artifactKey(String sourceHash, String maskHash, String modelHash) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode(<String, String>{
                'sourceHash': sourceHash,
                'maskHash': maskHash,
                'modelHash': modelHash,
                'pipeline': 'inpainting-v2',
              }),
            ),
          )
          .toString();
}

ImageInpaintingService imageInpaintingService = ImageInpaintingService();
