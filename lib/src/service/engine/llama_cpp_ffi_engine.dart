import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:lib_llama_cpp/lib_llama_cpp.dart';
import 'package:lib_llama_cpp_platform_interface/lib_llama_cpp_platform_interface.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

import 'context_translation_contract.dart';
import 'engine_contract.dart';
import 'gguf_model_store.dart';
import 'local_translation_prompt.dart';
import 'model_catalog.dart';

/// Reads physical device RAM in bytes from `/proc/meminfo` on Android/Linux.
/// Returns `null` when unavailable (e.g. non-proc platforms).
Future<int?> readSystemMemoryBytes({
  String procMemInfoPath = '/proc/meminfo',
}) async {
  if (!Platform.isAndroid && !Platform.isLinux) {
    return null;
  }
  try {
    final File file = File(procMemInfoPath);
    if (!await file.exists()) {
      return null;
    }
    final String content = await file.readAsString();
    final RegExpMatch? match = RegExp(
      r'^MemTotal:\s*(\d+)\s*kB',
      multiLine: true,
    ).firstMatch(content);
    if (match == null) {
      return null;
    }
    final int? kb = int.tryParse(match.group(1)!);
    return kb == null ? null : kb * 1024;
  } on Object {
    return null;
  }
}

/// Checks whether a GGUF [model] is safe to load on the current device.
/// Allows a small OS-reported tolerance (e.g. an "8 GB" phone often reports
/// ~7.2 GiB in `/proc/meminfo`).
String? evaluateModelMemoryGuard(
  ModelDescriptor model, {
  required int? deviceRamBytes,
  required bool isMobile,
}) {
  final int? requiredBytes = model.recommendedDeviceRamBytes;
  if (!isMobile || requiredBytes == null || deviceRamBytes == null) {
    return null;
  }
  // Allow 15% tolerance because kernel-reported MemTotal excludes reserved
  // modem/framebuffer memory (e.g. an 8 GB phone reports ~7.2-7.5 GiB).
  final int thresholdBytes = (requiredBytes * 0.85).round();
  if (deviceRamBytes >= thresholdBytes) {
    return null;
  }
  final String actualGb = (deviceRamBytes / (1024 * 1024 * 1024))
      .toStringAsFixed(1);
  final String requiredGb = (requiredBytes / (1024 * 1024 * 1024))
      .toStringAsFixed(0);
  return '${model.displayName} recommends at least $requiredGb GB RAM '
      '(detected $actualGb GB). Running it on this device may cause an OOM '
      'crash; switch to Qwen3.5 0.8B, an API engine, or LAN compute sharing.';
}

/// The app-owned seam around the federated llama.cpp package.
///
/// Keeping this small makes the engine testable without loading a multi-GB
/// native model and gives every supported Flutter target the same request and
/// response contract.
abstract interface class LlamaCppRuntime {
  bool get isAvailable;

  Future<bool> ensureAvailable();

  Future<String> generate({
    required String modelPath,
    required String instruction,
    required String prompt,
    required int maxOutputTokens,
    String? mmprojPath,
    String? imagePath,
    String? modelId,
    bool enableThinking = false,
  });
}

enum LlamaAccelerator { metal, cuda, vulkan, cpu }

/// Metal on Apple. Elsewhere prefers native CUDA when advertised (unless
/// [preferredBackend] explicitly requests Vulkan), falling back to Vulkan and
/// then CPU. `nnapi` is never selected because it is not a llama.cpp backend.
LlamaAccelerator selectLlamaAccelerator({
  required String operatingSystem,
  required Set<LlamaCppLibraryCapability> capabilities,
  String? preferredBackend,
}) {
  if (operatingSystem == 'macos' || operatingSystem == 'ios') {
    return LlamaAccelerator.metal;
  }
  final String backend = (preferredBackend ?? kGpuBackend).trim().toLowerCase();
  final bool hasCuda = capabilities.contains(LlamaCppLibraryCapability.cuda);
  final bool hasVulkan = capabilities.contains(
    LlamaCppLibraryCapability.vulkan,
  );
  if (backend == 'vulkan') {
    if (hasVulkan) {
      return LlamaAccelerator.vulkan;
    }
    return hasCuda ? LlamaAccelerator.cuda : LlamaAccelerator.cpu;
  }
  if (hasCuda) {
    return LlamaAccelerator.cuda;
  }
  return hasVulkan ? LlamaAccelerator.vulkan : LlamaAccelerator.cpu;
}

