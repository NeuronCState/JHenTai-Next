import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart' hide Response;
import 'package:intl/intl.dart' show Bidi;
import 'package:path/path.dart';

import '../model/image_translation.dart';
import '../setting/image_translation_setting.dart';
import '../setting/inference_setting.dart';
import 'inference/onnx_model_store.dart';
import 'inference_service.dart';
import 'jh_service.dart';
import 'lan_compute_executors.dart';
import 'lan_compute_protocol.dart';
import 'lan_sharing_runtime.dart';
import 'log.dart';
import 'path_service.dart';
import '../utils/image_text_grouping.dart';
import '../utils/image_text_container_detection.dart';
import 'engine/engine.dart';

ImageTranslationService imageTranslationService = ImageTranslationService();

/// Result of the recognition step. `imageWidth`/`imageHeight` are the upright
/// (orientation-applied) pixel dimensions for engines that provide them (Apple
/// Live Text), so the overlay scales blocks in the same space the image is
/// actually displayed in. Tesseract/Paddle return null and the caller falls
/// back to its header-based dimension probe.
typedef _RecognizeResult =
    ({
      List<RecognizedTextBlock> blocks,
      List<RecognizedTextContainer> containers,
      int? imageWidth,
      int? imageHeight,
    });

/// The recognized source of one page, produced by [ImageTranslationService.recognizeImage]
/// and consumed by [ImageTranslationService.translateRecognizedText]. Carrying it
/// between the two stages lets the batch pipeline overlap the next page's OCR
/// with the current page's translation.
class RecognizedImage {
  const RecognizedImage({
    required this.cacheKey,
    required this.persistentKey,
    required this.sourceHash,
    required this.sourcePath,
    required this.sourceText,
    required this.blocks,
    this.containers = const <RecognizedTextContainer>[],
    this.mergeTextBlocks = true,
    required this.imageWidth,
    required this.imageHeight,
    this.configurationKey,
  });

  /// [ImageTranslationService.configurationKey] when recognition started.
  /// [persistentKey] names results of that configuration only.
  final String? configurationKey;
  final String cacheKey;
  final String persistentKey;
  final String sourceHash;
  final String sourcePath;
  final String sourceText;
  final List<RecognizedTextBlock> blocks;
  final List<RecognizedTextContainer> containers;
  final bool mergeTextBlocks;
  final int imageWidth;
  final int imageHeight;
}

