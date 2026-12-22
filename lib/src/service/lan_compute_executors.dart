import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:path/path.dart' as path;

import 'engine/engine_contract.dart';
import 'engine/engine_registry.dart';
import 'lan_compute_protocol.dart';
import 'lan_compute_runtime.dart';
import 'lan_compute_scheduler.dart';
import 'log.dart';
import 'path_service.dart';

/// Bounded in-memory LRU store for compute input/output artifacts keyed by
/// their lowercase SHA-256 hex digest. Every insert verifies the hash.
class LanComputeArtifactStore {
  final int maxTotalBytes;
  final int maxEntries;
  final LinkedHashMap<String, _StoredArtifact> _entries =
      LinkedHashMap<String, _StoredArtifact>();
  int _totalBytes = 0;

  LanComputeArtifactStore({
    this.maxTotalBytes = LanComputeProtocol.maxArtifactBytes,
    this.maxEntries = 64,
  });

  int get totalBytes => _totalBytes;
  int get length => _entries.length;

  bool put({
    required LanComputeArtifactKind kind,
    required String expectedHash,
    required List<int> bytes,
  }) {
    if (bytes.isEmpty || bytes.length > maxTotalBytes) {
      return false;
    }
    final String actualHash = sha256.convert(bytes).toString();
    if (actualHash != expectedHash) {
      return false;
    }
    final _StoredArtifact? existing = _entries.remove(expectedHash);
    if (existing != null) {
      _totalBytes -= existing.bytes.length;
    }
    final Uint8List copy = Uint8List.fromList(bytes);
    _entries[expectedHash] = _StoredArtifact(kind: kind, bytes: copy);
    _totalBytes += copy.length;
    _evict();
    return true;
  }

  LanComputeDataRef putGenerated({
    required LanComputeArtifactKind kind,
    required List<int> bytes,
  }) {
    if (bytes.isEmpty || bytes.length > maxTotalBytes) {
      throw const EngineException(
        code: 'resourceExhausted',
        message: 'compute output artifact exceeds size limits',
        engineId: 'lan-compute-artifact-store',
      );
    }
    final String hash = sha256.convert(bytes).toString();
    put(kind: kind, expectedHash: hash, bytes: bytes);
    return LanComputeDataRef(kind: kind, hash: hash, sizeBytes: bytes.length);
  }

  Uint8List? get(String hash) {
    final _StoredArtifact? entry = _entries.remove(hash);
    if (entry == null) {
      return null;
    }
    _entries[hash] = entry;
    return entry.bytes;
  }

  bool contains(String hash) => _entries.containsKey(hash);

  void clear() {
    _entries.clear();
    _totalBytes = 0;
  }

  void _evict() {
    while ((_totalBytes > maxTotalBytes || _entries.length > maxEntries) &&
        _entries.isNotEmpty) {
      final String oldestKey = _entries.keys.first;
      final _StoredArtifact removed = _entries.remove(oldestKey)!;
      _totalBytes -= removed.bytes.length;
    }
  }
}

class _StoredArtifact {
  final LanComputeArtifactKind kind;
  final Uint8List bytes;

  const _StoredArtifact({required this.kind, required this.bytes});
}

class LanOcrComputeExecutor implements LanComputeExecutor {
  final LanComputeExecutorIdentity executorIdentity;
  final LanComputeArtifactStore artifactStore;
  final OcrEngine Function() _engineResolver;
  final Directory Function()? _tempDirResolver;

  LanOcrComputeExecutor({
    required this.executorIdentity,
    required this.artifactStore,
    OcrEngine Function()? engineResolver,
    Directory Function()? tempDirResolver,
  }) : _engineResolver = engineResolver ?? (() => engineRegistry.selectedOcr),
       _tempDirResolver = tempDirResolver;

  @override
  String? get expectedPromptHash => null;