/// Direct in-process llama.cpp runtime supplied by [lib_llama_cpp].
///
/// Offloads layers per [selectLlamaAccelerator] and retries once on the CPU
/// (`gpuLayerCount: 0`) if accelerated initialization or execution fails.
class LibLlamaCppRuntime implements LlamaCppRuntime {
  LibLlamaCppRuntime({
    LibLlamaCppPlatform? platform,
    Future<String> Function({
      required LlamaModelConfig config,
      required Object input,
      required String instruction,
      required int maxOutputTokens,
    })?
    runnerOverride,
    String? operatingSystem,
  }) : _platform = platform,
       _runnerOverride = runnerOverride,
       _operatingSystem = operatingSystem ?? Platform.operatingSystem;

  final LibLlamaCppPlatform? _platform;
  final String _operatingSystem;
  final Future<String> Function({
    required LlamaModelConfig config,
    required Object input,
    required String instruction,
    required int maxOutputTokens,
  })?
  _runnerOverride;
  bool _available = false;
  Set<LlamaCppLibraryCapability> _capabilities =
      const <LlamaCppLibraryCapability>{};
  ResidentLlamaEngine? _residentEngine;
  String? _loadedKey;
  Timer? _idleTimer;

  static Duration get _idleTimeout =>
      (Platform.isAndroid || Platform.isIOS)
          ? const Duration(seconds: 90)
          : const Duration(minutes: 5);

  Future<void> dispose() async {
    _idleTimer?.cancel();
    _idleTimer = null;
    final ResidentLlamaEngine? engine = _residentEngine;
    _residentEngine = null;
    _loadedKey = null;
    if (engine != null && !engine.isClosed) {
      try {
        await engine
            .transform(
              Stream<LlamaCommand>.value(const LlamaDisposeCommand()),
            )
            .drain<void>();
      } on Object {
        // Best-effort unload before closing the resident isolate.
      }
      await engine.close();
    }
  }