class ImageTranslationService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  static const String taskIdPrefix = 'imageTranslation';
  static const String batchProgressId = 'imageTranslationBatchProgress';
  static const String liveTextOcrChannelName =
      'top.jtmonster.jhentai.live_text_ocr';

  final Map<String, ImageTranslationResult> _results = {};

  /// Batch translation progress shown by the read-page top banner.
  bool isBatchTranslating = false;
  int batchTotal = 0;
  int batchCompleted = 0;
  int batchSucceeded = 0;
  int batchFailed = 0;
  int batchCanceled = 0;
  int batchSkipped = 0;
  final List<String> batchFailedKeys = <String>[];
  ImageTranslationStage currentStage = ImageTranslationStage.idle;
  bool _cancelRequested = false;

  /// Monotonic batch generation. Bumped every time a batch starts; a stale
  /// batch still unwinding after a cancel can only write shared progress state
  /// when its captured generation is still current, so it can never clobber a
  /// newer batch's banner/progress.
  int _batchGeneration = 0;
  final Set<String> _batchRecordedKeys = <String>{};
  String? _activeBatchOwnerId;
  EngineTask<dynamic>? _activeEngineTask;
  EngineTask<DetectionResult>? _activeDetectionTask;
  EngineCancellationToken? _activeRemoteCancelToken;
  String? _activeCacheKey;
  Future<void> _hashIndexTail = Future<void>.value();
  // Context results have their own durable keys. Keep the link by the full
  // source/settings key, so viewport release and LRU eviction can rehydrate
  // them without accepting a result for a changed image or configuration.
  final Map<String, String> _contextHydrationKeys = <String, String>{};

  Future<void> registerContextHydrationKey(
    String sourceKey,
    String contextKey,
  ) async {
    _contextHydrationKeys[sourceKey] = contextKey;
    await _translationCacheDirectory.create(recursive: true);
    await _contextAliasFile(
      sourceKey,
    ).writeAsString(jsonEncode(contextKey), flush: true);
  }

  File _contextAliasFile(String sourceKey) =>
      File(join(_translationCacheDirectory.path, '$sourceKey.context.json'));

  Future<String?> _contextHydrationKey(String sourceKey) async {
    final String? known = _contextHydrationKeys[sourceKey];
    if (known != null) {
      return known;
    }
    try {
      final Object? value = jsonDecode(
        await _contextAliasFile(sourceKey).readAsString(),
      );
      if (value is String && RegExp(r'^[a-zA-Z0-9_-]+$').hasMatch(value)) {
        _contextHydrationKeys[sourceKey] = value;
        return value;
      }
    } on FileSystemException {
      // No alias is the ordinary single-page cache path.
    } on FormatException {
      // A partial/corrupt alias must not prevent ordinary cache hydration.
    }
    return null;
  }

  final Map<String, Future<bool>> _hydrateTasks = <String, Future<bool>>{};
  Directory? _translationCacheDirectoryOverride;
  final EngineRegistry engineRegistry = EngineRegistry();

  int beginBatch(int total) {
    _batchGeneration++;
    _cancelRequested = false;
    isBatchTranslating = true;
    batchTotal = total;
    batchCompleted = 0;
    batchSucceeded = 0;
    batchFailed = 0;
    batchCanceled = 0;
    batchSkipped = 0;
    batchFailedKeys.clear();
    _batchRecordedKeys.clear();
    currentStage = ImageTranslationStage.idle;
    update([batchProgressId]);
    return _batchGeneration;
  }

  void endBatch(int generation) {
    // A cancelled batch still unwinding after a newer batch started must not
    // reset the newer batch's shared progress state.
    if (generation != _batchGeneration) {
      return;
    }
    isBatchTranslating = false;
    currentStage = ImageTranslationStage.done;
    _cancelRequested = false;
    update([batchProgressId]);
  }

  String get configurationKey =>
      sha256.convert(utf8.encode(_translationConfigFingerprint())).toString();

  void cancelActiveRequest(String key) {
    if (_activeCacheKey == key) {
      cancelBatch();
    }
  }

  void setActiveBatchOwner(String? ownerId) {
    _activeBatchOwnerId =
        ownerId != null && ownerId.trim().isNotEmpty ? ownerId.trim() : null;
  }

  void cancelBatch({String? ownerId}) {
    final String? normalizedOwner =
        ownerId != null && ownerId.trim().isNotEmpty ? ownerId.trim() : null;
    if (normalizedOwner != null &&
        _activeBatchOwnerId != null &&
        _activeBatchOwnerId != normalizedOwner) {
      return;
    }
    _activeBatchOwnerId = null;
    _cancelRequested = true;
    final String? activeCacheKey = _activeCacheKey;
    if (activeCacheKey != null) {
      _set(
        activeCacheKey,
        resultFor(activeCacheKey).copyWith(
          status: ImageTranslationStatus.canceled,
          errorMessage: 'CANCELED',
        ),
      );
    }
    _activeDetectionTask?.cancel('image translation cancelled');
    _activeDetectionTask = null;
    _activeEngineTask?.cancel('image translation cancelled');
    _activeEngineTask = null;
    _activeRemoteCancelToken?.cancel('image translation cancelled');
    _activeRemoteCancelToken = null;
    update([batchProgressId]);
  }

  bool get isCancelRequested => _cancelRequested;

  /// Whether [generation] is the currently running batch. Batch loops guard
  /// their shared progress writes with this so an unwinding stale batch cannot
  /// clobber a newer one.
  bool isCurrentBatch(int generation) => generation == _batchGeneration;

  /// Clears the one-shot cancel latch before a single-page (non-batch)
  /// translation. cancelBatch() arms _cancelRequested and only the batch
  /// lifecycle (beginBatch/endBatch) clears it; single-page translations have
  /// no batch lifecycle of their own, so without this a single cancel (the
  /// status-chip X, or leaving the read page) would permanently disable every
  /// later context-menu translate.
  void resetCancelFlag() {
    _cancelRequested = false;
  }

  void queue(String cacheKey) {
    final ImageTranslationResult current = resultFor(cacheKey);
    if (!current.isTerminal ||
        current.status == ImageTranslationStatus.canceled) {
      _set(cacheKey, current.copyWith(status: ImageTranslationStatus.queued));
    }
  }

  void markDownloading(String cacheKey) {
    _set(
      cacheKey,
      resultFor(cacheKey).copyWith(status: ImageTranslationStatus.downloading),
    );
    _setStage(ImageTranslationStage.downloading);
  }

  void markDownloadError(String cacheKey, String errorMessage) {
    _set(
      cacheKey,
      resultFor(cacheKey).copyWith(
        status: ImageTranslationStatus.downloadError,
        errorMessage: errorMessage,
      ),
    );
  }

  void markOcrError(String cacheKey, String errorMessage) {
    _set(
      cacheKey,
      resultFor(cacheKey).copyWith(
        status: ImageTranslationStatus.ocrError,
        errorMessage: errorMessage,
      ),
    );
  }

  void markNoText(String cacheKey, {int? imageWidth, int? imageHeight}) {
    _set(
      cacheKey,
      resultFor(cacheKey).copyWith(
        status: ImageTranslationStatus.noText,
        errorMessage: 'NO_TEXT',
        imageWidth: imageWidth,
        imageHeight: imageHeight,
      ),
    );
  }

  void markCanceled(String cacheKey, [String errorMessage = 'CANCELED']) {
    _set(
      cacheKey,
      resultFor(cacheKey).copyWith(
        status: ImageTranslationStatus.canceled,
        errorMessage: errorMessage,
      ),
    );
  }

  /// Records a page only after its OCR/translation future has unwound. This
  /// prevents an exception that is logged by a batch caller from looking like
  /// a successful completion.
  void recordBatchResult(String cacheKey, {int? generation}) {
    if (!isBatchTranslating ||
        (generation != null && !isCurrentBatch(generation)) ||
        !_batchRecordedKeys.add(cacheKey)) {
      return;
    }
    final ImageTranslationResult result = resultFor(cacheKey);
    batchCompleted++;
    if (result.status == ImageTranslationStatus.success) {
      batchSucceeded++;
    } else if (result.status == ImageTranslationStatus.canceled) {
      batchCanceled++;
    } else if (result.status == ImageTranslationStatus.noText) {
      batchSkipped++;
    } else if (result.isFailure) {
      batchFailed++;
      if (!batchFailedKeys.contains(cacheKey)) batchFailedKeys.add(cacheKey);
    } else if (result.status == ImageTranslationStatus.idle ||
        result.status == ImageTranslationStatus.queued ||
        result.status == ImageTranslationStatus.downloading ||
        result.status == ImageTranslationStatus.recognizing ||
        result.status == ImageTranslationStatus.translating) {
      batchFailed++;
      if (!batchFailedKeys.contains(cacheKey)) batchFailedKeys.add(cacheKey);
    }
    update([batchProgressId]);
  }

  /// Removes an in-memory result. Used when the source image is reloaded so a
  /// stale overlay is not drawn over the new image.
  void removeResult(String cacheKey) => _removeResult(cacheKey);

  /// Releases only the decoded/paintable in-memory result. Persistent result
  /// files are deliberately untouched so a later viewport entry, a reopened
  /// gallery, or an app restart can hydrate the overlay again.
  void releaseInMemoryResult(String cacheKey) {
    final ImageTranslationResult? current = _results[cacheKey];
    if (current != null && current.isTerminal) {
      _removeResult(cacheKey);
    }
  }

  void _setStage(ImageTranslationStage stage) {
    currentStage = stage;
    update([batchProgressId]);
  }

  String taskId(String cacheKey) => '$taskIdPrefix::$cacheKey';

  Directory get _translationCacheDirectory =>
      _translationCacheDirectoryOverride ??
      Directory(join(pathService.jhOcrModelDir.path, 'cache'));

  ImageTranslationResult resultFor(String cacheKey) =>
      _results[cacheKey] ?? const ImageTranslationResult.idle();

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies
        ..add(imageTranslationSetting)
        ..add(inferenceService);

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @visibleForTesting
  Future<String?> persistentKeyForRequest(
    ImageTranslationRequest request,
  ) async {
    final String? imagePath = request.imagePath;
    if (imagePath == null) {
      return null;
    }
    try {
      final List<int> sourceBytes = await File(imagePath).readAsBytes();
      final String imageHash = await compute(_sha256Hex, sourceBytes);
      return _persistentCacheKey(request, imageHash);
    } on FileSystemException {
      return null;
    }
  }

  @visibleForTesting
  void setTranslationCacheDirectoryForTesting(Directory? directory) {
    _translationCacheDirectoryOverride = directory;
  }

  @visibleForTesting
  Future<String?> legacyPersistentKeyForRequest(
    ImageTranslationRequest request, {
    int promptVersion = 2,
  }) async {
    final String? imagePath = request.imagePath;
    if (imagePath == null) return null;
    try {
      final List<int> sourceBytes = await File(imagePath).readAsBytes();
      final String imageHash = await compute(_sha256Hex, sourceBytes);
      return _persistentCacheKey(
        request,
        imageHash,
        promptVersion: promptVersion,
        legacy: true,
      );
    } on FileSystemException {
      return null;
    }
  }

  @visibleForTesting
  Future<void> writePersistentResultForRequest(
    ImageTranslationRequest request,
    ImageTranslationResult result,
  ) async {
    final String? key = await persistentKeyForRequest(request);
    if (key == null) {
      throw ArgumentError.value(
        request.imagePath,
        'request.imagePath',
        'Image path is required to persist a translation result.',
      );
    }
    await _writePersistentResult(key, result);
  }

  @visibleForTesting
  Future<void> writePersistentResultForKeyForTesting(
    String key,
    ImageTranslationResult result,
  ) => _writePersistentResult(key, result);

  @visibleForTesting
  void setResultForTesting(String cacheKey, ImageTranslationResult result) {
    _set(cacheKey, result);
  }

  /// Publishes a result produced by an independent pipeline while keeping the
  /// existing overlay/GetX notification path. Context translation uses this
  /// instead of reaching into the service's result map.
  void publishResult(String cacheKey, ImageTranslationResult result) {
    _set(cacheKey, result);
  }

  /// Context batches use a cache key that is different from the ordinary
  /// single-page key. These narrow methods keep the existing gzip cache and
  /// hydrate behavior as the single persistence implementation.
  Future<ImageTranslationResult?> readPersistentResultForKey(String key) =>
      _readPersistentResult(key);

  Future<void> writePersistentResultForKey(
    String key,
    ImageTranslationResult result,
  ) => _writePersistentResult(key, result);

  Future<bool> hydratePersistentResult({
    required String displayCacheKey,
    required String persistentKey,
  }) async {
    final ImageTranslationResult? result = await _readPersistentResult(
      persistentKey,
    );
    if (result == null) return false;
    _set(displayCacheKey, result.copyWith(fromCache: true));
    return true;
  }

  /// Allows an independent batch orchestrator to participate in the existing
  /// cancel button. The concrete engine remains owned by its adapter.
  void attachExternalBatchTask(
    EngineTask<dynamic> task, {
    String? activeCacheKey,
  }) {
    _activeEngineTask = task;
    _activeCacheKey = activeCacheKey;
  }

  void detachExternalBatchTask(EngineTask<dynamic> task) {
    if (identical(_activeEngineTask, task)) {
      _activeEngineTask = null;
      _activeCacheKey = null;
    }
  }

  void setBatchStage(ImageTranslationStage stage) => _setStage(stage);

  Future<bool> hydrateResult(ImageTranslationRequest request) {
    final ImageTranslationResult current = resultFor(request.cacheKey);
    if (current.status == ImageTranslationStatus.success ||
        current.status == ImageTranslationStatus.recognizing ||
        current.status == ImageTranslationStatus.translating) {
      return Future.value(current.status == ImageTranslationStatus.success);
    }
    final Future<bool>? existing = _hydrateTasks[request.cacheKey];
    if (existing != null) {
      return existing;
    }
    final Future<bool> task = _hydrateResultInternal(request);
    _hydrateTasks[request.cacheKey] = task;
    return task.whenComplete(() {
      if (identical(_hydrateTasks[request.cacheKey], task)) {
        _hydrateTasks.remove(request.cacheKey);
      }
    });
  }

  /// OCR stage of a translation: reads the image, runs recognition and returns
  /// the recognized source for the translation stage. Returns null when the
  /// page should be skipped (already translated / image unavailable / no text).
  /// Split from [translate] so the batch pipeline can overlap the next page's
  /// OCR with the current page's translation.
  Future<RecognizedImage?> recognizeImage(
    ImageTranslationRequest request, {
    bool force = false,
  }) async {
    final String? imagePath = request.imagePath;
    if (imagePath == null) {
      if (resultFor(request.cacheKey).status !=
          ImageTranslationStatus.downloadError) {
        markDownloadError(request.cacheKey, 'IMAGE_SOURCE_UNAVAILABLE');
      }
      return null;
    }
    final ImageTranslationResult existing = resultFor(request.cacheKey);
    if (!force &&
        (existing.status == ImageTranslationStatus.recognizing ||
            existing.status == ImageTranslationStatus.translating ||
            existing.status == ImageTranslationStatus.success)) {
      return null;
    }

    _set(
      request.cacheKey,
      const ImageTranslationResult(status: ImageTranslationStatus.recognizing),
    );
    _setStage(ImageTranslationStage.recognizing);
    _activeCacheKey = request.cacheKey;
    final String startConfigurationKey = configurationKey;

    late final Uint8List sourceBytes;
    try {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      // Read the image bytes exactly once: they feed the persistent-cache
      // hash and the image-dimension fallback probe.
      sourceBytes =
          request.imageBytes ?? await File(imagePath).readAsBytes();

      // Hashing the full image on the UI isolate drops frames on every page
      // (SHA-256 over a few MB is tens of ms); run it off-isolate. The single
      // hash names the persistent cache entry as well.
      final String imageHash = await compute(_sha256Hex, sourceBytes);
      final String persistentKey = _persistentCacheKey(request, imageHash);
      final bool zeroStorage = lanSharingRuntime.isMobileZeroStorageActive;
      final ImageTranslationResult? cached =
          (force || zeroStorage)
              ? null
              : await _readPersistentResultForHash(request, imageHash);
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      if (cached != null) {
        _set(request.cacheKey, cached.copyWith(fromCache: true));
        return null;
      }
      if (!force) {
        final ({String persistentKey, ImageTranslationResult result})? remote =
            await lanSharingRuntime.fetchTranslationResult(
              sourceHash: imageHash,
              persistentKey: persistentKey,
              targetLanguage: imageTranslationSetting.targetLanguage.value,
            );
        if (_cancelRequested) {
          markCanceled(request.cacheKey);
          return null;
        }
        if (remote != null) {
          if (!zeroStorage) {
            try {
              await _writePersistentResult(
                persistentKey,
                remote.result,
                sourceHash: imageHash,
                targetLanguage: imageTranslationSetting.targetLanguage.value,
              );
            } on FileSystemException {
              // Cache write failure must not block displaying the fetched result.
            }
          }
          _set(request.cacheKey, remote.result.copyWith(fromCache: true));
          return null;
        }
      }

      final bool useBubbleDetection =
          imageTranslationSetting.autoMergeText.value &&
          imageTranslationSetting.enableBubbleDetection.value &&
          !imagePath.startsWith('mem://');
      Future<_RecognizeResult> recognize() => _recognize(
        imagePath,
        sourceBytes: sourceBytes,
        sourceHash: imageHash,
      );
      final DetectionResult? bubbleDetection;
      final _RecognizeResult recognized;
      if (useBubbleDetection && !(Platform.isAndroid || Platform.isIOS)) {
        try {
          (bubbleDetection, recognized) =
              await (_detectBubbleRegions(imagePath), recognize()).wait;
        } on ParallelWaitError<
          (DetectionResult?, _RecognizeResult?),
          (AsyncError?, AsyncError?)
        > catch (error) {
          final failure = error.errors.$2 ?? error.errors.$1!;
          Error.throwWithStackTrace(failure.error, failure.stackTrace);
        }
      } else {
        // The phone path keeps the two model activations sequential.
        bubbleDetection =
            useBubbleDetection ? await _detectBubbleRegions(imagePath) : null;
        if (_cancelRequested) {
          markCanceled(request.cacheKey);
          return null;
        }
        recognized = await recognize();
      }
      final List<RecognizedTextBlock> blocks = recognized.blocks;
      final bool mergeTextBlocks = imageTranslationSetting.autoMergeText.value;
      // Resolve the source dimensions before accepting detector rectangles so
      // a page-sized false positive can never become a layout container.
      final int imageWidth;
      final int imageHeight;
      if (recognized.imageWidth != null && recognized.imageHeight != null) {
        imageWidth = recognized.imageWidth!;
        imageHeight = recognized.imageHeight!;
      } else {
        final (int width, int height) = await _probeImageDimensions(
          sourceBytes,
        );
        imageWidth = width;
        imageHeight = height;
      }
      List<RecognizedTextContainer> containers =
          recognized.containers.isNotEmpty
              ? recognized.containers
              : useBubbleDetection
              ? _containersFromBubbleDetection(
                blocks,
                bubbleDetection,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
              )
              : const <RecognizedTextContainer>[];
      if (useBubbleDetection && containers.isEmpty) {
        containers = await _detectTextContainers(sourceBytes, blocks);
      }
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      final String sourceText = blocks
          .map((block) => block.text)
          .where((text) => text.isNotEmpty)
          .join('\n');
      if (sourceText.isEmpty) {
        markNoText(
          request.cacheKey,
          imageWidth: imageWidth,
          imageHeight: imageHeight,
        );
        return null;
      }

      final bool usesLocalTranslation =
          imageTranslationSetting.translatorEngine.value ==
          ImageTranslationEngine.localGguf;
      final bool hasRemoteTranslation = lanSharingRuntime.hasReadyRemoteCompute(
        LanComputeCapability.translation,
      );
      if (!imageTranslationSetting.usesAppleOnDeviceTranslation &&
          !usesLocalTranslation &&
          !imageTranslationSetting.isTranslatorConfigured &&
          !hasRemoteTranslation) {
        _set(
          request.cacheKey,
          ImageTranslationResult(
            status: ImageTranslationStatus.failed,
            sourceText: sourceText,
            blocks: blocks,
            containers: containers,
            mergeTextBlocks: mergeTextBlocks,
            errorMessage:
                lanSharingRuntime.isMobileOffloadActive
                    ? 'HOST_TRANSLATION_NOT_READY'
                    : 'TRANSLATOR_NOT_CONFIGURED',
            needsConfiguration: true,
            imageWidth: imageWidth,
            imageHeight: imageHeight,
          ),
        );
        return null;
      }

      _set(
        request.cacheKey,
        ImageTranslationResult(
          status: ImageTranslationStatus.translating,
          sourceText: sourceText,
          blocks: blocks,
          containers: containers,
          mergeTextBlocks: mergeTextBlocks,
          imageWidth: imageWidth,
          imageHeight: imageHeight,
        ),
      );
      _setStage(ImageTranslationStage.translating);
      return RecognizedImage(
        cacheKey: request.cacheKey,
        persistentKey: persistentKey,
        sourceHash: imageHash,
        sourcePath: imagePath,
        sourceText: sourceText,
        blocks: blocks,
        containers: containers,
        mergeTextBlocks: mergeTextBlocks,
        imageWidth: imageWidth,
        imageHeight: imageHeight,
        configurationKey: startConfigurationKey,
      );
    } on ImageTranslationException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      log.warning('Image translation failed: ${e.code}');
      if (e.code == 'OCR_CANCELLED') {
        markCanceled(request.cacheKey, e.code);
      } else if (e.code == 'NO_TEXT') {
        markNoText(request.cacheKey);
      } else if (e.code.startsWith('OCR_')) {
        markOcrError(request.cacheKey, e.code);
      } else {
        _set(
          request.cacheKey,
          resultFor(request.cacheKey).copyWith(
            status: ImageTranslationStatus.failed,
            errorMessage: e.code,
          ),
        );
      }
      log.trace(stack);
    } on ProcessException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      log.warning('Image OCR executable is unavailable: ${e.executable}');
      markOcrError(request.cacheKey, 'OCR_UNAVAILABLE');
      log.trace(stack);
    } on TimeoutException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      markOcrError(request.cacheKey, 'OCR_TIMEOUT');
      log.warning('Image OCR timed out: $e');
      log.trace(stack);
    } on FileSystemException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      markDownloadError(request.cacheKey, 'IMAGE_SOURCE_UNAVAILABLE');
      log.warning('Image source is unavailable: $e');
      log.trace(stack);
    } catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return null;
      }
      log.error('Image translation failed', e, stack);
      markOcrError(request.cacheKey, 'OCR_FAILED');
    } finally {
      // The source buffer is method-scoped and is never stored in the result or
      // read-page state, so it becomes collectible when this attempt unwinds.
      if (_activeCacheKey == request.cacheKey) {
        _activeCacheKey = null;
      }
    }
    return null;
  }

  /// Translation stage: translates the recognized source text and finalizes
  /// the result. Called after [recognizeImage] so the batch pipeline can run
  /// the next page's OCR while this translation is in flight.
  Future<void> translateRecognizedText(
    ImageTranslationRequest request,
    RecognizedImage recognized,
  ) async {
    // A cancel that landed between the OCR and translation stages.
    if (_cancelRequested) {
      markCanceled(request.cacheKey);
      return;
    }
    _activeCacheKey = request.cacheKey;
    final TranslationEngine engine = engineRegistry.selectedTranslation;
    EngineTask<TranslationResult>? task;
    try {
      final TranslationEngineRequest engineRequest = TranslationEngineRequest(
        blocks: recognized.blocks,
        imagePath: recognized.sourcePath,
        targetLanguage:
            engine.descriptor.id == 'apple-translation'
                ? _appleTargetLanguage()
                : imageTranslationSetting.targetLanguage.value,
        sourceLanguage: _appleSourceLanguage(),
        mergeTextBlocks: recognized.mergeTextBlocks,
        containers: recognized.containers,
        configuration: <String, dynamic>{
          'engineId': engine.descriptor.id,
          'translatorEngine': imageTranslationSetting.translatorEngine.value.name,
          'provider': imageTranslationSetting.translatorProvider.value.name,
          'model':
              imageTranslationSetting.translatorEngine.value ==
                      ImageTranslationEngine.localGguf
                  ? imageTranslationSetting.localModelId.value
                  : imageTranslationSetting.translatorModel.value,
          'thinking': imageTranslationSetting.enableThinking.value,
        },
        // Group-level translation is a semantic prompt change. Bumping the
        // version prevents old line-by-line results from being reused as if
        // they had been produced by the new bubble-aware contract.
        promptVersion: 4,
      );
      TranslationResult? translation;
      final bool askedHost = lanSharingRuntime.hasReadyRemoteCompute(
        LanComputeCapability.translation,
      );
      if (askedHost) {
        _setStage(ImageTranslationStage.translating);
        final EngineCancellationToken remoteCancelToken =
            EngineCancellationToken();
        _activeRemoteCancelToken = remoteCancelToken;
        try {
          translation = await lanSharingRuntime.executeRemoteTranslation(
            request: engineRequest,
            cancellationToken: remoteCancelToken,
          );
        } finally {
          if (identical(_activeRemoteCancelToken, remoteCancelToken)) {
            _activeRemoteCancelToken = null;
          }
        }
        if (_cancelRequested) {
          throw ImageTranslationException('CANCELED');
        }
      }
      if (translation == null) {
        await engine.ensureReady();
        // There is no task to cancel yet while the engine warms up.
        if (_cancelRequested) {
          markCanceled(request.cacheKey);
          return;
        }
        // With no usable engine here, the host's failure is what matters.
        if (!engine.descriptor.supports(currentEnginePlatform) ||
            !engine.isReady) {
          if (askedHost) {
            throw ImageTranslationException(
              lanSharingRuntime.lastRemoteTranslationTimedOut
                  ? 'TRANSLATION_TIMEOUT'
                  : 'HOST_TRANSLATION_FAILED',
            );
          }
          if (lanSharingRuntime.isMobileOffloadActive) {
            throw const ImageTranslationException('HOST_TRANSLATION_NOT_READY');
          }
        }
        if (!engine.descriptor.supports(currentEnginePlatform)) {
          throw const ImageTranslationException('UNSUPPORTED_COMBINATION');
        }
        if (!engine.isReady) {
          throw const ImageTranslationException('ENGINE_NOT_READY');
        }
        final EngineTask<TranslationResult> activeTask = engine.translate(
          engineRequest,
        );
        task = activeTask;
        _activeEngineTask = activeTask;
        _setStage(ImageTranslationStage.translating);
        translation = await activeTask.future.timeout(
          const Duration(minutes: 2),
          onTimeout: () {
            activeTask.cancel('translation timeout');
            throw const ImageTranslationException('TRANSLATION_TIMEOUT');
          },
        );
      }
      final String translatedText = translation.translatedText;
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return;
      }
      _set(
        request.cacheKey,
        ImageTranslationResult(
          status: ImageTranslationStatus.success,
          sourceText: recognized.sourceText,
          translatedText: translatedText,
          translatedGroups: translation.groupTranslations,
          blocks: recognized.blocks,
          containers: recognized.containers,
          mergeTextBlocks: recognized.mergeTextBlocks,
          imageWidth: recognized.imageWidth,
          imageHeight: recognized.imageHeight,
        ),
      );
      final ImageTranslationResult completed = resultFor(request.cacheKey);
      // Show a result whose settings changed mid-flight, but never store it:
      // its cache key and target language no longer describe it.
      if (recognized.configurationKey != null &&
          recognized.configurationKey != configurationKey) {
        _setStage(ImageTranslationStage.done);
        return;
      }
      if (lanSharingRuntime.isMobileZeroStorageActive) {
        unawaited(
          lanSharingRuntime.pushTranslationResult(
            persistentKey: recognized.persistentKey,
            sourceHash: recognized.sourceHash,
            targetLanguage: imageTranslationSetting.targetLanguage.value,
            result: completed,
          ),
        );
      } else {
        try {
          await _writePersistentResult(
            recognized.persistentKey,
            completed,
            sourceHash: recognized.sourceHash,
            targetLanguage: imageTranslationSetting.targetLanguage.value,
          );
        } on FileSystemException catch (e, stack) {
          // The visible result is already complete. A cache write failure must
          // be reported in logs without converting a successful translation
          // into a false translation failure.
          log.warning('Failed to persist image translation: $e');
          log.trace(stack);
        }
      }
      _setStage(ImageTranslationStage.done);
    } on ImageTranslationException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return;
      }
      log.warning('Image translation failed: ${e.code}');
      _set(
        request.cacheKey,
        resultFor(
          request.cacheKey,
        ).copyWith(status: ImageTranslationStatus.failed, errorMessage: e.code),
      );
      log.trace(stack);
    } on EngineTaskCancelledException {
      markCanceled(request.cacheKey);
    } on EngineException catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return;
      }
      final String code = switch (e.code) {
        'not_ready' => 'ENGINE_NOT_READY',
        'unsupported_platform' => 'UNSUPPORTED_COMBINATION',
        'invalid_response' => 'TRANSLATION_INVALID_RESPONSE',
        'request_failed' => 'TRANSLATION_REQUEST_FAILED',
        'timeout' => 'TRANSLATION_TIMEOUT',
        'translation_unavailable' => 'TRANSLATION_UNAVAILABLE',
        'translation_not_installed' => 'TRANSLATION_NOT_INSTALLED',
        _ => 'TRANSLATION_FAILED',
      };
      _set(
        request.cacheKey,
        resultFor(
          request.cacheKey,
        ).copyWith(status: ImageTranslationStatus.failed, errorMessage: code),
      );
      log.error(
        'Image translation engine failed: $e (cause=${e.cause})',
        e.cause ?? e,
        stack,
      );
    } catch (e, stack) {
      if (_cancelRequested) {
        markCanceled(request.cacheKey);
        return;
      }
      log.error('Image translation failed', e, stack);
      _set(
        request.cacheKey,
        resultFor(request.cacheKey).copyWith(
          status: ImageTranslationStatus.failed,
          errorMessage: 'TRANSLATION_FAILED',
        ),
      );
    } finally {
      if (task != null && identical(_activeEngineTask, task)) {
        _activeEngineTask = null;
      }
      if (_activeCacheKey == request.cacheKey) {
        _activeCacheKey = null;
      }
    }
  }

  /// Translates a single image end-to-end (OCR then translation). Batch
  /// translation uses [recognizeImage] + [translateRecognizedText] directly so
  /// the pipeline can overlap the next page's OCR with the current translation.
  Future<void> translate(
    ImageTranslationRequest request, {
    bool force = false,
  }) async {
    // Single-page retry/translate: clear any stale cancel latch so a previous
    // cancelled translate (which never went through the batch lifecycle) does
    // not silently disable this one.
    _cancelRequested = false;
    final RecognizedImage? recognized = await recognizeImage(
      request,
      force: force,
    );
    if (recognized == null) {
      return;
    }
    if (_cancelRequested) {
      markCanceled(request.cacheKey);
      return;
    }
    await translateRecognizedText(request, recognized);
  }

  void _removeResult(String cacheKey) {
    _results.remove(cacheKey);
    update([taskId(cacheKey)]);
  }

  String _persistentCacheKey(
    ImageTranslationRequest request,
    String imageHash, {
    int promptVersion = 4,
    bool legacy = false,
  }) {
    final String configFingerprint = _translationConfigFingerprint(
      promptVersion: promptVersion,
      legacy: legacy,
    );
    if (legacy) {
      return sha256
          .convert(utf8.encode('$imageHash:$configFingerprint'))
          .toString();
    }
    final Map<String, dynamic> configuration =
        jsonDecode(configFingerprint) as Map<String, dynamic>;
    return EngineCacheKey(
      sourceHash: imageHash,
      ocrModel:
          configuration['onnxModel'] as String? ??
          configuration['ocrEngine'] as String?,
      ocrConfiguration: <String, dynamic>{
        'engine': configuration['ocrEngine'],
        'language': configuration['appleLanguage'],
        'backend': configuration['onnxBackend'],
        'mangaAutoSuggest': imageTranslationSetting.mangaOcrAutoSuggest.value,
        'bubbleDetection': configuration['bubbleDetection'],
        'bubbleModel': configuration['bubbleModel'],
      },
      translationModel: configuration['model'] as String?,
      translationConfiguration: <String, dynamic>{
        'engine': configuration['translatorEngine'],
        'provider': configuration['provider'],
        'endpoint': configuration['endpoint'],
        'target': configuration['target'],
        'thinking': imageTranslationSetting.enableThinking.value,
        'mergeTextBlocks': imageTranslationSetting.autoMergeText.value,
      },
      promptVersion: promptVersion,
      // Retain existing translations across OCR improvements; force retry
      // regenerates a page using the corrected recognition/layout pipeline.
      pipelineVersion: 'image-translation-v3',
    ).value;
  }

  String _translationConfigFingerprint({
    int promptVersion = 4,
    bool legacy = false,
  }) {
    if (legacy) {
      final Map<String, dynamic> oldFingerprint = {
        'ocrEngine': imageTranslationSetting.ocrEngine.value.name,
        'ocrLanguage': 'jpn+eng',
        'paddleLanguage': 'japan',
        'appleLanguage': imageTranslationSetting.appleLiveTextLanguage.value,
        'appleUseApi':
            imageTranslationSetting.appleLiveTextUseThirdPartyApi.value,
        'mangaOcrAutoSuggest':
            imageTranslationSetting.mangaOcrAutoSuggest.value,
        if (imageTranslationSetting.ocrEngine.value == ImageOcrEngine.onnx) ...{
          'onnxModel': OnnxModelStore.instance.fingerprintOf(
            imageTranslationSetting.onnxModelId.value,
          ),
          'onnxBackend':
              inferenceService.resolveBackendFor(InferenceDomain.ocr)?.name,
        },
        'provider': imageTranslationSetting.translatorProvider.value.name,
        'endpoint': imageTranslationSetting.translatorEndpoint.value,
        'model': imageTranslationSetting.translatorModel.value,
        'target': imageTranslationSetting.targetLanguage.value,
        'promptVersion': promptVersion,
      };
      return jsonEncode(oldFingerprint);
    }
    return jsonEncode({
      'ocrEngine': imageTranslationSetting.ocrEngine.value.name,
      'appleLanguage': imageTranslationSetting.appleLiveTextLanguage.value,
      'appleUseApi':
          imageTranslationSetting.appleLiveTextUseThirdPartyApi.value,
      'mangaOcrAutoSuggest': imageTranslationSetting.mangaOcrAutoSuggest.value,
      'bubbleDetection': imageTranslationSetting.enableBubbleDetection.value,
      'bubbleModel':
          imageTranslationSetting.enableBubbleDetection.value
              ? OnnxModelStore.instance.fingerprintOf(
                OnnxModelStore.bubbleSegmentationManifestId,
              )
              : null,
      if (imageTranslationSetting.ocrEngine.value == ImageOcrEngine.onnx) ...{
        'onnxModel': OnnxModelStore.instance.fingerprintOf(
          imageTranslationSetting.onnxModelId.value,
        ),
        'onnxBackend':
            inferenceService.resolveBackendFor(InferenceDomain.ocr)?.name,
      },
      'provider': imageTranslationSetting.translatorProvider.value.name,
      'translatorEngine': imageTranslationSetting.translatorEngine.value.name,
      'endpoint': imageTranslationSetting.translatorEndpoint.value,
      'model':
          imageTranslationSetting.translatorEngine.value ==
                  ImageTranslationEngine.localGguf
              ? imageTranslationSetting.localModelId.value
              : imageTranslationSetting.translatorModel.value,
      'target': imageTranslationSetting.targetLanguage.value,
      'mergeTextBlocks': imageTranslationSetting.autoMergeText.value,
      // Only added when on, so existing default configuration keys survive.
      if (imageTranslationSetting.enableThinking.value) 'thinking': true,
      // Group-aware translation (speech bubbles translated as one utterance).
      'promptVersion': promptVersion,
    });
  }

  /// Removes reasoning markers before a result is persisted or embedded. The
  /// API adapter also sanitizes its response, while this boundary keeps old
  /// cache files safe when they are hydrated through the service.
  List<String> _persistentCacheKeysForHash(
    ImageTranslationRequest request,
    String imageHash,
  ) {
    final String current = _persistentCacheKey(request, imageHash);
    final List<String> candidates = <String>[
      current,
      _persistentCacheKey(request, imageHash, promptVersion: 2, legacy: true),
      _persistentCacheKey(request, imageHash, promptVersion: 1, legacy: true),
    ];
    return candidates.toSet().toList();
  }

  Future<ImageTranslationResult?> _readPersistentResultForHash(
    ImageTranslationRequest request,
    String imageHash,
  ) async {
    final List<String> keys = _persistentCacheKeysForHash(request, imageHash);
    final String currentKey = keys.first;
    final String? contextKey = await _contextHydrationKey(currentKey);
    if (contextKey != null) {
      final ImageTranslationResult? contextResult = await _readPersistentResult(
        contextKey,
      );
      if (contextResult != null) {
        return contextResult;
      }
      _contextHydrationKeys.remove(currentKey);
    }
    for (final String key in keys) {
      final ImageTranslationResult? cached = await _readPersistentResult(key);
      if (cached == null) continue;
      // Prompt version 4 translates one speech-bubble group at a time. Older
      // entries only contain line-by-line output, which would reintroduce the
      // fragmentary layout this cache version is intended to fix.
      if (key != currentKey && cached.translatedGroups.isEmpty) {
        continue;
      }
      if (key != currentKey &&
          cached.mergeTextBlocks !=
              imageTranslationSetting.autoMergeText.value) {
        continue;
      }
      if (key != currentKey) {
        try {
          await _writePersistentResult(currentKey, cached);
        } on FileSystemException catch (e, stack) {
          log.warning('Failed to migrate image translation cache: $e');
          log.trace(stack);
        }
      }
      return cached;
    }
    return null;
  }

  Future<bool> _hydrateResultInternal(ImageTranslationRequest request) async {
    final String? imagePath = request.imagePath;
    if (imagePath == null && request.imageBytes == null) {
      return false;
    }
    final Uint8List sourceBytes;
    if (request.imageBytes != null) {
      sourceBytes = request.imageBytes!;
    } else {
      try {
        sourceBytes = await File(imagePath!).readAsBytes();
      } on FileSystemException {
        return false;
      }
    }
    final String imageHash = await compute(_sha256Hex, sourceBytes);
    final bool zeroStorage = lanSharingRuntime.isMobileZeroStorageActive;
    final ImageTranslationResult? cached =
        zeroStorage
            ? null
            : await _readPersistentResultForHash(request, imageHash);
    if (cached != null) {
      _set(request.cacheKey, cached.copyWith(fromCache: true));
      return true;
    }
    final String persistentKey = _persistentCacheKey(request, imageHash);
    final ({String persistentKey, ImageTranslationResult result})? remote =
        await lanSharingRuntime.fetchTranslationResult(
          sourceHash: imageHash,
          persistentKey: persistentKey,
          targetLanguage: imageTranslationSetting.targetLanguage.value,
        );
    if (remote == null) {
      return false;
    }
    if (!zeroStorage) {
      try {
        await _writePersistentResult(
          persistentKey,
          remote.result,
          sourceHash: imageHash,
          targetLanguage: imageTranslationSetting.targetLanguage.value,
        );
      } on FileSystemException {
        // Best-effort cache persistence.
      }
    }
    _set(request.cacheKey, remote.result.copyWith(fromCache: true));
    return true;
  }

  /// Probes the encoded image dimensions from its header. Only used as a
  /// fallback when an OCR engine reports no dimensions (both on-device engines
  /// always do), so the per-page hot path stays free of full-buffer copies.
  Future<(int, int)> _probeImageDimensions(List<int> sourceBytes) async {
    final ui.ImmutableBuffer buffer = await ui.ImmutableBuffer.fromUint8List(
      Uint8List.fromList(sourceBytes),
    );
    final ui.ImageDescriptor descriptor = await ui.ImageDescriptor.encoded(
      buffer,
    );
    final (int, int) dims = (descriptor.width, descriptor.height);
    descriptor.dispose();
    buffer.dispose();
    return dims;
  }

  Future<ImageTranslationResult?> _readPersistentResult(String key) async {
    final File cacheFile = File(
      join(_translationCacheDirectory.path, '$key.json'),
    );
    if (!await cacheFile.exists()) return null;
    try {
      final dynamic content = jsonDecode(
        utf8.decode(
          await compute(_decompressJson, await cacheFile.readAsBytes()),
        ),
      );
      if (content is! Map) return null;
      final ImageTranslationResult result =
          ImageTranslationResult.successFromJson(
            Map<String, dynamic>.from(content),
          );
      final String cleaned = _stripReasoning(result.translatedText);
      return cleaned.isEmpty ? null : result.copyWith(translatedText: cleaned);
    } catch (_) {
      return null;
    }
  }

  String _stripReasoning(String text) =>
      text
          .replaceAllMapped(
            RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
            (_) => '',
          )
          .replaceAllMapped(
            RegExp(r'<thinking>[\s\S]*?</thinking>', caseSensitive: false),
            (_) => '',
          )
          .replaceAllMapped(
            RegExp(r'\[/?reasoning\]', caseSensitive: false),
            (_) => '',
          )
          .replaceAll(RegExp(r'\n\s*\n+'), '\n')
          .trim();

  File get _hashIndexFile =>
      File(join(_translationCacheDirectory.path, 'hash-index.json'));

  /// Stores a translation result uploaded by a LAN mobile peer on the host.
  Future<void> storeSharedResult({
    required String persistentKey,
    required String sourceHash,
    String? targetLanguage,
    required ImageTranslationResult result,
  }) => _writePersistentResult(
    persistentKey,
    result,
    sourceHash: sourceHash,
    targetLanguage: targetLanguage,
  );

  Future<({String persistentKey, ImageTranslationResult result})?>
  findSharedResult({
    required String sourceHash,
    String? persistentKey,
    String? targetLanguage,
  }) async {
    if (persistentKey != null &&
        RegExp(r'^[0-9a-f]{64}$').hasMatch(persistentKey)) {
      final ImageTranslationResult? exact = await _readPersistentResult(
        persistentKey,
      );
      if (exact != null) {
        return (persistentKey: persistentKey, result: exact);
      }
    }
    final Map<String, List<Map<String, String>>> index = await _readHashIndex();
    final List<Map<String, String>>? entries = index[sourceHash];
    if (entries == null || entries.isEmpty) {
      return null;
    }
    final Iterable<Map<String, String>> ordered =
        targetLanguage == null || targetLanguage.isEmpty
            ? entries.reversed
            : entries.reversed.where(
              (entry) => entry['targetLanguage'] == targetLanguage,
            );
    for (final Map<String, String> entry in ordered) {
      final String? key = entry['key'];
      if (key == null || key.isEmpty) {
        continue;
      }
      final ImageTranslationResult? loaded = await _readPersistentResult(key);
      if (loaded != null) {
        return (persistentKey: key, result: loaded);
      }
    }
    return null;
  }

  Future<Map<String, List<Map<String, String>>>> _readHashIndex() async {
    final File file = _hashIndexFile;
    if (!await file.exists()) {
      return <String, List<Map<String, String>>>{};
    }
    try {
      final dynamic decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map) {
        return <String, List<Map<String, String>>>{};
      }
      final Map<String, List<Map<String, String>>> result =
          <String, List<Map<String, String>>>{};
      for (final MapEntry<Object?, Object?> entry in decoded.entries) {
        if (entry.key is! String || entry.value is! List) {
          continue;
        }
        final List<Map<String, String>> items = <Map<String, String>>[];
        for (final dynamic item in entry.value as List) {
          if (item is Map && item['key'] is String) {
            items.add(<String, String>{
              'key': item['key'] as String,
              if (item['targetLanguage'] is String)
                'targetLanguage': item['targetLanguage'] as String,
            });
          }
        }
        if (items.isNotEmpty) {
          result[entry.key as String] = items;
        }
      }
      return result;
    } on Object {
      return <String, List<Map<String, String>>>{};
    }
  }

  Future<void> _recordHashIndex({
    required String sourceHash,
    required String key,
    String? targetLanguage,
  }) {
    final Future<void> next = _hashIndexTail.then((_) async {
      final Map<String, List<Map<String, String>>> index =
          await _readHashIndex();
      index.remove(sourceHash);
      final List<Map<String, String>> list =
          index[sourceHash] = <Map<String, String>>[];
      list.add(<String, String>{
        'key': key,
        if (targetLanguage != null && targetLanguage.isNotEmpty)
          'targetLanguage': targetLanguage,
      });
      while (index.length > 2000) {
        index.remove(index.keys.first);
      }
      await _translationCacheDirectory.create(recursive: true);
      await _hashIndexFile.writeAsString(jsonEncode(index), flush: true);
    });
    _hashIndexTail = next.catchError((Object _) {});
    return next;
  }

  Future<void> _writePersistentResult(
    String key,
    ImageTranslationResult result, {
    String? sourceHash,
    String? targetLanguage,
  }) async {
    if (result.status != ImageTranslationStatus.success) {
      return;
    }
    await _translationCacheDirectory.create(recursive: true);
    final File cacheFile = File(
      join(_translationCacheDirectory.path, '$key.json'),
    );
    // gzip-compress off the UI isolate so batch translation never blocks it.
    await cacheFile.writeAsBytes(
      await compute(_compressJson, jsonEncode(result.toJson())),
      flush: true,
    );
    if (sourceHash != null && RegExp(r'^[0-9a-f]{64}$').hasMatch(sourceHash)) {
      await _recordHashIndex(
        sourceHash: sourceHash,
        key: key,
        targetLanguage: targetLanguage,
      );
    }
    // A fresh single-page result supersedes any older context-derived alias.
    _contextHydrationKeys.remove(key);
    final File alias = _contextAliasFile(key);
    if (await alias.exists()) {
      await alias.delete();
    }
  }

  /// Compresses persistent-translation JSON with gzip on a background isolate
  /// via [compute] (see [_writePersistentResult]).
  static Uint8List _compressJson(String content) =>
      Uint8List.fromList(gzip.encode(utf8.encode(content)));

  /// Decompresses persistent-translation JSON; falls back to the raw bytes for
  /// backward compatibility with cache files written before gzip compression.
  static Uint8List _decompressJson(Uint8List data) {
    try {
      return Uint8List.fromList(gzip.decode(data));
    } on FormatException {
      return data;
    }
  }

  /// SHA-256 hex of the source image bytes. Runs off the UI isolate via
  /// [compute] so hashing a multi-MB page never blocks frame production.
  static String _sha256Hex(List<int> bytes) => sha256.convert(bytes).toString();

  Future<_RecognizeResult> _recognize(
    String imagePath, {
    Uint8List? sourceBytes,
    String? sourceHash,
  }) async {
    bool attemptedRemoteOcr = false;
    if (sourceBytes != null &&
        sourceHash != null &&
        lanSharingRuntime.hasReadyRemoteCompute(LanComputeCapability.ocr)) {
      attemptedRemoteOcr = true;
      _setStage(ImageTranslationStage.recognizing);
      final EngineCancellationToken remoteCancelToken =
          EngineCancellationToken();
      _activeRemoteCancelToken = remoteCancelToken;
      final ({
        List<RecognizedTextBlock> blocks,
        int? imageWidth,
        int? imageHeight,
      })?
      remoteOcr;
      try {
        final OcrEngine selectedOcrEngine = engineRegistry.selectedOcr;
        remoteOcr = await lanSharingRuntime.executeRemoteOcr(
          imageBytes: sourceBytes,
          sourceHash: sourceHash,
          configuration: <String, dynamic>{
            'engineId': selectedOcrEngine.descriptor.id,
            'ocrEngine': imageTranslationSetting.ocrEngine.value.name,
            'onnxModelId': imageTranslationSetting.onnxModelId.value,
            'language': imageTranslationSetting.appleLiveTextLanguage.value,
          },
          cancellationToken: remoteCancelToken,
        );
      } finally {
        if (identical(_activeRemoteCancelToken, remoteCancelToken)) {
          _activeRemoteCancelToken = null;
        }
      }
      if (_cancelRequested) {
        throw ImageTranslationException('CANCELED');
      }
      if (remoteOcr != null) {
        return (
          blocks: remoteOcr.blocks,
          containers: const <RecognizedTextContainer>[],
          imageWidth: remoteOcr.imageWidth,
          imageHeight: remoteOcr.imageHeight,
        );
      }
    }
    final OcrEngine engine = engineRegistry.selectedOcr;
    if (attemptedRemoteOcr && !engine.isReady) {
      throw ImageTranslationException(
        lanSharingRuntime.lastRemoteOcrTimedOut ? 'OCR_TIMEOUT' : 'OCR_FAILED',
      );
    }
    final EngineTask<OcrResult> task = engine.recognize(
      OcrEngineRequest(
        imagePath: imagePath,
        configuration: <String, dynamic>{
          'language': imageTranslationSetting.appleLiveTextLanguage.value,
        },
      ),
    );
    _activeEngineTask = task;
    try {
      _setStage(ImageTranslationStage.recognizing);
      final OcrResult result = await task.future.timeout(
        const Duration(minutes: 2),
      );
      return (
        blocks: result.blocks,
        containers: result.containers,
        imageWidth: result.imageWidth,
        imageHeight: result.imageHeight,
      );
    } on EngineTaskCancelledException {
      throw const ImageTranslationException('OCR_CANCELLED');
    } on EngineException catch (error) {
      if (error.code == 'not_ready') {
        throw const ImageTranslationException('OCR_NOT_CONFIGURED');
      }
      throw ImageTranslationException(
        error.code == 'unsupported_platform'
            ? 'OCR_UNSUPPORTED_PLATFORM'
            : error.code == 'no_text'
            ? 'NO_TEXT'
            : 'OCR_FAILED',
      );
    } on TimeoutException {
      task.cancel('image translation OCR timeout');
      throw const ImageTranslationException('OCR_TIMEOUT');
    } finally {
      if (identical(_activeEngineTask, task)) _activeEngineTask = null;
    }
  }

  Future<List<RecognizedTextContainer>> _detectTextContainers(
    Uint8List sourceBytes,
    List<RecognizedTextBlock> blocks,
  ) async {
    if (blocks.length < 2) {
      return const <RecognizedTextContainer>[];
    }
    try {
      final List<Map<String, dynamic>> raw =
          await compute(detectTextContainersFromBytes, <String, dynamic>{
            'bytes': sourceBytes,
            'blocks':
                blocks
                    .map((RecognizedTextBlock block) => block.toJson())
                    .toList(),
          });
      return raw
          .map(
            (Map<String, dynamic> json) =>
                RecognizedTextContainer.fromJson(json),
          )
          .toList(growable: false);
    } catch (error, stack) {
      log.warning('Text-container detection skipped: $error');
      log.trace(stack);
      return const <RecognizedTextContainer>[];
    }
  }

  Future<DetectionResult?> _detectBubbleRegions(String imagePath) async {
    final DetectionEngine? detector = engineRegistry.findDetection(
      'manga109-bubble-segmentation',
    );
    if (detector == null || !detector.isReady) {
      return null;
    }
    final EngineTask<DetectionResult> task = detector.detect(
      EngineImageRequest(imagePath: imagePath),
    );
    _activeDetectionTask = task;
    try {
      return await task.future.timeout(const Duration(minutes: 2));
    } on TimeoutException {
      task.cancel('bubble detection timeout');
      return null;
    } on EngineTaskCancelledException {
      return null;
    } catch (error, stack) {
      log.warning('Manga109 bubble detection skipped: $error');
      log.trace(stack);
      return null;
    } finally {
      if (identical(_activeDetectionTask, task)) {
        _activeDetectionTask = null;
      }
    }
  }

  List<RecognizedTextContainer> _containersFromBubbleDetection(
    List<RecognizedTextBlock> blocks,
    DetectionResult? detection, {
    required int imageWidth,
    required int imageHeight,
  }) {
    if (blocks.isEmpty || detection == null) {
      return const <RecognizedTextContainer>[];
    }
    final List<RecognizedTextContainer> containers =
        <RecognizedTextContainer>[];
    for (final DetectedTextRegion region in detection.regions) {
      if (imageWidth <= 0 ||
          imageHeight <= 0 ||
          region.width >= imageWidth * 0.95 ||
          region.height >= imageHeight * 0.95 ||
          region.width * region.height >= imageWidth * imageHeight * 0.8) {
        continue;
      }
      final List<int> indices = <int>[];
      for (int blockIndex = 0; blockIndex < blocks.length; blockIndex++) {
        final RecognizedTextBlock block = blocks[blockIndex];
        final double centerX = block.left + block.width / 2;
        final double centerY = block.top + block.height / 2;
        if (centerX >= region.left &&
            centerX <= region.left + region.width &&
            centerY >= region.top &&
            centerY <= region.top + region.height) {
          indices.add(blockIndex);
        }
      }
      if (indices.isNotEmpty) {
        containers.add(
          RecognizedTextContainer(
            blockIndices: indices,
            left: region.left,
            top: region.top,
            width: region.width,
            height: region.height,
            confidence: region.confidence,
          ),
        );
      }
    }
    return containers;
  }

  Future<File> exportOverlay(ImageTranslationRequest request) async {
    final String? imagePath = request.imagePath;
    if (imagePath == null) {
      throw const ImageTranslationException('IMAGE_SOURCE_UNAVAILABLE');
    }
    final ImageTranslationResult result = resultFor(request.cacheKey);
    final Uint8List source = await File(imagePath).readAsBytes();
    final Directory directory = Directory(
      join(pathService.jhOcrModelDir.path, 'overlays'),
    );
    final File output = File(
      join(
        directory.path,
        'translation_${sha256.convert(source).toString().substring(0, 16)}.png',
      ),
    );
    return _renderTranslation(source, result, output, embedded: false);
  }

  /// Renders translated bubbles directly onto an already repaired page.
  /// The output key includes the repaired pixels, translated text and layout.
  static Future<File> renderEmbeddedTranslation({
    required String repairedPath,
    required String repairedHash,
    required ImageTranslationResult result,
  }) async {
    final sourceSize = Size(
      (result.imageWidth ?? 0).toDouble(),
      (result.imageHeight ?? 0).toDouble(),
    );
    final entries = translationBubbleEntries(result, sourceSize);
    if (entries.isEmpty) {
      throw const ImageTranslationException('OVERLAY_NOT_READY');
    }
    final fingerprint = sha256.convert(
      utf8.encode(
        jsonEncode([
          'embedded-text-v1',
          repairedHash,
          sourceSize.width,
          sourceSize.height,
          for (final (rect, text) in entries)
            [rect.left, rect.top, rect.right, rect.bottom, text],
        ]),
      ),
    );
    final output = File(
      '${withoutExtension(repairedPath)}.embedded.$fingerprint.png',
    );
    if (await output.exists() && await output.length() > 0) {
      return output;
    }
    return _renderTranslation(
      await File(repairedPath).readAsBytes(),
      result,
      output,
      embedded: true,
      cachedEntries: entries,
    );
  }

  static Future<File> _renderTranslation(
    Uint8List source,
    ImageTranslationResult result,
    File output, {
    required bool embedded,
    List<(Rect, String)>? cachedEntries,
  }) async {
    if (result.status != ImageTranslationStatus.success) {
      throw const ImageTranslationException('OVERLAY_NOT_READY');
    }
    final ui.Codec codec = await ui.instantiateImageCodec(source);
    try {
      final ui.Image background = (await codec.getNextFrame()).image;
      try {
        final size = Size(
          background.width.toDouble(),
          background.height.toDouble(),
        );
        final sourceSize = Size(
          (result.imageWidth ?? background.width).toDouble(),
          (result.imageHeight ?? background.height).toDouble(),
        );
        final entries =
            cachedEntries ?? translationBubbleEntries(result, sourceSize);
        if (entries.isEmpty || sourceSize.isEmpty) {
          throw const ImageTranslationException('OVERLAY_NOT_READY');
        }
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder)
          ..drawImage(background, Offset.zero, Paint());
        canvas.save();
        canvas.scale(
          size.width / sourceSize.width,
          size.height / sourceSize.height,
        );
        if (!embedded) {
          for (final (rect, _) in entries) {
            paintTranslationBubbleBackground(canvas, rect);
          }
        }
        for (final (rect, text) in entries) {
          paintTranslationBubbleText(
            canvas,
            rect,
            text,
            Bidi.detectRtlDirectionality(text)
                ? TextDirection.rtl
                : TextDirection.ltr,
            outlined: embedded,
          );
        }
        canvas.restore();
        final picture = recorder.endRecording();
        try {
          final raster = await picture.toImage(
            background.width,
            background.height,
          );
          try {
            final raw = await raster.toByteData(
              format: ui.ImageByteFormat.rawStraightRgba,
            );
            if (raw == null) {
              throw const ImageTranslationException('OVERLAY_ENCODE_FAILED');
            }
            final png = await compute(_encodePngOverlay, (
              raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
              raster.width,
              raster.height,
            ));
            await output.parent.create(recursive: true);
            final temporary = await output.parent.createTemp('.translation-');
            try {
              final file = File(join(temporary.path, 'page.png'));
              await file.writeAsBytes(png);
              await file.rename(output.path);
            } finally {
              await temporary.delete(recursive: true);
            }
            return output;
          } finally {
            raster.dispose();
          }
        } finally {
          picture.dispose();
        }
      } finally {
        background.dispose();
      }
    } finally {
      codec.dispose();
    }
  }

  /// PNG-encodes raw RGBA pixels on a background isolate (see [exportOverlay]).
  /// The payload is a (rgba, width, height) record; input and output are plain
  /// byte lists so they can cross the isolate boundary. Implements the minimal
  /// PNG container by hand (signature + IHDR + zlib-compressed IDAT + IEND) to
  /// avoid pulling a codec package into the dependency graph.
  static Uint8List _encodePngOverlay(
    (Uint8List rgba, int width, int height) payload,
  ) {
    final (Uint8List rgba, int width, int height) = payload;
    final BytesBuilder builder = BytesBuilder(copy: false);
    builder.add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    final ByteData ihdr =
        ByteData(13)
          ..setUint32(0, width)
          ..setUint32(4, height)
          ..setUint8(8, 8) // bit depth
          ..setUint8(9, 6) // color type: truecolor with alpha
          ..setUint8(10, 0) // compression: deflate
          ..setUint8(11, 0) // filter method
          ..setUint8(12, 0); // interlace: none
    _addPngChunk(builder, 'IHDR', ihdr.buffer.asUint8List());

    // Each scanline is prefixed with filter type 0 (None) and the whole
    // payload is zlib-compressed (the format PNG requires for IDAT).
    final int stride = width * 4;
    final Uint8List scanlines = Uint8List(rgba.length + height);
    int src = 0;
    int dst = 0;
    for (int y = 0; y < height; y++) {
      scanlines[dst++] = 0;
      scanlines.setRange(dst, dst + stride, rgba, src);
      src += stride;
      dst += stride;
    }
    _addPngChunk(builder, 'IDAT', ZLibCodec(level: 1).encode(scanlines));
    _addPngChunk(builder, 'IEND', const []);
    return builder.takeBytes();
  }

  static void _addPngChunk(BytesBuilder builder, String type, List<int> data) {
    final Uint8List typeBytes = ascii.encode(type);
    final Uint8List chunk =
        Uint8List(typeBytes.length + data.length)
          ..setRange(0, typeBytes.length, typeBytes)
          ..setRange(typeBytes.length, typeBytes.length + data.length, data);
    final ByteData length = ByteData(4)..setUint32(0, data.length);
    final ByteData crc = ByteData(4)..setUint32(0, _pngCrc32(chunk));
    builder.add(length.buffer.asUint8List());
    builder.add(chunk);
    builder.add(crc.buffer.asUint8List());
  }

  static final List<int> _pngCrcTable = List<int>.generate(256, (index) {
    int crc = index;
    for (int bit = 0; bit < 8; bit++) {
      crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : crc >> 1;
    }
    return crc;
  }, growable: false);

  static int _pngCrc32(List<int> data) {
    int crc = 0xFFFFFFFF;
    for (final int byte in data) {
      crc = (crc >> 8) ^ _pngCrcTable[(crc ^ byte) & 0xFF];
    }
    return crc ^ 0xFFFFFFFF;
  }

  /// On-device translation through Apple's Translation framework. Only used in
  /// Apple Live Text mode with the third-party API toggle off; on systems that
  /// do not support it the native side reports TRANSLATION_UNAVAILABLE.
  ///
  /// The OCR reports one block per visual line, so a speech bubble that spans
  /// several lines arrives as several blocks. Apple's framework has no
  /// cross-request context, so each multi-line utterance is folded into ONE
  /// request (its lines joined by newlines) to be translated as a coherent
  /// whole instead of as isolated fragments. Each group's output is then
  /// re-split back into the group's line count so the read-page overlay keeps
  /// a 1:1 mapping between recognized blocks and translated lines; when the
  /// framework cannot translate a group it returns the source unchanged, which
  /// re-splits back into the original lines.
  Future<List<String>> _translateAppleLines(List<String> lines) async {
    final TranslationEngine engine =
        engineRegistry.findTranslation('apple-translation')!;
    final List<RecognizedTextBlock> blocks = lines
        .map(
          (String line) => RecognizedTextBlock(
            text: line,
            confidence: 1,
            width: 1,
            height: 1,
          ),
        )
        .toList(growable: false);
    try {
      final TranslationResult result =
          await engine
              .translate(
                TranslationEngineRequest(
                  blocks: blocks,
                  targetLanguage: _appleTargetLanguage(),
                  // Gallery title/comment auto-translation always lets the native
                  // side auto-detect the source language. The Apple Live Text
                  // recognition-language picker is an OCR/translation hint for the
                  // image path, not a hard constraint for free-text translation.
                  sourceLanguage: null,
                ),
              )
              .future;
      return result.lines;
    } on EngineException catch (error) {
      throw ImageTranslationException(switch (error.code) {
        'translation_unavailable' => 'TRANSLATION_UNAVAILABLE',
        'translation_not_installed' => 'TRANSLATION_NOT_INSTALLED',
        _ => 'TRANSLATION_FAILED',
      });
    }
  }

  // ---------------------------------------------------------------------------
  // Gallery title / comment auto-translation (Apple on-device only)
  // ---------------------------------------------------------------------------

  static const int maxGalleryTextCacheEntries = 2000;
  static const int _galleryTextConcurrency = 4;

  /// LRU cache (insertion-ordered map) keyed by [String _galleryTextKey].
  final Map<String, String> _galleryTextCache = {};

  /// Keys whose translation failed this session, so a visible burst of titles
  /// does not retry the same unavailable text on every rebuild.
  final Set<String> _galleryTextFailed = {};
  final Map<String, Completer<String>> _galleryTextCompleters = {};
  final List<Future<void> Function()> _galleryTextQueue = [];
  int _galleryTextActive = 0;
  Timer? _galleryTextSaveTimer;

  /// Single in-flight cache load, shared by concurrent callers so the first
  /// visible burst waits for the persisted entries instead of re-translating.
  Future<void>? _galleryTextCacheLoadFuture;

  File get _galleryTextCacheFile =>
      File(join(_translationCacheDirectory.path, 'gallery_text_cache.json'));

  bool get _galleryTextEnabled =>
      (Platform.isIOS || Platform.isMacOS) &&
      imageTranslationSetting.autoTranslateGalleryText.value &&
      imageTranslationSetting.usesAppleOnDeviceTranslation;

  String _galleryTextKey(String text) =>
      sha256
          .convert(
            utf8.encode(
              jsonEncode({
                'text': text,
                'target': imageTranslationSetting.targetLanguage.value,
                'source': imageTranslationSetting.appleLiveTextLanguage.value,
              }),
            ),
          )
          .toString();

  /// The current translation of [text] if cached, or null when the feature is
  /// off or the text has not been translated yet. Synchronous so widgets can
  /// read the cache directly in build.
  String? galleryTextTranslationFor(String text) {
    if (!_galleryTextEnabled) return null;
    return _galleryTextCache[_galleryTextKey(text)];
  }

  /// Translates a gallery title or a comment text run on-device, returning
  /// [text] unchanged when the feature is disabled, unavailable, or the native
  /// translation fails — callers can always render the returned string. A
  /// modest worker queue keeps bursts of visible titles from spawning parallel
  /// TranslationSessions, and in-flight requests share one Future per key.
  Future<String> translateGalleryText(String text) async {
    if (!_galleryTextEnabled) return text;
    if (text.trim().isEmpty) return text;
    final String key = _galleryTextKey(text);
    // Fast paths so cached, failed, or in-flight texts never occupy a queue
    // slot or hit the native translation again.
    final String? cached = _galleryTextCache[key];
    if (cached != null) return cached;
    if (_galleryTextFailed.contains(key)) return text;
    final Completer<String>? existing = _galleryTextCompleters[key];
    if (existing != null) {
      return existing.future;
    }
    final Completer<String> completer = Completer<String>();
    _galleryTextCompleters[key] = completer;
    _enqueueGalleryTextTranslation(
      () => _runGalleryTextTranslation(key, text, completer),
    );
    return completer.future;
  }

  void _enqueueGalleryTextTranslation(Future<void> Function() task) {
    _galleryTextQueue.add(task);
    _pumpGalleryTextQueue();
  }

  void _pumpGalleryTextQueue() {
    while (_galleryTextActive < _galleryTextConcurrency &&
        _galleryTextQueue.isNotEmpty) {
      final Future<void> Function() task = _galleryTextQueue.removeAt(0);
      _galleryTextActive++;
      task().whenComplete(() {
        _galleryTextActive--;
        _pumpGalleryTextQueue();
      });
    }
  }

  Future<void> _runGalleryTextTranslation(
    String key,
    String text,
    Completer<String> completer,
  ) async {
    String result = text;
    try {
      await _ensureGalleryTextCacheLoaded();
      final String? cached = _galleryTextCache[key];
      if (cached != null) {
        result = cached;
      } else if (!_galleryTextFailed.contains(key)) {
        final String translated =
            (await _translateAppleLines(<String>[text])).first;
        if (translated.trim().isNotEmpty) {
          result = translated;
          _galleryTextCache[key] = translated;
          _evictGalleryTextCache();
          _scheduleGalleryTextCacheSave();
        }
      }
    } on ImageTranslationException {
      _galleryTextFailed.add(key);
    } on Exception {
      _galleryTextFailed.add(key);
    } finally {
      _galleryTextCompleters.remove(key);
      if (!completer.isCompleted) completer.complete(result);
    }
  }

  void _evictGalleryTextCache() {
    while (_galleryTextCache.length > maxGalleryTextCacheEntries) {
      _galleryTextCache.remove(_galleryTextCache.keys.first);
    }
  }

  Future<void> _ensureGalleryTextCacheLoaded() =>
      _galleryTextCacheLoadFuture ??= _loadGalleryTextCache();

  Future<void> _loadGalleryTextCache() async {
    try {
      if (!await _galleryTextCacheFile.exists()) return;
      final Uint8List bytes = await _galleryTextCacheFile.readAsBytes();
      // Decompress off the UI isolate; jsonDecode of the (capped) map is light.
      final Uint8List decompressed = await compute(_decompressJson, bytes);
      final dynamic content = jsonDecode(utf8.decode(decompressed));
      if (content is! Map) return;
      content.forEach((key, value) {
        if (key is String && value is String) {
          _galleryTextCache[key] = value;
        }
      });
      _evictGalleryTextCache();
    } catch (_) {
      // Corrupt cache: ignore and rebuild from scratch.
    }
  }

  void _scheduleGalleryTextCacheSave() {
    _galleryTextSaveTimer?.cancel();
    _galleryTextSaveTimer = Timer(const Duration(seconds: 1), () async {
      try {
        await _galleryTextCacheFile.parent.create(recursive: true);
        // Serialize + gzip off the UI isolate so scroll-heavy bursts don't jank.
        final Uint8List compressed = await compute(
          _compressJson,
          jsonEncode(_galleryTextCache),
        );
        await _galleryTextCacheFile.writeAsBytes(compressed, flush: true);
      } catch (e) {
        log.warning('Failed to save gallery text translation cache: $e');
      }
    });
  }

  /// Maps the [ImageTranslationSetting.targetLanguage] display string to a
  /// BCP-47 language code understood by Apple's Translation framework.
  String _appleTargetLanguage() =>
      LanTranslationComputeExecutor.appleLanguageCodeFor(
        imageTranslationSetting.targetLanguage.value,
      );

  /// Optional BCP-47 source language for Apple on-device translation, taken
  /// from the Apple Live Text recognition language. Null lets the native side
  /// auto-detect the source language.
  String? _appleSourceLanguage() {
    final String value = imageTranslationSetting.appleLiveTextLanguage.value;
    if (value.trim().isEmpty || value.trim() == 'auto') {
      return null;
    }
    return value.split(',').first.trim();
  }

  Future<List<String>> fetchModels({
    required ImageTranslationProvider provider,
    required String apiBaseUrl,
    required String apiKey,
  }) async {
    final String baseUrl = _trimUrl(apiBaseUrl);
    if (baseUrl.isEmpty || apiKey.trim().isEmpty) {
      throw const ImageTranslationException('API_CONFIGURATION_REQUIRED');
    }
    final Dio dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
      ),
    );
    final Response<dynamic> response = await dio.get(
      _modelsEndpoint(baseUrl, provider),
      options: Options(
        headers:
            provider == ImageTranslationProvider.anthropic
                ? _anthropicHeaders(apiKey)
                : _openAIHeaders(apiKey),
      ),
    );
    final dynamic models = response.data is Map ? response.data['data'] : null;
    if (models is! List) {
      throw const ImageTranslationException('MODELS_INVALID_RESPONSE');
    }
    final List<String> ids =
        models
            .whereType<Map>()
            .map((model) => model['id'])
            .whereType<String>()
            .where((id) => id.trim().isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    if (ids.isEmpty) throw const ImageTranslationException('MODELS_EMPTY');
    return ids;
  }

  String _modelsEndpoint(String baseUrl, ImageTranslationProvider provider) =>
      provider == ImageTranslationProvider.anthropic
          ? _appendPath(baseUrl, 'models')
          : _appendPath(baseUrl, 'models');

  String _appendPath(String baseUrl, String path) {
    final String normalized = _trimUrl(baseUrl);
    return '$normalized/$path';
  }

  String _trimUrl(String value) =>
      value.trim().replaceFirst(RegExp(r'/+$'), '');

  Map<String, String> _openAIHeaders(String apiKey) => {
    'Authorization': 'Bearer ${apiKey.trim()}',
    'Content-Type': 'application/json',
  };

  Map<String, String> _anthropicHeaders(String apiKey) => {
    'x-api-key': apiKey.trim(),
    'anthropic-version': '2023-06-01',
    'Content-Type': 'application/json',
  };

  /// Upper bound on in-memory translation results. Batch-translating a long
  /// gallery used to accumulate one entry per page forever; evicting the
  /// least-recently-used entry keeps memory bounded. The on-disk persistent
  /// cache is untouched, so an evicted page is re-read from disk on demand.
  static const int maxCachedResults = 200;

  void _set(String cacheKey, ImageTranslationResult result) {
    // Remove-then-reinsert so a re-used key counts as most-recently-used
    // (Dart maps keep insertion order).
    _results.remove(cacheKey);
    _results[cacheKey] = result;
    if (_results.length > maxCachedResults) {
      final String evicted = _results.keys.first;
      _results.remove(evicted);
      log.warning(
        'Image translation result cache exceeded $maxCachedResults entries, '
        'evicted oldest: $evicted',
      );
      update([taskId(evicted)]);
    }
    update([taskId(cacheKey)]);
  }
}