  @override
  LanComputeCapabilityDescriptor get descriptor {
    final OcrEngine engine = _engineResolver();
    final bool ready = engine.isReady;
    if (!ready) {
      return LanComputeCapabilityDescriptor(
        ready: false,
        capability: LanComputeCapability.ocr,
        reason: LanComputeReadinessReason.notReady,
        executor: executorIdentity,
        schemaHash: LanComputeProtocol.schemaHash,
      );
    }
    final String modelHash = LanComputeProtocol.hashCanonical(<String, Object?>{
      'engineId': engine.descriptor.id,
      'modelId': engine.descriptor.modelId,
      'onnxModelId': imageTranslationSetting.onnxModelId.value,
    });
    final String configHash = LanComputeProtocol.hashCanonical(<String, Object?>{
      'ocrEngine': imageTranslationSetting.ocrEngine.value.name,
      'appleLanguage': imageTranslationSetting.appleLiveTextLanguage.value,
    });
    return LanComputeCapabilityDescriptor(
      ready: true,
      capability: LanComputeCapability.ocr,
      reason: LanComputeReadinessReason.ready,
      executor: executorIdentity,
      modelHash: modelHash,
      configHash: configHash,
      schemaHash: LanComputeProtocol.schemaHash,
    );
  }

  @override
  bool acceptsInput(LanComputeDataRef input) {
    if (input.kind != LanComputeArtifactKind.image) {
      return false;
    }
    final Uint8List? bytes = artifactStore.get(input.hash);
    if (bytes == null || bytes.length != input.sizeBytes) {
      return false;
    }
    return sha256.convert(bytes).toString() == input.hash;
  }

  @override
  LanComputeResourceEstimate resourceEstimateFor(
    LanComputeTaskRequest request,
  ) => LanComputeResourceEstimate(
    inputBytes: request.input.sizeBytes,
    outputBytes: 4 * 1024 * 1024,
    modelMemoryBytes: 128 * 1024 * 1024,
  );

  @override
  EngineTask<LanComputeDataRef> execute(LanComputeTaskRequest request) {
    return EngineTask<LanComputeDataRef>.start(
      id: request.taskId,
      operation: (EngineTaskContext context) async {
        final Uint8List? inputBytes = artifactStore.get(request.input.hash);
        if (inputBytes == null) {
          throw const EngineException(
            code: 'invalidRequest',
            message: 'OCR input artifact is missing',
            engineId: 'lan-ocr-compute',
          );
        }
        final Directory tempDir =
            _tempDirResolver?.call() ?? pathService.tempDir;
        await tempDir.create(recursive: true);
        final File tempFile = File(
          path.join(
            tempDir.path,
            'lan_ocr_${request.taskId.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_')}_${DateTime.now().microsecondsSinceEpoch}.img',
          ),
        );
        await tempFile.writeAsBytes(inputBytes, flush: true);
        context.cancellation.throwIfCancelled();
        try {
          final OcrEngine engine = _engineResolver();
          final EngineTask<OcrResult> task = engine.recognize(
            OcrEngineRequest(
              imagePath: tempFile.path,
              configuration: <String, dynamic>{
                'language': imageTranslationSetting.appleLiveTextLanguage.value,
              },
            ),
          );
          final StreamSubscription<String> cancelSub =
              context.cancellation.onCancel.listen(task.cancel);
          final StreamSubscription<EngineTaskProgress> progressSub = task.progress
              .listen((EngineTaskProgress p) {
                if (!context.cancellation.isCancelled &&
                    p.stage != EngineTaskStage.completed) {
                  context.report(p.stage, p.fraction, message: p.message);
                }
              });
          OcrResult ocr;
          try {
            ocr = await task.future;
          } on EngineException catch (error) {
            if (error.code == 'no_text') {
              ocr = const OcrResult(blocks: <RecognizedTextBlock>[]);
            } else {
              log.warning('LAN host OCR compute failed: $error');
              rethrow;
            }
          } on Object catch (error) {
            log.warning('LAN host OCR compute failed: $error');
            rethrow;
          } finally {
            await progressSub.cancel();
            await cancelSub.cancel();
          }
          context.cancellation.throwIfCancelled();
          int? width = ocr.imageWidth;
          int? height = ocr.imageHeight;
          if (width == null || height == null) {
            ui.ImmutableBuffer? buffer;
            ui.ImageDescriptor? imageDesc;
            try {
              buffer = await ui.ImmutableBuffer.fromUint8List(inputBytes);
              imageDesc = await ui.ImageDescriptor.encoded(buffer);
              width = imageDesc.width;
              height = imageDesc.height;
            } on Object {
              // Optional dimensions when running in non-Flutter test environments.
            } finally {
              imageDesc?.dispose();
              buffer?.dispose();
            }
          }
          final Map<String, dynamic> encoded = <String, dynamic>{
            'blocks': ocr.blocks.map((b) => b.toJson()).toList(),
            if (width != null) 'imageWidth': width,
            if (height != null) 'imageHeight': height,
          };
          final List<int> outBytes = utf8.encode(jsonEncode(encoded));
          return artifactStore.putGenerated(
            kind: LanComputeArtifactKind.regions,
            bytes: outBytes,
          );
        } finally {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        }
      },
    );
  }
}