  void _scheduleIdleClose() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleTimeout, () {
      unawaited(dispose());
    });
  }

  @override
  bool get isAvailable => _available;

  bool get _supportsGpuOffload =>
      selectLlamaAccelerator(
        operatingSystem: _operatingSystem,
        capabilities: _capabilities,
      ) !=
      LlamaAccelerator.cpu;

  static int get defaultContextSize =>
      (Platform.isAndroid || Platform.isIOS) ? 4096 : 8192;

  @override
  Future<bool> ensureAvailable() async {
    if (!kEnableBundledAi) {
      _capabilities = const <LlamaCppLibraryCapability>{};
      _available = false;
      return false;
    }
    try {
      final LlamaCppLibraryDescriptor descriptor =
          await (_platform ?? LibLlamaCppPlatform.instance).resolveLibrary();
      final bool hasLoadableDescriptor =
          (descriptor.path?.isNotEmpty ?? false) ||
          (descriptor.lookupName?.isNotEmpty ?? false) ||
          descriptor.resolution == LlamaCppLibraryResolution.process;
      _capabilities = descriptor.capabilities;
      _available =
          hasLoadableDescriptor &&
          descriptor.capabilities.contains(LlamaCppLibraryCapability.cpu);
    } on Object {
      _capabilities = const <LlamaCppLibraryCapability>{};
      _available = false;
    }
    return _available;
  }

  @override
  Future<String> generate({
    required String modelPath,
    required String instruction,
    required String prompt,
    required int maxOutputTokens,
    String? mmprojPath,
    String? imagePath,
    String? modelId,
    bool enableThinking = false,
  }) async {
    final bool hasMedia = imagePath != null && mmprojPath != null;
    final Object input =
        hasMedia
            ? <LlamaChatMessage>[
              LlamaChatMessage(
                role: 'user',
                content: <LlamaContentPart>[
                  LlamaTextPart(prompt),
                  LlamaImageFilePart(path: imagePath),
                ],
              ),
            ]
            : prompt;

    Future<String> runWithOffload({required bool useGpu}) async {
      final Stopwatch sw = Stopwatch()..start();
      final int gpuLayers = useGpu ? 99 : 0;
      final bool isMobile = Platform.isAndroid || Platform.isIOS;
      log.info(
        '[llama.cpp] generate start: model=${modelPath.split(Platform.pathSeparator).last} '
        'ctx=$defaultContextSize gpuLayers=$gpuLayers maxTokens=$maxOutputTokens '
        'mmproj=${mmprojPath != null} promptChars=${prompt.length} thinking=$enableThinking',
      );
      final LlamaModelConfig config = LlamaModelConfig(
        modelPath: modelPath,
        contextSize: defaultContextSize,
        gpuLayerCount: gpuLayers,
        batchSize: isMobile ? 512 : 2048,
        microBatchSize: isMobile ? 256 : 512,
        flashAttention: 1,
        cacheTypeK: 8,
        cacheTypeV: 8,
        mmprojPath: mmprojPath,
        mmprojUseGpu: useGpu && mmprojPath != null,
      );
      if (_runnerOverride != null) {
        final String out = await _runnerOverride(
          config: config,
          input: input,
          instruction: instruction,
          maxOutputTokens: maxOutputTokens,
        );
        log.info(
          '[llama.cpp] generate done (override): gpuLayers=$gpuLayers '
          'outChars=${out.length} elapsed=${sw.elapsedMilliseconds}ms',
        );
        return out;
      }

      final String resolvedModelId = (modelId ?? modelPath).toLowerCase();
      final bool isHyMt =
          resolvedModelId.contains('hy-mt') ||
          resolvedModelId.contains('hunyuan');
      final bool isQwen = resolvedModelId.contains('qwen');
      final double temperature = isHyMt ? 0.1 : 0.2;
      final List<String> stopTokens =
          isHyMt
              ? const <String>['<｜hy_place▁holder▁no▁2｜>']
              : isQwen
              ? const <String>['<|im_end|>']
              : const <String>[];

      final String engineKey =
          '$modelPath|${mmprojPath ?? ''}|$gpuLayers|$defaultContextSize';
      _idleTimer?.cancel();
      _idleTimer = null;

      final bool needsLoad =
          _residentEngine == null ||
          _residentEngine!.isClosed ||
          _loadedKey != engineKey;
      if (needsLoad) {
        await dispose();
        _residentEngine = ResidentLlamaEngine();
      }
      final ResidentLlamaEngine engine = _residentEngine!;

      final List<LlamaCommand> commands = <LlamaCommand>[
        if (needsLoad)
          LlamaLoadModelCommand(
            modelPath: config.modelPath,
            contextSize: config.contextSize,
            gpuLayerCount: config.gpuLayerCount,
            batchSize: config.batchSize,
            microBatchSize: config.microBatchSize,
            flashAttention: config.flashAttention,
            cacheTypeK: config.cacheTypeK,
            cacheTypeV: config.cacheTypeV,
            mmprojPath: config.mmprojPath,
            mmprojUseGpu: config.mmprojUseGpu,
          ),
      ];

      final String? rawPrompt =
          hasMedia
              ? null
              : buildRawModelChatPrompt(
                modelId: modelId ?? modelPath,
                instruction: instruction,
                prompt: prompt,
                enableThinking: enableThinking,
              );
      if (rawPrompt != null) {
        commands.add(
          LlamaGenerateCommand(
            prompt: rawPrompt,
            maxTokens: maxOutputTokens,
            temperature: temperature,
            topP: 0.9,
            stop: stopTokens,
          ),
        );
      } else {
        commands.add(
          LlamaGenerateMessagesCommand(
            messages: <LlamaMessage>[
              if (instruction.isNotEmpty)
                LlamaMessage(role: 'system', content: instruction),
              LlamaMessage(
                role: 'user',
                content:
                    hasMedia
                        ? <LlamaContentPart>[
                          LlamaTextPart(prompt),
                          LlamaImageFilePart(path: imagePath),
                        ]
                        : prompt,
              ),
            ],
            maxTokens: maxOutputTokens,
            temperature: temperature,
            topP: 0.9,
            stop: stopTokens,
          ),
        );
      }

      final StringBuffer output = StringBuffer();
      try {
        await for (final LlamaResponse response in engine.transform(
          Stream<LlamaCommand>.fromIterable(commands),
        )) {
          switch (response) {
            case LlamaTokenResponse(:final text):
              output.write(text);
            case LlamaErrorResponse(:final message):
              throw StateError(message);
            case LlamaDoneResponse() ||
                LlamaReadyResponse() ||
                LlamaStateChangedResponse() ||
                LlamaToolCallResponse():
              break;
          }
        }
        _loadedKey = engineKey;
      } on Object {
        await dispose();
        rethrow;
      }
      _scheduleIdleClose();

      final String out = output
          .toString()
          .replaceAll('<｜hy_place▁holder▁no▁2｜>', '')
          .replaceAll('<|im_end|>', '')
          .trim();
      log.info(
        '[llama.cpp] generate done (resident=${!needsLoad}): gpuLayers=$gpuLayers '
        'outChars=${out.length} elapsed=${sw.elapsedMilliseconds}ms',
      );
      return out;
    }

    if (!_supportsGpuOffload) {
      return runWithOffload(useGpu: false);
    }
    try {
      return await runWithOffload(useGpu: true);
    } on Object catch (error, stackTrace) {
      log.warning('llama.cpp GPU offload failed, falling back to CPU: $error');
      log.error('llama.cpp GPU offload error details', error, stackTrace);
      return runWithOffload(useGpu: false);
    }
  }
}