/// Resolves complete translated bubbles in upright source-image coordinates.
List<(Rect, String)> translationBubbleEntries(
  ImageTranslationResult result,
  Size sourceSize,
) {
  final groups = translationTextGroups(
    result.blocks,
    merge: result.mergeTextBlocks,
    containers: result.containers,
  );
  final lines = result.translatedText.split('\n');
  final entries = <(Rect, String)>[];
  final rawRects = <Rect>[];
  final anchored = <bool>[];
  final texts = <String>[];
  for (int i = 0; i < groups.length; i++) {
    final group = groups[i];
    final grouped =
        i < result.translatedGroups.length
            ? result.translatedGroups[i].trim()
            : '';
    final text =
        grouped.isNotEmpty
            ? grouped
            : group.blockIndices
                .where((index) => index < lines.length)
                .map((index) => lines[index].trim())
                .where((line) => line.isNotEmpty)
                .join(' ');
    if (text.isEmpty) {
      continue;
    }
    final explicitBounds = explicitRenderBoundsForRecognizedTextGroup(
      group,
      result.containers,
    );
    final bounds =
        explicitBounds ??
        renderBoundsForRecognizedTextGroup(group, result.blocks);
    final bool isLongParagraph =
        text.length >= 80 && bounds.width > bounds.height * 1.4;
    final double padX = isLongParagraph ? 10 : 8;
    final double padY = isLongParagraph ? 8 : 6;
    final rect = safeTranslationBackgroundRect(
      Rect.fromLTRB(
        bounds.left - padX,
        bounds.top - padY,
        bounds.right + padX,
        bounds.bottom + padY,
      ),
      sourceSize,
    );
    if (rect != null) {
      rawRects.add(rect);
      anchored.add(explicitBounds != null);
      texts.add(text);
    }
  }
  final resolvedRects = resolveNonOverlappingBubbleRects(
    rawRects,
    anchored: anchored,
  );
  for (int i = 0; i < resolvedRects.length; i++) {
    entries.add((resolvedRects[i], texts[i]));
  }
  return entries;
}