class LanTranslationComputeExecutor implements LanComputeExecutor {
  final LanComputeExecutorIdentity executorIdentity;
  final LanComputeArtifactStore artifactStore;
  final TranslationEngine Function() _engineResolver;

  LanTranslationComputeExecutor({
    required this.executorIdentity,
    required this.artifactStore,
    TranslationEngine Function()? engineResolver,
  }) : _engineResolver =
           engineResolver ?? (() => engineRegistry.selectedTranslation);

  /// Normalizes display language names (e.g. from settings) into BCP-47
  /// tags required by Apple's Translation framework.
  static String appleLanguageCodeFor(String language) {
    switch (language) {
      case '简体中文':
      case 'zh-Hans':
        return 'zh-Hans';
      case '繁體中文':
      case 'zh-Hant':
        return 'zh-Hant';
      case 'English':
      case 'en':
        return 'en';
      case '日本語':
      case 'ja':
        return 'ja';
      case '한국어':
      case 'ko':
        return 'ko';
      case 'Português':
      case 'pt':
        return 'pt';
      case 'Русский':
      case 'ru':
        return 'ru';
      default:
        return 'zh-Hans';
    }
  }

  @override
  String? get expectedPromptHash => null;

  @override
  LanComputeCapabilityDescriptor get descriptor {
    final TranslationEngine engine = _engineResolver();
    if (!engine.isReady) {
      return LanComputeCapabilityDescriptor(
        ready: false,
        capability: LanComputeCapability.translation,
        reason: LanComputeReadinessReason.notReady,
        executor: executorIdentity,
        schemaHash: LanComputeProtocol.schemaHash,
      );
    }
    final String modelId =
        imageTranslationSetting.translatorEngine.value ==
                ImageTranslationEngine.localGguf
            ? imageTranslationSetting.localModelId.value
            : imageTranslationSetting.translatorModel.value;
    final String modelHash = LanComputeProtocol.hashCanonical(<String, Object?>{
      'engineId': engine.descriptor.id,
      'modelId': modelId,
    });
    final String configHash = LanComputeProtocol.hashCanonical(<String, Object?>{
      'translatorEngine': imageTranslationSetting.translatorEngine.value.name,
      'provider': imageTranslationSetting.translatorProvider.value.name,
      'targetLanguage': imageTranslationSetting.targetLanguage.value,
      'thinking': imageTranslationSetting.enableThinking.value,
    });
    return LanComputeCapabilityDescriptor(
      ready: true,
      capability: LanComputeCapability.translation,
      reason: LanComputeReadinessReason.ready,
      executor: executorIdentity,
      modelHash: modelHash,
      configHash: configHash,
      schemaHash: LanComputeProtocol.schemaHash,
    );
  }

