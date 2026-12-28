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
import 'engine/llama_cpp_ffi_engine.dart';
import 'engine/llama_server_translation_engine.dart';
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
  final OcrEngine? Function(String id)? _engineByIdResolver;
  final Directory Function()? _tempDirResolver;

  LanOcrComputeExecutor({
    required this.executorIdentity,
    required this.artifactStore,
    OcrEngine Function()? engineResolver,
    OcrEngine? Function(String id)? engineByIdResolver,
    Directory Function()? tempDirResolver,
  }) : _engineResolver = engineResolver ?? (() => engineRegistry.selectedOcr),
       _engineByIdResolver = engineByIdResolver,
       _tempDirResolver = tempDirResolver;

  OcrEngine? _findEngineById(String id) {
    if (_engineByIdResolver != null) {
      return _engineByIdResolver(id);
    }
    return engineRegistry.findOcr(id);
  }

  OcrEngine _resolveEngineForConfiguration(
    Map<String, dynamic>? configuration,
  ) {
    if (configuration != null) {
      final String? engineId = (configuration['engineId'] as String?)?.trim();
      if (engineId != null && engineId.isNotEmpty) {
        final OcrEngine? match = _findEngineById(engineId);
        if (match != null && match.isReady) {
          return match;
        }
      }
      final String? ocrEngineName =
          (configuration['ocrEngine'] as String?)?.trim();
      if (ocrEngineName != null && ocrEngineName.isNotEmpty) {
        final String? mappedId = switch (ocrEngineName) {
          'appleLiveText' => 'apple-live-text-ocr',
          'onnx' => 'onnx-ocr',
          'mangaOcr' => 'manga-ocr',
          _ => null,
        };
        if (mappedId != null) {
          final OcrEngine? match = _findEngineById(mappedId);
          if (match != null && match.isReady) {
            return match;
          }
        }
      }
    }
    return _engineResolver();
  }

  OcrEngine? _readyDescriptorEngine() {
    final OcrEngine primary = _engineResolver();
    if (primary.isReady) {
      return primary;
    }
    for (final String id in const <String>[
      'onnx-ocr',
      'apple-live-text-ocr',
      'manga-ocr',
    ]) {
      final OcrEngine? candidate = _findEngineById(id);
      if (candidate != null && candidate.isReady) {
        return candidate;
      }
    }
    return null;
  }

  @override
  String? get expectedPromptHash => null;

  @override
  LanComputeCapabilityDescriptor get descriptor {
    final OcrEngine? engine = _readyDescriptorEngine();
    if (engine == null) {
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
          final Stopwatch sw = Stopwatch()..start();
          final Map<String, dynamic>? reqConfig = request.configuration;
          final OcrEngine engine = _resolveEngineForConfiguration(reqConfig);
          final String language =
              (reqConfig?['language'] as String?)?.trim().isNotEmpty == true
                  ? (reqConfig!['language'] as String).trim()
                  : imageTranslationSetting.appleLiveTextLanguage.value;
          final String? onnxModelId =
              (reqConfig?['onnxModelId'] as String?)?.trim();
          log.info(
            'LAN host OCR start: task=${request.taskId} engine=${engine.descriptor.id} '
            'requestedEngine=${reqConfig?['engineId'] ?? reqConfig?['ocrEngine'] ?? 'default'} '
            'model=${onnxModelId ?? 'default'} lang=$language bytes=${inputBytes.length}',
          );
          final EngineTask<OcrResult> task = engine.recognize(
            OcrEngineRequest(
              imagePath: tempFile.path,
              configuration: <String, dynamic>{
                'language': language,
                if (onnxModelId != null && onnxModelId.isNotEmpty)
                  'onnxModelId': onnxModelId,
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
            log.info(
              'LAN host OCR done: task=${request.taskId} engine=${engine.descriptor.id} '
              'blocks=${ocr.blocks.length} size=${ocr.imageWidth}x${ocr.imageHeight} '
              'elapsed=${sw.elapsedMilliseconds}ms',
            );
          } on EngineException catch (error, stackTrace) {
            if (error.code == 'no_text') {
              ocr = const OcrResult(blocks: <RecognizedTextBlock>[]);
              log.info(
                'LAN host OCR done (no_text): task=${request.taskId} engine=${engine.descriptor.id} '
                'elapsed=${sw.elapsedMilliseconds}ms',
              );
            } else {
              log.error(
                'LAN host OCR compute failed: task=${request.taskId} engine=${engine.descriptor.id} '
                'elapsed=${sw.elapsedMilliseconds}ms',
                error,
                stackTrace,
              );
              rethrow;
            }
          } on Object catch (error, stackTrace) {
            log.error(
              'LAN host OCR compute failed: task=${request.taskId} engine=${engine.descriptor.id} '
              'elapsed=${sw.elapsedMilliseconds}ms',
              error,
              stackTrace,
            );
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

class LanTranslationComputeExecutor implements LanComputePreparable {
  final LanComputeExecutorIdentity executorIdentity;
  final LanComputeArtifactStore artifactStore;
  final TranslationEngine Function() _engineResolver;
  final TranslationEngine? Function(String id)? _engineByIdResolver;
  final bool _hasCustomEngineResolver;

  LanTranslationComputeExecutor({
    required this.executorIdentity,
    required this.artifactStore,
    TranslationEngine Function()? engineResolver,
    TranslationEngine? Function(String id)? engineByIdResolver,
  }) : _hasCustomEngineResolver = engineResolver != null,
       _engineResolver =
           engineResolver ?? (() => engineRegistry.selectedTranslation),
       _engineByIdResolver = engineByIdResolver;

  TranslationEngine? _findEngineById(String id) {
    if (_engineByIdResolver != null) {
      return _engineByIdResolver(id);
    }
    if (_hasCustomEngineResolver) {
      final TranslationEngine primary = _engineResolver();
      return primary.descriptor.id == id ? primary : null;
    }
    return engineRegistry.findTranslation(id);
  }

  bool _isEngineReadyForConfiguration(
    TranslationEngine match,
    Map<String, dynamic> configuration,
  ) {
    final String? requestedModel =
        (configuration['model'] as String?)?.trim();
    if (match is LlamaServerTranslationEngine) {
      if (requestedModel != null && requestedModel.isNotEmpty) {
        return match.isModelReady(requestedModel);
      }
      return match.isReady;
    }
    if (match is LlamaCppFfiTranslationEngine) {
      if (requestedModel != null && requestedModel.isNotEmpty) {
        return match.isModelReady(requestedModel);
      }
      return match.isReady;
    }
    return match.isReady;
  }

  ({TranslationEngine engine, bool matchedClientRequest})
  _resolveEngineForConfiguration(Map<String, dynamic> configuration) {
    final String? engineId =
        (configuration['engineId'] as String?)?.trim();
    if (engineId != null && engineId.isNotEmpty) {
      final TranslationEngine? match = _findEngineById(engineId);
      if (match != null &&
          _isEngineReadyForConfiguration(match, configuration)) {
        return (engine: match, matchedClientRequest: true);
      }
    }
    final String? translatorEngineName =
        (configuration['translatorEngine'] as String?)?.trim();
    if (translatorEngineName != null && translatorEngineName.isNotEmpty) {
      if (translatorEngineName == 'localGguf') {
        for (final String candidateId in const <String>[
          'llama-server-translation',
          'llama-ffi-translation',
        ]) {
          final TranslationEngine? match = _findEngineById(candidateId);
          if (match != null &&
              _isEngineReadyForConfiguration(match, configuration)) {
            return (engine: match, matchedClientRequest: true);
          }
        }
      } else {
        final String? mappedId = switch (translatorEngineName) {
          'appleOnDevice' => 'apple-translation',
          'api' => 'api-translation',
          _ => null,
        };
        if (mappedId != null) {
          final TranslationEngine? match = _findEngineById(mappedId);
          if (match != null &&
              _isEngineReadyForConfiguration(match, configuration)) {
            return (engine: match, matchedClientRequest: true);
          }
        }
      }
    }
    return (engine: _engineResolver(), matchedClientRequest: false);
  }

  TranslationEngine? _readyDescriptorEngine() {
    final TranslationEngine primary = _engineResolver();
    if (primary.isReady) {
      return primary;
    }
    for (final String id in const <String>[
      'llama-server-translation',
      'llama-ffi-translation',
      'apple-translation',
      'api-translation',
    ]) {
      final TranslationEngine? candidate = _findEngineById(id);
      if (candidate != null && candidate.isReady) {
        return candidate;
      }
    }
    return null;
  }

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

  /// Loads the native runtime of a local model. Until then the engine reports
  /// not ready even though its model is installed.
  @override
  Future<bool> prepare() => _engineResolver().ensureReady();

  @override
  String? get expectedPromptHash => null;

  @override
  LanComputeCapabilityDescriptor get descriptor {
    final TranslationEngine? engine = _readyDescriptorEngine();
    if (engine == null) {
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
        )
          // Never allow a remote peer to steer host HTTP endpoints or inject
          // credentials (SSRF / key-confusion defense).
          ..remove('endpoint')
          ..remove('apiKey');
        final Stopwatch sw = Stopwatch()..start();
        final resolved = _resolveEngineForConfiguration(configuration);
        final TranslationEngine engine = resolved.engine;
        final Map<String, dynamic> effectiveConfiguration =
            Map<String, dynamic>.from(configuration);
        if (!resolved.matchedClientRequest) {
          effectiveConfiguration
            ..remove('model')
            ..remove('provider');
        }
        log.info(
          'LAN host translation start: task=${request.taskId} engine=${engine.descriptor.id} '
          'requestedEngine=${configuration['engineId'] ?? configuration['translatorEngine'] ?? 'default'} '
          'matched=${resolved.matchedClientRequest} '
          'model=${effectiveConfiguration['model'] ?? 'default'} target=$targetLanguage '
          'source=${sourceLanguage ?? 'auto'} blocks=${blocks.length} bytes=${inputBytes.length}',
        );
        final bool hasExplicitModelConfig =
            resolved.matchedClientRequest &&
            effectiveConfiguration['model'] is String &&
            (effectiveConfiguration['model'] as String).trim().isNotEmpty;
        if (!hasExplicitModelConfig) {
          await engine.ensureReady();
        }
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
            configuration: effectiveConfiguration,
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
          log.info(
            'LAN host translation done: task=${request.taskId} engine=${engine.descriptor.id} '
            'lines=${translation.lines.length} groups=${translation.groupTranslations.length} '
            'elapsed=${sw.elapsedMilliseconds}ms',
          );
        } on Object catch (error, stackTrace) {
          log.error(
            'LAN host translation compute failed: task=${request.taskId} '
            'engine=${engine.descriptor.id} elapsed=${sw.elapsedMilliseconds}ms',
            error,
            stackTrace,
          );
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