/// Resolves pairwise overlaps between translation bubble backing plates using
/// scale-invariant penetration checks. Container-backed bubbles act as fixed
/// anchors so loose OCR-clustered plates trim around them instead of eating
/// into real detected bubble interiors. Never collapses a valid rect to empty.
List<Rect> resolveNonOverlappingBubbleRects(
  List<Rect> input, {
  List<bool>? anchored,
  double minExtent = 16,
  double gutter = 1,
}) {
  if (input.length <= 1) {
    return List<Rect>.from(input);
  }
  final List<Rect> rects = List<Rect>.from(input);
  final List<bool> isAnchored =
      anchored != null && anchored.length == input.length
          ? anchored
          : List<bool>.filled(input.length, false);

  bool validSize(Rect r, Rect orig) =>
      r.width >= math.min(orig.width, minExtent) &&
      r.height >= math.min(orig.height, minExtent);

  for (int pass = 0; pass < 3; pass++) {
    bool changed = false;
    for (int i = 0; i < rects.length; i++) {
      for (int j = i + 1; j < rects.length; j++) {
        final Rect a = rects[i];
        final Rect b = rects[j];
        final Rect inter = a.intersect(b);
        if (inter.width <= 0 || inter.height <= 0) {
          continue;
        }
        final bool aFixed = isAnchored[i];
        final bool bFixed = isAnchored[j];
        final double relX = inter.width / math.max(1, math.min(a.width, b.width));
        final double relY =
            inter.height / math.max(1, math.min(a.height, b.height));
        final bool splitHoriz = relX < relY;

        Rect nextA = a;
        Rect nextB = b;

        if (splitHoriz) {
          final bool aIsLeft = a.center.dx <= b.center.dx;
          final double mid = (inter.left + inter.right) / 2;
          if (aFixed && !bFixed) {
            nextB =
                aIsLeft
                    ? Rect.fromLTRB(a.right + gutter, b.top, b.right, b.bottom)
                    : Rect.fromLTRB(b.left, b.top, a.left - gutter, b.bottom);
          } else if (bFixed && !aFixed) {
            nextA =
                aIsLeft
                    ? Rect.fromLTRB(a.left, a.top, b.left - gutter, a.bottom)
                    : Rect.fromLTRB(b.right + gutter, a.top, a.right, a.bottom);
          } else {
            if (aIsLeft) {
              nextA = Rect.fromLTRB(a.left, a.top, mid - gutter, a.bottom);
              nextB = Rect.fromLTRB(mid + gutter, b.top, b.right, b.bottom);
            } else {
              nextB = Rect.fromLTRB(b.left, b.top, mid - gutter, b.bottom);
              nextA = Rect.fromLTRB(mid + gutter, a.top, a.right, a.bottom);
            }
          }
        } else {
          final bool aIsTop = a.center.dy <= b.center.dy;
          final double mid = (inter.top + inter.bottom) / 2;
          if (aFixed && !bFixed) {
            nextB =
                aIsTop
                    ? Rect.fromLTRB(b.left, a.bottom + gutter, b.right, b.bottom)
                    : Rect.fromLTRB(b.left, b.top, b.right, a.top - gutter);
          } else if (bFixed && !aFixed) {
            nextA =
                aIsTop
                    ? Rect.fromLTRB(a.left, a.top, a.right, b.top - gutter)
                    : Rect.fromLTRB(a.left, b.bottom + gutter, a.right, a.bottom);
          } else {
            if (aIsTop) {
              nextA = Rect.fromLTRB(a.left, a.top, a.right, mid - gutter);
              nextB = Rect.fromLTRB(b.left, mid + gutter, b.right, b.bottom);
            } else {
              nextB = Rect.fromLTRB(b.left, b.top, b.right, mid - gutter);
              nextA = Rect.fromLTRB(a.left, mid + gutter, a.right, a.bottom);
            }
          }
        }

        final bool aOk = validSize(nextA, input[i]);
        final bool bOk = validSize(nextB, input[j]);
        if (aOk && nextA != a) {
          rects[i] = nextA;
          changed = true;
        }
        if (bOk && nextB != b) {
          rects[j] = nextB;
          changed = true;
        }
        // If one box enveloped the other so trimming on the chosen axis was
        // invalid for the smaller rect, trim the larger enveloping box instead
        // so the smaller bubble stays intact.
        if (!aOk && !aFixed && bOk) {
          final double areaA = a.width * a.height;
          final double areaB = b.width * b.height;
          if (areaB > areaA && !bFixed) {
            final Rect shrinkB =
                splitHoriz
                    ? (b.center.dx <= a.center.dx
                        ? Rect.fromLTRB(b.left, b.top, a.left - gutter, b.bottom)
                        : Rect.fromLTRB(a.right + gutter, b.top, b.right, b.bottom))
                    : (b.center.dy <= a.center.dy
                        ? Rect.fromLTRB(b.left, b.top, b.right, a.top - gutter)
                        : Rect.fromLTRB(b.left, a.bottom + gutter, b.right, b.bottom));
            if (validSize(shrinkB, input[j])) {
              rects[j] = shrinkB;
              changed = true;
            }
          }
        } else if (!bOk && !bFixed && aOk) {
          final double areaA = a.width * a.height;
          final double areaB = b.width * b.height;
          if (areaA > areaB && !aFixed) {
            final Rect shrinkA =
                splitHoriz
                    ? (a.center.dx <= b.center.dx
                        ? Rect.fromLTRB(a.left, a.top, b.left - gutter, a.bottom)
                        : Rect.fromLTRB(b.right + gutter, a.top, a.right, a.bottom))
                    : (a.center.dy <= b.center.dy
                        ? Rect.fromLTRB(a.left, a.top, a.right, b.top - gutter)
                        : Rect.fromLTRB(a.left, b.bottom + gutter, a.right, a.bottom));
            if (validSize(shrinkA, input[i])) {
              rects[i] = shrinkA;
              changed = true;
            }
          }
        }
      }
    }
    if (!changed) {
      break;
    }
  }
  return rects;
}