/// Unified local GGUF translation for Android, iOS, macOS, Windows and Linux.
///
/// The old implementation looked for app-specific `jh_llama_bridge_*`
/// symbols. No target actually shipped that bridge, so a downloaded model
/// could never become runnable. This adapter now uses the same in-process
/// llama.cpp ABI on every supported target and performs an async native
/// readiness probe before the capability matrix is evaluated.
class LlamaCppFfiTranslationEngine
    implements TranslationEngine, ContextTranslationEngine, EngineReadiness {
  LlamaCppFfiTranslationEngine({
    ImageTranslationSetting? setting,
    GgufModelStore? store,
    LlamaCppRuntime? runtime,
    Future<int?> Function()? deviceRamBytesProvider,
    bool? isMobileOverride,
  }) : _setting = setting ?? imageTranslationSetting,
       _store = store ?? GgufModelStore.instance,
       _runtime = runtime ?? LibLlamaCppRuntime(),
       _deviceRamBytesProvider =
           deviceRamBytesProvider ?? readSystemMemoryBytes,
       _isMobileOverride = isMobileOverride;

  final ImageTranslationSetting _setting;
  final GgufModelStore _store;
  final LlamaCppRuntime _runtime;
  final Future<int?> Function() _deviceRamBytesProvider;
  final bool? _isMobileOverride;

  // A local model load is expensive. Serializing requests also prevents OCR,
  // context translation and gallery translation from loading duplicate GGUF
  // sessions at the same time and recreating the previous memory-pressure
  // failure mode.
  static Future<void> _inferenceTail = Future<void>.value();

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'llama-ffi-translation',
    kind: EngineKind.translation,
    displayName: 'Local GGUF · llama.cpp (all platforms)',
    platforms: <EnginePlatform>{
      EnginePlatform.android,
      EnginePlatform.ios,
      EnginePlatform.linux,
      EnginePlatform.macos,
      EnginePlatform.windows,
    },
  );

  @override
  bool get isReady =>
      _runtime.isAvailable &&
      _store.isInstalledSync(_setting.localModelId.value);

  bool get hasRuntimeAvailable => _runtime.isAvailable;

  bool isModelReady(String modelId) =>
      _runtime.isAvailable &&
      modelId.isNotEmpty &&
      _store.isInstalledSync(modelId);

  @override
  Future<bool> ensureReady() async {
    final String modelId = _setting.localModelId.value;
    if (_store.catalog.find(modelId) == null ||
        !_store.isInstalledSync(modelId)) {
      return false;
    }
    return _runtime.ensureAvailable();
  }

  @override
  EngineTask<TranslationResult> translate(
    TranslationEngineRequest request,
  ) => EngineTask<TranslationResult>.start(
    operation: (EngineTaskContext context) async {
      final String? requestedModelId =
          (request.configuration['model'] as String?)?.trim();
      final String modelId =
          requestedModelId != null && requestedModelId.isNotEmpty
              ? requestedModelId
              : _setting.localModelId.value;
      final ModelDescriptor model = _model(modelId);
      try {
        await _assertDeviceMemoryAllows(model);
        if (!await _runtime.ensureAvailable()) {
          throw const EngineException(
            code: 'runtime_unavailable',
            message:
                'The bundled llama.cpp native runtime is not available on this target.',
            engineId: 'llama-ffi-translation',
          );
        }
        context.report(EngineTaskStage.loading, 0.05);
        await _store.validateInstalled(modelId);
        context.cancellation.throwIfCancelled();
        final LocalTranslationPrompt prompt = buildLocalTranslationPrompt(
          request.blocks,
          request.targetLanguage,
          mergeTextBlocks: request.mergeTextBlocks,
          containers: request.containers,
          modelId: modelId,
          wrapChatTemplate: false,
        );
        final String raw = await _runExclusive<String>(() async {
          context.cancellation.throwIfCancelled();
          return _runtime.generate(
            modelPath: _store.artifactPath(modelId, model.artifacts.first.id),
            mmprojPath:
                model.imageProjectorArtifactId == null
                    ? null
                    : _store.artifactPath(
                      modelId,
                      model.imageProjectorArtifactId!,
                    ),
            instruction: prompt.instruction,
            prompt: prompt.prompt,
            maxOutputTokens: _maxOutputTokens(prompt.sourceLines.length),
            imagePath:
                model.supportsImages && model.imageProjectorArtifactId != null
                    ? request.imagePath
                    : null,
            modelId: modelId,
            enableThinking: request.configuration['thinking'] == true,
          );
        });
        context.cancellation.throwIfCancelled();
        final List<RecognizedTextGroup> groups = translationTextGroups(
          request.blocks,
          merge: request.mergeTextBlocks,
          containers: request.containers,
        );
        final List<String> groupTranslations = parseNumberedTranslations(
          stripLocalReasoning(raw),
          groups.length,
          legacyCount: prompt.sourceLines.length,
        );
        final List<String> lines = expandGroupTranslationsToLines(
          blocks: request.blocks,
          groups: groups,
          groupTranslations: groupTranslations,
        );
        if (lines.every((String line) => line.trim().isEmpty)) {
          throw const FormatException(
            'The local llama.cpp runtime returned no translation.',
          );
        }
        context.report(EngineTaskStage.finalizing, 0.98);
        return TranslationResult(
          translatedText: lines.join('\n'),
          lines: lines,
          groupTranslations: groupTranslations,
        );
      } on EngineException {
        rethrow;
      } on Object catch (error, stackTrace) {
        if (context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        log.error('llama-ffi-translation failed', error, stackTrace);
        throw EngineException(
          code: 'native_inference_failed',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      }
    },
  );

  @override
  EngineTask<ContextTranslationResult> translateContext(
    ContextTranslationEngineRequest request,
  ) => EngineTask<ContextTranslationResult>.start(
    operation: (EngineTaskContext context) async {
      final String? requestedModelId =
          (request.configuration['model'] as String?)?.trim();
      final String modelId =
          requestedModelId != null && requestedModelId.isNotEmpty
              ? requestedModelId
              : _setting.localModelId.value;
      final ModelDescriptor model = _model(modelId);
      try {
        await _assertDeviceMemoryAllows(model);
        if (!await _runtime.ensureAvailable()) {
          throw const EngineException(
            code: 'runtime_unavailable',
            message:
                'The bundled llama.cpp native runtime is not available on this target.',
            engineId: 'llama-ffi-translation',
          );
        }
        context.report(EngineTaskStage.loading, 0.05);
        await _store.validateInstalled(modelId);
        context.cancellation.throwIfCancelled();
        final LocalContextTranslationPrompt prompt =
            buildLocalContextTranslationPrompt(request);
        final String raw = await _runExclusive<String>(() async {
          context.cancellation.throwIfCancelled();
          return _runtime.generate(
            modelPath: _store.artifactPath(modelId, model.artifacts.first.id),
            instruction: prompt.instruction,
            prompt: prompt.prompt,
            maxOutputTokens: 2048,
            modelId: modelId,
            enableThinking: request.configuration['thinking'] == true,
          );
        });
        context.cancellation.throwIfCancelled();
        context.report(EngineTaskStage.finalizing, 0.98);
        return parseLocalContextTranslationResponse(stripLocalReasoning(raw));
      } on EngineException {
        rethrow;
      } on Object catch (error, stackTrace) {
        if (context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        log.error('llama-ffi-translation failed', error, stackTrace);
        throw EngineException(
          code: 'native_inference_failed',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      }
    },
  );

  ModelDescriptor _model(String modelId) =>
      _store.catalog.find(modelId) ??
      (throw const EngineException(
        code: 'model_not_found',
        message: 'The selected GGUF is not in the verified catalog.',
        engineId: 'llama-ffi-translation',
      ));

  Future<void> _assertDeviceMemoryAllows(ModelDescriptor model) async {
    final bool isMobile =
        _isMobileOverride ?? (Platform.isAndroid || Platform.isIOS);
    if (!isMobile || model.recommendedDeviceRamBytes == null) {
      return;
    }
    final int? ramBytes = await _deviceRamBytesProvider();
    final String? warning = evaluateModelMemoryGuard(
      model,
      deviceRamBytes: ramBytes,
      isMobile: isMobile,
    );
    if (warning != null) {
      throw EngineException(
        code: 'insufficient_device_memory',
        message: warning,
        engineId: descriptor.id,
      );
    }
  }

  static int _maxOutputTokens(int lineCount) =>
      math.min(2048, math.max(128, lineCount * 96));

  static Future<T> _runExclusive<T>(Future<T> Function() operation) {
    final Future<void> previous = _inferenceTail;
    final Completer<void> release = Completer<void>();
    _inferenceTail = release.future;
    return previous.then((_) => operation()).whenComplete(() {
      if (!release.isCompleted) {
        release.complete();
      }
    });
  }
}