  @override
  bool acceptsInput(LanComputeDataRef input) {
    if (input.kind != LanComputeArtifactKind.regions &&
        input.kind != LanComputeArtifactKind.text) {
      return false;
    }
    final Uint8List? bytes = artifactStore.get(input.hash);
    if (bytes == null || bytes.length != input.sizeBytes) {
      return false;
    }
    return sha256.convert(bytes).toString() == input.hash;
  }

  @override
  LanComputeResourceEstimate resourceEstimateFor(
    LanComputeTaskRequest request,
  ) => LanComputeResourceEstimate(
    inputBytes: request.input.sizeBytes,
    outputBytes: 4 * 1024 * 1024,
    modelMemoryBytes: 128 * 1024 * 1024,
  );

  @override
  EngineTask<LanComputeDataRef> execute(LanComputeTaskRequest request) {
    return EngineTask<LanComputeDataRef>.start(
      id: request.taskId,
      operation: (EngineTaskContext context) async {
        final Uint8List? inputBytes = artifactStore.get(request.input.hash);
        if (inputBytes == null) {
          throw const EngineException(
            code: 'invalidRequest',
            message: 'translation input artifact is missing',
            engineId: 'lan-translation-compute',
          );
        }
        final Map<String, dynamic> payload = Map<String, dynamic>.from(
          jsonDecode(utf8.decode(inputBytes)) as Map,
        );
        final List<RecognizedTextBlock> blocks =
            (payload['blocks'] as List? ?? const [])
                .whereType<Map>()
                .map(
                  (m) => RecognizedTextBlock.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .toList(growable: false);
        final List<RecognizedTextContainer> containers =
            (payload['containers'] as List? ?? const [])
                .whereType<Map>()
                .map(
                  (m) => RecognizedTextContainer.fromJson(
                    Map<String, dynamic>.from(m),
                  ),
                )
                .toList(growable: false);
        final String targetLanguage =
            payload['targetLanguage'] as String? ??
            imageTranslationSetting.targetLanguage.value;
        final String? sourceLanguage = payload['sourceLanguage'] as String?;
        final bool mergeTextBlocks =
            payload['mergeTextBlocks'] as bool? ?? true;
        final int promptVersion =
            (payload['promptVersion'] as num?)?.toInt() ?? 4;
        final Map<String, dynamic> configuration = Map<String, dynamic>.from(
          payload['configuration'] as Map? ?? const <String, dynamic>{},
        );
        final TranslationEngine engine = _engineResolver();
        await engine.ensureReady();
        context.cancellation.throwIfCancelled();
        final String effectiveTargetLanguage =
            engine.descriptor.id == 'apple-translation'
                ? appleLanguageCodeFor(targetLanguage)
                : targetLanguage;
        final EngineTask<TranslationResult> task = engine.translate(
          TranslationEngineRequest(
            blocks: blocks,
            targetLanguage: effectiveTargetLanguage,
            sourceLanguage: sourceLanguage,
            mergeTextBlocks: mergeTextBlocks,
            containers: containers,
            promptVersion: promptVersion,
            configuration: configuration,
          ),
        );
        final StreamSubscription<String> cancelSub =
            context.cancellation.onCancel.listen(task.cancel);
        final StreamSubscription<EngineTaskProgress> progressSub = task.progress
            .listen((EngineTaskProgress p) {
              if (!context.cancellation.isCancelled &&
                  p.stage != EngineTaskStage.completed) {
                context.report(p.stage, p.fraction, message: p.message);
              }
            });
        final TranslationResult translation;
        try {
          translation = await task.future;
        } on Object catch (error) {
          log.warning('LAN host translation compute failed: $error');
          rethrow;
        } finally {
          await progressSub.cancel();
          await cancelSub.cancel();
        }
        context.cancellation.throwIfCancelled();
        final List<int> outBytes = utf8.encode(
          jsonEncode(<String, dynamic>{
            'translatedText': translation.translatedText,
            'lines': translation.lines,
            'groupTranslations': translation.groupTranslations,
          }),
        );
        return artifactStore.putGenerated(
          kind: LanComputeArtifactKind.text,
          bytes: outBytes,
        );
      },
    );
  }
}