/// Paints the white rounded pill behind one translated bubble. Drawn for ALL
/// bubbles before any text (see [paintTranslationBubbleText]) so a later
/// bubble never covers an earlier line's wrapped text overflow. Shared by the
/// read-page overlay and the exported overlay PNG so both render identically.
Rect? safeTranslationBackgroundRect(Rect rect, Size canvasSize) {
  if (!rect.left.isFinite ||
      !rect.top.isFinite ||
      !rect.right.isFinite ||
      !rect.bottom.isFinite ||
      rect.width <= 0 ||
      rect.height <= 0 ||
      canvasSize.width <= 0 ||
      canvasSize.height <= 0) {
    return null;
  }
  final Rect clipped = rect.intersect(Offset.zero & canvasSize);
  if (clipped.width <= 0 || clipped.height <= 0) {
    return null;
  }
  // A malformed detector/OCR rectangle must not become a page-sized backing
  // plate over the complete translated image.
  if (clipped.width >= canvasSize.width * 0.95 &&
      clipped.height >= canvasSize.height * 0.95) {
    return null;
  }
  return clipped;
}

void paintTranslationBubbleBackground(
  Canvas canvas,
  Rect rect, {
  Color? color,
  double? opacity,
}) {
  final bool isTallBubble = rect.height > rect.width * 1.55;
  final bool isWideParagraph = rect.width > rect.height * 1.4 && rect.height >= 140;
  final double radius =
      isWideParagraph
          ? 6
          : isTallBubble
          ? math.min(20, rect.width * 0.28)
          : math.min(12, math.min(rect.width, rect.height) * 0.18);
  final RRect rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
  final Color configured =
      color ?? imageTranslationSetting.translationBackgroundColor.value;
  final int alpha = ((opacity ??
              imageTranslationSetting.translationBackgroundOpacity.value) *
          255)
      .round()
      .clamp(0, 255);
  canvas.drawRRect(rrect, Paint()..color = configured.withAlpha(alpha));
}

bool _isVerticalCjkBubble(Rect rect, String text) {
  if (rect.height <= rect.width * 1.55) {
    return false;
  }
  final String compact = text.replaceAll(RegExp(r'\s+'), '');
  if (compact.length < 2) {
    return false;
  }
  int cjkOrPunct = 0;
  int latin = 0;
  for (final int rune in compact.runes) {
    if ((rune >= 0x3000 && rune <= 0x9FFF) ||
        (rune >= 0xFF00 && rune <= 0xFFEF) ||
        rune == 0x2665 /* ♥ */ ||
        rune == 0x301C /* 〜 */ ||
        rune == 0x007E /* ~ */ ||
        rune == 0x002A /* * */ ||
        rune == 0x0021 /* ! */ ||
        rune == 0x003F /* ? */) {
      cjkOrPunct++;
    } else if ((rune >= 0x0041 && rune <= 0x005A) ||
        (rune >= 0x0061 && rune <= 0x007A)) {
      latin++;
    }
  }
  return cjkOrPunct / compact.runes.length >= 0.65 && latin <= 4;
}

const Set<String> _verticalNoStartChars = <String>{
  '。',
  '、',
  '，',
  '！',
  '？',
  '!',
  '?',
  '）',
  '」',
  '』',
  '”',
  '♥',
  '~',
  '〜',
  '…',
  '—',
};

const Set<String> _verticalRotateChars = <String>{
  '~',
  '〜',
  'ー',
  '—',
  '…',
  '（',
  '）',
  '(',
  ')',
  '「',
  '」',
  '『',
  '』',
};

const Set<String> _verticalCornerPunctChars = <String>{'。', '、', '，'};

List<List<String>> _layoutVerticalColumns(
  String text,
  double height,
  double fontSize,
) {
  final double stepY = fontSize * 1.06;
  final int maxRows = math.max(1, (height / stepY).floor());
  final List<List<String>> cols = <List<String>>[<String>[]];
  for (final int rune in text.runes) {
    final String ch = String.fromCharCode(rune);
    if (ch == '\n') {
      if (cols.last.isNotEmpty) {
        cols.add(<String>[]);
      }
      continue;
    }
    if (cols.last.length >= maxRows) {
      if (_verticalNoStartChars.contains(ch)) {
        cols.last.add(ch);
        continue;
      }
      cols.add(<String>[]);
    }
    cols.last.add(ch);
  }
  return cols.where((List<String> col) => col.isNotEmpty).toList();
}

double _fitVerticalCjkFontSize(
  String text,
  double maxWidth,
  double maxHeight, {
  double minFont = 8,
  double maxFont = 24,
}) {
  double low = minFont;
  double high = maxFont;
  double best = minFont;
  while (low <= high) {
    final double mid = (low + high) / 2;
    final List<List<String>> cols = _layoutVerticalColumns(
      text,
      maxHeight,
      mid,
    );
    final double neededW = cols.length * mid * 1.24;
    final int maxColLen = cols.fold<int>(
      0,
      (int prev, List<String> col) => math.max(prev, col.length),
    );
    final double neededH = maxColLen * mid * 1.06;
    if (neededW <= maxWidth + 2 && neededH <= maxHeight + mid * 0.4) {
      best = mid;
      low = mid + 0.5;
    } else {
      high = mid - 0.5;
    }
  }
  return best;
}

void _paintVerticalCjkText(
  Canvas canvas,
  Rect rect,
  String text,
  TextDirection textDirection, {
  double? fontSize,
  bool outlined = false,
}) {
  final double padX = math.max(4, rect.width * 0.08);
  final double padY = math.max(6, rect.height * 0.05);
  final double innerW = math.max(8, rect.width - padX * 2);
  final double innerH = math.max(8, rect.height - padY * 2);
  final double resolvedFontSize =
      fontSize ??
      _fitVerticalCjkFontSize(
        text,
        innerW,
        innerH,
        minFont: outlined ? 1 : 8,
        maxFont: 24,
      );
  final List<List<String>> cols = _layoutVerticalColumns(
    text,
    innerH,
    resolvedFontSize,
  );
  if (cols.isEmpty) {
    return;
  }
  final double colStep = resolvedFontSize * 1.24;
  final double stepY = resolvedFontSize * 1.06;
  final double totalW = cols.length * colStep;
  final int maxColLen = cols.fold<int>(
    0,
    (int prev, List<String> col) => math.max(prev, col.length),
  );
  final double maxColH = maxColLen * stepY;
  final double startXRight = rect.center.dx + totalW / 2 - colStep / 2;
  final double startYTop = rect.center.dy - maxColH / 2;
  final TextStyle style = TextStyle(
    color: const Color(0xFF0D0D0D),
    fontSize: resolvedFontSize,
    height: 1.0,
    fontWeight: outlined ? FontWeight.w600 : FontWeight.w500,
    shadows:
        outlined
            ? <Shadow>[
              Shadow(color: Colors.white, blurRadius: resolvedFontSize * 0.15),
            ]
            : null,
  );

  canvas.save();
  canvas.clipRect(rect);
  for (int ci = 0; ci < cols.length; ci++) {
    final double cx = startXRight - ci * colStep;
    final List<String> col = cols[ci];
    for (int ri = 0; ri < col.length; ri++) {
      final String ch = col[ri];
      final double cy = startYTop + (ri + 0.5) * stepY;
      final TextPainter glyph = TextPainter(
        text: TextSpan(text: ch, style: style),
        textDirection: textDirection,
      )..layout();
      if (_verticalRotateChars.contains(ch)) {
        canvas.save();
        canvas.translate(cx, cy);
        canvas.rotate(math.pi / 2);
        glyph.paint(canvas, Offset(-glyph.width / 2, -glyph.height / 2));
        canvas.restore();
      } else if (_verticalCornerPunctChars.contains(ch)) {
        glyph.paint(
          canvas,
          Offset(
            cx - glyph.width / 2 + resolvedFontSize * 0.22,
            cy - glyph.height / 2 - resolvedFontSize * 0.20,
          ),
        );
      } else {
        glyph.paint(canvas, Offset(cx - glyph.width / 2, cy - glyph.height / 2));
      }
      glyph.dispose();
    }
  }
  canvas.restore();
}

/// Paints one translated utterance into its bubble [rect], sized to fit both
/// the width and the height of the box. Tall CJK bubbles are laid out in
/// natural right-to-left vertical columns; horizontal bubbles and wide
/// paragraphs use balanced centered or left-aligned typesetting.
void paintTranslationBubbleText(
  Canvas canvas,
  Rect rect,
  String translation,
  TextDirection textDirection, {
  double? fontSize,
  bool outlined = false,
}) {
  if (_isVerticalCjkBubble(rect, translation)) {
    _paintVerticalCjkText(
      canvas,
      rect,
      translation,
      textDirection,
      fontSize: fontSize,
      outlined: outlined,
    );
    return;
  }
  final bool isLongParagraph =
      translation.length >= 80 && rect.width > rect.height * 1.4;
  final double padX = isLongParagraph ? 12 : math.max(5, rect.width * 0.06);
  final double padY = isLongParagraph ? 10 : math.max(3, rect.height * 0.05);
  final double maxWidth = math.max(1, rect.width - padX * 2);
  final double maxHeight = math.max(1, rect.height - padY * 2);
  final double lineHeight = isLongParagraph ? 1.38 : 1.24;
  final double maxFont =
      outlined
          ? math.max(30, math.min(rect.height / 2, rect.width / 3))
          : (rect.height > 65 && rect.width > 400 && !isLongParagraph)
          ? 46
          : 28;
  final double resolvedFontSize =
      fontSize ??
      fitTranslationFontSize(
        translation,
        maxWidth,
        maxHeight,
        textDirection,
        fontWeight: outlined ? FontWeight.w600 : FontWeight.w500,
        minFont: outlined ? 1 : 8,
        maxFont: maxFont,
        lineHeight: lineHeight,
      );
  final int maxLines = math.max(
    1,
    (maxHeight / (resolvedFontSize * lineHeight)).floor(),
  );
  final TextPainter painter = TextPainter(
    text: TextSpan(
      text: translation,
      style: TextStyle(
        color: const Color(0xFF0D0D0D),
        fontSize: resolvedFontSize,
        height: lineHeight,
        fontWeight: outlined ? FontWeight.w600 : FontWeight.w500,
        shadows:
            outlined
                ? [
                  Shadow(
                    color: Colors.white,
                    blurRadius: resolvedFontSize * 0.15,
                  ),
                ]
                : null,
      ),
    ),
    textAlign: isLongParagraph ? TextAlign.left : TextAlign.center,
    textDirection: textDirection,
    maxLines: outlined ? null : maxLines,
    ellipsis: outlined ? null : '…',
  )..layout(maxWidth: maxWidth);
  canvas.save();
  canvas.clipRect(rect);
  painter.paint(
    canvas,
    Offset(rect.left + padX, rect.center.dy - painter.height / 2),
  );
  canvas.restore();
  painter.dispose();
}

/// The largest font size whose laid-out wrapped text still fits the box, found
/// with a binary search over [TextPainter] layouts.
double fitTranslationFontSize(
  String text,
  double maxWidth,
  double maxHeight,
  TextDirection textDirection, {
  double minFont = 8,
  double maxFont = 30,
  double lineHeight = 1.24,
  FontWeight fontWeight = FontWeight.w500,
}) {
  double low = minFont;
  double high = maxFont;
  double best = minFont;
  while (low <= high) {
    final double mid = (low + high) / 2;
    final TextPainter probe = TextPainter(
      text: TextSpan(
        text: text,
        style: TextStyle(
          fontSize: mid,
          height: lineHeight,
          fontWeight: fontWeight,
        ),
      ),
      textAlign: TextAlign.center,
      textDirection: textDirection,
    )..layout(maxWidth: maxWidth);
    final fits = probe.height <= maxHeight;
    probe.dispose();
    if (fits) {
      best = mid;
      low = mid + 0.5;
    } else {
      high = mid - 0.5;
    }
  }
  return best;
}

class ImageTranslationException implements Exception {
  final String code;

  const ImageTranslationException(this.code);
}
