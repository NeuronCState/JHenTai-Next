import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

import 'bundled_runtime_locator.dart';
import 'context_translation_contract.dart';
import 'engine_contract.dart';
import 'gguf_model_store.dart';
import 'llama_runtime_store.dart';
import 'local_translation_prompt.dart';
import 'model_catalog.dart';

/// Device names from `llama-server --list-devices` output.
List<String> parseLlamaDevices(String output) => RegExp(
  r'^\s+([A-Za-z]+\d*):\s',
  multiLine: true,
).allMatches(output).map((RegExpMatch m) => m.group(1)!).toList();

/// Recommended concurrent request slots for desktop `llama-server`.
int recommendedLlamaServerParallelSlots({int? processorCount}) {
  final int cores = processorCount ?? Platform.numberOfProcessors;
  return cores >= 8 ? 4 : 2;
}

/// Builds `llama-server` CLI launch arguments. When [optimized] is true,
/// enables GPU offload, Flash Attention, Q8_0 KV cache quantization, larger
/// prompt/micro batches, and continuous batching. Omits `-ngl 99` when
/// [deviceArguments] explicitly targets CPU (`--device none` or `-ngl 0`).
List<String> buildLlamaServerLaunchArguments({
  required String modelPath,
  required int port,
  String? mmprojPath,
  int? parallelSlots,
  bool optimized = true,
  List<String> deviceArguments = const <String>[],
}) {
  final int slots = (parallelSlots ?? recommendedLlamaServerParallelSlots())
      .clamp(1, 8);
  final bool isCpuOnly = _isCpuDeviceArgs(deviceArguments);
  final List<String> args = <String>[
    '-m',
    modelPath,
    '--host',
    '127.0.0.1',
    '--port',
    '$port',
  ];
  if (optimized) {
    if (!isCpuOnly) {
      args.addAll(const <String>['-ngl', '99']);
    }
    args.addAll(<String>[
      '-fa',
      'on',
      '-ctk',
      'q8_0',
      '-ctv',
      'q8_0',
      '-c',
      '${slots * 8192}',
      '-b',
      '2048',
      '-ub',
      '512',
      '--cont-batching',
    ]);
  }
  args.addAll(<String>['--parallel', '$slots']);
  if (mmprojPath != null) {
    args.addAll(<String>['--mmproj', mmprojPath]);
  }
  args.addAll(deviceArguments);
  return args;
}

bool _isCpuDeviceArgs(List<String> args) {
  for (int i = 0; i < args.length; i++) {
    if (args[i] == '--device' && i + 1 < args.length && args[i + 1] == 'none') {
      return true;
    }
    if (args[i] == '-ngl' && i + 1 < args.length && args[i + 1] == '0') {
      return true;
    }
  }
  return false;
}

/// Device arguments for the first attempt and the CPU retry. [devices] is null
/// when the build cannot list them. Apple keeps llama.cpp's Metal default;
/// elsewhere native GPU backends (CUDA / ROCm-HIP / SYCL) are preferred in
/// accordance with [preferredBackend], falling back to Vulkan and then CPU.
({List<String> primary, List<String>? cpuRetry}) llamaServerDeviceArguments({
  required String operatingSystem,
  required List<String>? devices,
  String? preferredBackend,
}) {
  if (devices == null) {
    return (primary: const <String>[], cpuRetry: const <String>['-ngl', '0']);
  }
  const List<String> cpu = <String>['--device', 'none'];
  if (operatingSystem == 'macos') {
    return (primary: const <String>[], cpuRetry: cpu);
  }
  final String backend = (preferredBackend ?? kGpuBackend).trim().toLowerCase();
  final List<String> cuda =
      devices.where((String d) => d.startsWith('CUDA')).toList();
  final List<String> rocm =
      devices
          .where((String d) => d.startsWith('ROCm') || d.startsWith('HIP'))
          .toList();
  final List<String> sycl =
      devices.where((String d) => d.startsWith('SYCL')).toList();
  final List<String> vulkan =
      devices.where((String d) => d.startsWith('Vulkan')).toList();

  final List<List<String>> order = switch (backend) {
    'cuda' => <List<String>>[cuda, rocm, sycl, vulkan],
    'rocm' || 'hip' => <List<String>>[rocm, cuda, sycl, vulkan],
    'openvino' || 'intel' || 'sycl' => <List<String>>[sycl, vulkan, cuda, rocm],
    'vulkan' => <List<String>>[vulkan, cuda, rocm, sycl],
    _ => <List<String>>[cuda, rocm, sycl, vulkan],
  };

  for (final List<String> candidate in order) {
    if (candidate.isNotEmpty) {
      return (primary: <String>['--device', candidate.join(',')], cpuRetry: cpu);
    }
  }
  return (primary: cpu, cpuRetry: null);
}

/// Runs [attempt] with the accelerated arguments and, unless the user
/// cancelled, once more with the CPU arguments.
Future<T> runLlamaServerWithCpuRetry<T>({
  required ({List<String> primary, List<String>? cpuRetry}) arguments,
  required Future<T> Function(List<String> deviceArguments) attempt,
  required bool Function() isCancelled,
}) async {
  try {
    return await attempt(arguments.primary);
  } catch (_) {
    final List<String>? cpu = arguments.cpuRetry;
    if (cpu == null || isCancelled()) {
      rethrow;
    }
    return attempt(cpu);
  }
}

class _ResidentLlamaServer {
  _ResidentLlamaServer({
    required this.key,
    required this.process,
    required this.port,
  }) {
    unawaited(
      process.exitCode.then<void>((int _) {
        exited = true;
      }),
    );
  }

  final String key;
  final Process process;
  final int port;
  int inFlight = 0;
  Timer? idleTimer;
  bool exited = false;
  bool stopping = false;

  Future<void> stop() async {
    if (stopping) {
      return;
    }
    stopping = true;
    idleTimer?.cancel();
    idleTimer = null;
    if (!exited) {
      process.kill();
      await Future.any<void>(<Future<void>>[
        process.exitCode.then<void>((int _) {}),
        Future<void>.delayed(const Duration(seconds: 2)),
      ]);
      if (!exited) {
        process.kill(ProcessSignal.sigkill);
      }
      exited = true;
    }
  }
}

/// Desktop-only adapter using a resident localhost `llama-server` process with
/// tuned GPU/KV-cache flags and continuous batching. Reuses the loaded model
/// across pages and concurrent LAN requests, and shuts down after [idleTimeout].
class LlamaServerTranslationEngine
    implements TranslationEngine, ContextTranslationEngine {
  LlamaServerTranslationEngine({
    ImageTranslationSetting? setting,
    GgufModelStore? store,
    LlamaRuntimeStore? runtimeStore,
    HttpClient? client,
    this.idleTimeout = const Duration(minutes: 5),
  }) : _setting = setting ?? imageTranslationSetting,
       _store = store ?? GgufModelStore.instance,
       _runtimeStore = runtimeStore ?? LlamaRuntimeStore.instance,
       _client = (client ?? HttpClient())..maxConnectionsPerHost = 8;

  final ImageTranslationSetting _setting;
  final GgufModelStore _store;
  final LlamaRuntimeStore _runtimeStore;
  final HttpClient _client;
  final Duration idleTimeout;

  _ResidentLlamaServer? _resident;
  Future<_ResidentLlamaServer>? _starting;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'llama-server-translation',
    kind: EngineKind.translation,
    displayName: 'Local GGUF · llama-server',
    platforms: <EnginePlatform>{
      EnginePlatform.linux,
      EnginePlatform.macos,
      EnginePlatform.windows,
    },
  );

  bool get hasExecutable => _isDesktop && _resolveExecutable() != null;

  bool isModelReady(String modelId) =>
      hasExecutable && modelId.isNotEmpty && _store.isInstalledSync(modelId);

  @override
  bool get isReady =>
      _isDesktop &&
      _resolveExecutable() != null &&
      _store.isInstalledSync(_setting.localModelId.value);

  Future<void> disposeResident() async {
    final _ResidentLlamaServer? current = _resident;
    _resident = null;
    if (current != null) {
      await current.stop();
    }
  }

  @override
  EngineTask<TranslationResult> translate(
    TranslationEngineRequest request,
  ) => EngineTask<TranslationResult>.start(
    operation: (EngineTaskContext context) async {
      if (!_isDesktop) {
        throw const EngineException(
          code: 'unsupported_platform',
          message: 'llama-server is only used on desktop platforms.',
          engineId: 'llama-server-translation',
        );
      }
      final String? executable = _resolveExecutable();
      if (executable == null) {
        throw const EngineException(
          code: 'runtime_unavailable',
          message:
              'Configure a verified llama-server executable before selecting a local GGUF.',
          engineId: 'llama-server-translation',
        );
      }
      final String? requestedModelId =
          (request.configuration['model'] as String?)?.trim();
      final String modelId =
          requestedModelId != null && requestedModelId.isNotEmpty
              ? requestedModelId
              : _setting.localModelId.value;
      final ModelDescriptor model =
          _store.catalog.find(modelId) ??
          (throw const EngineException(
            code: 'model_not_found',
            message: 'The selected GGUF is not in the verified catalog.',
            engineId: 'llama-server-translation',
          ));
      try {
        context.report(EngineTaskStage.loading, 0.05);
        await _store.validateInstalled(modelId);
        context.cancellation.throwIfCancelled();
        final String modelPath = _store.artifactPath(
          modelId,
          model.artifacts.first.id,
        );
        final String? mmprojPath =
            model.imageProjectorArtifactId == null
                ? null
                : _store.artifactPath(modelId, model.imageProjectorArtifactId!);
        return await _withResidentServer<TranslationResult>(
          executable: executable,
          modelPath: modelPath,
          mmprojPath: mmprojPath,
          context: context,
          use: (int port) async {
            context.report(EngineTaskStage.processing, 0.35);
            final LocalTranslationPrompt prompt = buildLocalTranslationPrompt(
              request.blocks,
              request.targetLanguage,
              mergeTextBlocks: request.mergeTextBlocks,
              containers: request.containers,
              modelId: modelId,
              wrapChatTemplate: false,
            );
            final dynamic response = await _complete(
              port,
              modelId,
              prompt,
              request,
              model,
              context.cancellation,
            );
            final String? content = _contentFromResponse(response);
            if (content == null || content.trim().isEmpty) {
              throw const EngineException(
                code: 'invalid_response',
                message: 'llama-server returned no translation text.',
                engineId: 'llama-server-translation',
              );
            }
            final List<RecognizedTextGroup> groups = translationTextGroups(
              request.blocks,
              merge: request.mergeTextBlocks,
              containers: request.containers,
            );
            final List<String> groupTranslations = parseNumberedTranslations(
              stripLocalReasoning(content),
              groups.length,
              legacyCount: prompt.sourceLines.length,
            );
            final List<String> lines = expandGroupTranslationsToLines(
              blocks: request.blocks,
              groups: groups,
              groupTranslations: groupTranslations,
            );
            context.report(EngineTaskStage.finalizing, 0.98);
            return TranslationResult(
              translatedText: lines.join('\n'),
              lines: lines,
              groupTranslations: groupTranslations,
            );
          },
        );
      } on EngineException {
        rethrow;
      } on ProcessException catch (error) {
        throw EngineException(
          code: 'process_start_failed',
          message: error.message,
          engineId: descriptor.id,
          cause: error,
        );
      } on TimeoutException catch (error) {
        throw EngineException(
          code: 'server_timeout',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      } on Object catch (error) {
        if (context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        throw EngineException(
          code: 'server_failed',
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
      if (!_isDesktop) {
        throw const EngineException(
          code: 'unsupported_platform',
          message: 'llama-server is only used on desktop platforms.',
          engineId: 'llama-server-translation',
        );
      }
      final String? executable = _resolveExecutable();
      if (executable == null) {
        throw const EngineException(
          code: 'runtime_unavailable',
          message:
              'Configure a verified llama-server executable before selecting a local GGUF.',
          engineId: 'llama-server-translation',
        );
      }
      final String? requestedModelId =
          (request.configuration['model'] as String?)?.trim();
      final String modelId =
          requestedModelId != null && requestedModelId.isNotEmpty
              ? requestedModelId
              : _setting.localModelId.value;
      final ModelDescriptor model =
          _store.catalog.find(modelId) ??
          (throw const EngineException(
            code: 'model_not_found',
            message: 'The selected GGUF is not in the verified catalog.',
            engineId: 'llama-server-translation',
          ));
      try {
        context.report(EngineTaskStage.loading, 0.05);
        await _store.validateInstalled(modelId);
        context.cancellation.throwIfCancelled();
        final String modelPath = _store.artifactPath(
          modelId,
          model.artifacts.first.id,
        );
        return await _withResidentServer<ContextTranslationResult>(
          executable: executable,
          modelPath: modelPath,
          mmprojPath: null,
          context: context,
          use: (int port) async {
            context.report(EngineTaskStage.processing, 0.35);
            final LocalContextTranslationPrompt prompt =
                buildLocalContextTranslationPrompt(request);
            final dynamic response = await _completeContext(
              port,
              modelId,
              prompt,
              request,
              context.cancellation,
            );
            final String? content = _contentFromResponse(response);
            if (content == null || content.trim().isEmpty) {
              throw const EngineException(
                code: 'invalid_response',
                message: 'llama-server returned no context translation.',
                engineId: 'llama-server-translation',
              );
            }
            context.report(EngineTaskStage.finalizing, 0.98);
            return parseLocalContextTranslationResponse(content);
          },
        );
      } on EngineException {
        rethrow;
      } on ProcessException catch (error) {
        throw EngineException(
          code: 'process_start_failed',
          message: error.message,
          engineId: descriptor.id,
          cause: error,
        );
      } on TimeoutException catch (error) {
        throw EngineException(
          code: 'server_timeout',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      } on Object catch (error) {
        if (context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        throw EngineException(
          code: 'server_failed',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      }
    },
  );

  /// Device lists by executable path.
  static final Map<String, Future<List<String>?>> _devices =
      <String, Future<List<String>?>>{};

  /// Expose bundled GPU runtime libraries (`runtime/llama`, `runtime/cuda`) to
  /// `llama-server` without hiding host CUDA / ROCm / SYCL devices.
  Map<String, String> _environmentFor(String executable) =>
      bundledRuntimeLibraryEnvironment(File(executable).parent.path);

  Future<List<String>?> _listDevices(String executable) async {
    Process? process;
    try {
      process = await Process.start(executable, const <String>[
        '--list-devices',
      ], environment: _environmentFor(executable));
      final Future<String> output =
          process.stdout
              .transform(const Utf8Decoder(allowMalformed: true))
              .join();
      unawaited(process.stderr.drain<void>());
      final int exitCode = await process.exitCode.timeout(
        const Duration(seconds: 30),
      );
      return exitCode == 0 ? parseLlamaDevices(await output) : null;
    } on Object {
      process?.kill(ProcessSignal.sigkill);
      return null;
    }
  }

  /// Acquires or starts the resident server with a fallback chain:
  ///   1. optimized GPU launch flags + primary device
  ///   2. safe legacy flags + primary device
  ///   3. safe legacy flags + CPU retry
  /// Concurrent calls targeting the same model/config share the same process.
  Future<T> _withResidentServer<T>({
    required String executable,
    required String modelPath,
    required String? mmprojPath,
    required EngineTaskContext context,
    required Future<T> Function(int port) use,
  }) async {
    final ({List<String> primary, List<String>? cpuRetry}) devices =
        llamaServerDeviceArguments(
          operatingSystem: Platform.operatingSystem,
          devices: await (_devices[executable] ??= _listDevices(executable)),
        );
    context.cancellation.throwIfCancelled();

    final List<({bool optimized, List<String> deviceArgs})> attempts =
        <({bool optimized, List<String> deviceArgs})>[
          (optimized: true, deviceArgs: devices.primary),
          (optimized: false, deviceArgs: devices.primary),
          if (devices.cpuRetry != null)
            (optimized: false, deviceArgs: devices.cpuRetry!),
        ];

    // Fast path: reuse an already-healthy resident matching any compatible key.
    final _ResidentLlamaServer? existing = _resident;
    if (existing != null && !existing.exited && !existing.stopping) {
      final bool matches = attempts.any(
        (attempt) =>
            existing.key ==
            _serverKey(
              executable,
              modelPath,
              mmprojPath,
              attempt.optimized,
              attempt.deviceArgs,
            ),
      );
      if (matches) {
        return _executeOnServer<T>(
          existing,
          use,
          onDeadServerRetry:
              () => _startAndExecute<T>(
                executable: executable,
                modelPath: modelPath,
                mmprojPath: mmprojPath,
                attempts: attempts,
                context: context,
                use: use,
              ),
          cancellation: context.cancellation,
        );
      }
    }

    return _startAndExecute<T>(
      executable: executable,
      modelPath: modelPath,
      mmprojPath: mmprojPath,
      attempts: attempts,
      context: context,
      use: use,
    );
  }

  Future<T> _startAndExecute<T>({
    required String executable,
    required String modelPath,
    required String? mmprojPath,
    required List<({bool optimized, List<String> deviceArgs})> attempts,
    required EngineTaskContext context,
    required Future<T> Function(int port) use,
  }) async {
    Object? lastError;
    for (final attempt in attempts) {
      context.cancellation.throwIfCancelled();
      final String key = _serverKey(
        executable,
        modelPath,
        mmprojPath,
        attempt.optimized,
        attempt.deviceArgs,
      );
      try {
        final _ResidentLlamaServer server = await _acquireServer(
          key: key,
          executable: executable,
          modelPath: modelPath,
          mmprojPath: mmprojPath,
          optimized: attempt.optimized,
          deviceArgs: attempt.deviceArgs,
          context: context,
        );
        return await _executeOnServer<T>(
          server,
          use,
          cancellation: context.cancellation,
        );
      } on EngineTaskCancelledException {
        rethrow;
      } on EngineException {
        rethrow;
      } on Object catch (error) {
        if (context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        lastError = error;
        if (_resident?.key == key) {
          await disposeResident();
        }
      }
    }
    throw lastError ?? StateError('Failed to start llama-server.');
  }

  Future<T> _executeOnServer<T>(
    _ResidentLlamaServer server,
    Future<T> Function(int port) use, {
    required EngineCancellationToken cancellation,
    Future<T> Function()? onDeadServerRetry,
  }) async {
    server.idleTimer?.cancel();
    server.idleTimer = null;
    server.inFlight++;
    try {
      return await use(server.port);
    } on Object catch (error) {
      if (onDeadServerRetry != null &&
          !cancellation.isCancelled &&
          _isServerTransportError(error)) {
        await disposeResident();
        return await onDeadServerRetry();
      }
      rethrow;
    } finally {
      server.inFlight--;
      if (server.inFlight <= 0 && identical(_resident, server) && !server.exited) {
        server.idleTimer?.cancel();
        server.idleTimer = Timer(idleTimeout, () {
          if (identical(_resident, server) && server.inFlight <= 0) {
            unawaited(disposeResident());
          }
        });
      }
    }
  }

  bool _isServerTransportError(Object error) =>
      error is SocketException ||
      error is HttpException ||
      error is TimeoutException;

  Future<_ResidentLlamaServer> _acquireServer({
    required String key,
    required String executable,
    required String modelPath,
    required String? mmprojPath,
    required bool optimized,
    required List<String> deviceArgs,
    required EngineTaskContext context,
  }) async {
    while (_starting != null) {
      try {
        final _ResidentLlamaServer started = await _starting!;
        if (started.key == key && !started.exited && !started.stopping) {
          return started;
        }
        break;
      } on Object {
        break;
      }
    }

    final _ResidentLlamaServer? existing = _resident;
    if (existing != null) {
      if (existing.key == key && !existing.exited && !existing.stopping) {
        return existing;
      }
      while (existing.inFlight > 0 && !existing.exited) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      if (identical(_resident, existing)) {
        await disposeResident();
      }
    }

    final Future<_ResidentLlamaServer> startFuture = _launchServer(
      key: key,
      executable: executable,
      modelPath: modelPath,
      mmprojPath: mmprojPath,
      optimized: optimized,
      deviceArgs: deviceArgs,
      context: context,
    );
    _starting = startFuture;
    try {
      final _ResidentLlamaServer server = await startFuture;
      _resident = server;
      return server;
    } finally {
      if (identical(_starting, startFuture)) {
        _starting = null;
      }
    }
  }

  Future<_ResidentLlamaServer> _launchServer({
    required String key,
    required String executable,
    required String modelPath,
    required String? mmprojPath,
    required bool optimized,
    required List<String> deviceArgs,
    required EngineTaskContext context,
  }) async {
    final int port = await _reservePort();
    final List<String> args = buildLlamaServerLaunchArguments(
      modelPath: modelPath,
      port: port,
      mmprojPath: mmprojPath,
      optimized: optimized,
      deviceArguments: deviceArgs,
    );
    final Process process = await Process.start(
      executable,
      args,
      environment: _environmentFor(executable),
    );
    // Drain both pipes so a verbose server cannot block on a full pipe.
    unawaited(process.stdout.drain<void>());
    unawaited(process.stderr.drain<void>());
    final _ResidentLlamaServer server = _ResidentLlamaServer(
      key: key,
      process: process,
      port: port,
    );
    try {
      context.report(EngineTaskStage.loading, 0.15);
      await _waitUntilHealthy(process, port, context.cancellation);
      return server;
    } on Object {
      await server.stop();
      rethrow;
    }
  }

  String _serverKey(
    String executable,
    String modelPath,
    String? mmprojPath,
    bool optimized,
    List<String> deviceArgs,
  ) => '$executable|$modelPath|${mmprojPath ?? ''}|$optimized|${deviceArgs.join(',')}';

  Future<void> _waitUntilHealthy(
    Process process,
    int port,
    EngineCancellationToken cancellation,
  ) async {
    final DateTime deadline = DateTime.now().add(const Duration(seconds: 90));
    int? exitCode;
    unawaited(process.exitCode.then<void>((int code) => exitCode = code));
    while (DateTime.now().isBefore(deadline)) {
      cancellation.throwIfCancelled();
      if (exitCode != null) {
        throw StateError('llama-server exited with code $exitCode');
      }
      try {
        final HttpClientRequest request = await _client.getUrl(
          Uri.parse('http://127.0.0.1:$port/health'),
        );
        final HttpClientResponse response = await request.close().timeout(
          const Duration(seconds: 2),
        );
        await response.drain<void>();
        if (response.statusCode == HttpStatus.ok) {
          return;
        }
      } on Object {
        // The server is still loading the GGUF; retry until the hard deadline.
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    throw TimeoutException('llama-server health check timed out.');
  }

  double _temperatureFor(String modelId) {
    final String lower = modelId.toLowerCase();
    return (lower.contains('hy-mt') || lower.contains('hunyuan')) ? 0.1 : 0.2;
  }

  List<String> _stopTokensFor(String modelId) {
    final String lower = modelId.toLowerCase();
    if (lower.contains('hy-mt') || lower.contains('hunyuan')) {
      return const <String>['<｜hy_place▁holder▁no▁2｜>'];
    }
    if (lower.contains('qwen')) {
      return const <String>['<|im_end|>'];
    }
    return const <String>[];
  }

  Future<dynamic> _complete(
    int port,
    String modelId,
    LocalTranslationPrompt prompt,
    TranslationEngineRequest request,
    ModelDescriptor model,
    EngineCancellationToken cancellation,
  ) async {
    final bool enableThinking = request.configuration['thinking'] == true;
    final int maxTokens = (prompt.sourceLines.length * 96).clamp(128, 2048);
    final List<String> stopTokens = _stopTokensFor(modelId);
    final Map<String, dynamic> userMessage = <String, dynamic>{
      'role': 'user',
      'content': await _messageContent(prompt.prompt, request, model),
    };
    final List<Map<String, dynamic>> messages = <Map<String, dynamic>>[
      if (prompt.instruction.isNotEmpty)
        <String, dynamic>{'role': 'system', 'content': prompt.instruction},
      userMessage,
    ];
    final HttpClientRequest httpRequest = await _client.postUrl(
      Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
    );
    httpRequest.headers.contentType = ContentType.json;
    httpRequest.write(
      jsonEncode(<String, dynamic>{
        'model': modelId,
        'temperature': _temperatureFor(modelId),
        'top_p': 0.9,
        'max_tokens': maxTokens,
        if (stopTokens.isNotEmpty) 'stop': stopTokens,
        'cache_prompt': true,
        'chat_template_kwargs': <String, dynamic>{
          'enable_thinking': enableThinking,
        },
        'messages': messages,
        'stream': false,
      }),
    );
    final HttpClientResponse response = await httpRequest.close().timeout(
      const Duration(seconds: 90),
    );
    final String body = await utf8.decoder.bind(response).join();
    cancellation.throwIfCancelled();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('llama-server HTTP ${response.statusCode}: $body');
    }
    return jsonDecode(body);
  }

  Future<dynamic> _completeContext(
    int port,
    String modelId,
    LocalContextTranslationPrompt prompt,
    ContextTranslationEngineRequest request,
    EngineCancellationToken cancellation,
  ) async {
    final bool enableThinking = request.configuration['thinking'] == true;
    final List<String> stopTokens = _stopTokensFor(modelId);
    final int lineCount = request.pages.fold<int>(
      0,
      (int total, ContextTranslationPageRequest page) =>
          total + page.lines.length,
    );
    final int maxTokens = (lineCount * 128 + 512).clamp(2048, 8192);
    final HttpClientRequest httpRequest = await _client.postUrl(
      Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
    );
    httpRequest.headers.contentType = ContentType.json;
    httpRequest.write(
      jsonEncode(<String, dynamic>{
        'model': modelId,
        'temperature': _temperatureFor(modelId),
        'top_p': 0.9,
        'max_tokens': maxTokens,
        if (stopTokens.isNotEmpty) 'stop': stopTokens,
        'cache_prompt': true,
        'chat_template_kwargs': <String, dynamic>{
          'enable_thinking': enableThinking,
        },
        'messages': <Map<String, String>>[
          <String, String>{'role': 'system', 'content': prompt.instruction},
          <String, String>{'role': 'user', 'content': prompt.prompt},
        ],
        'stream': false,
      }),
    );
    final HttpClientResponse response = await httpRequest.close().timeout(
      const Duration(seconds: 120),
    );
    final String body = await utf8.decoder.bind(response).join();
    cancellation.throwIfCancelled();
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError('llama-server HTTP ${response.statusCode}: $body');
    }
    return jsonDecode(body);
  }

  Future<dynamic> _messageContent(
    String prompt,
    TranslationEngineRequest request,
    ModelDescriptor model,
  ) async {
    if (request.imagePath == null) {
      return prompt;
    }
    if (!model.supportsImages || model.imageProjectorArtifactId == null) {
      throw const EngineException(
        code: 'image_model_required',
        message: 'The selected GGUF has no verified image projector.',
        engineId: 'llama-server-translation',
      );
    }
    final File image = File(request.imagePath!);
    final List<int> bytes = await image.readAsBytes();
    return <Map<String, dynamic>>[
      <String, dynamic>{'type': 'text', 'text': prompt},
      <String, dynamic>{
        'type': 'image_url',
        'image_url': <String, String>{
          'url': 'data:${_mimeType(image.path)};base64,${base64Encode(bytes)}',
        },
      },
    ];
  }

  String? _contentFromResponse(dynamic data) {
    final dynamic choices = data is Map ? data['choices'] : null;
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      return null;
    }
    final dynamic message = choices.first['message'];
    final dynamic content = message is Map ? message['content'] : null;
    if (content is String) {
      return content.trim();
    }
    if (content is List) {
      return content
          .whereType<Map>()
          .map((Map<dynamic, dynamic> item) => item['text'])
          .whereType<String>()
          .join('\n')
          .trim();
    }
    return null;
  }

  String? _resolveExecutable() {
    final String? managed = _runtimeStore.managedExecutablePathSync();
    if (managed != null) {
      return managed;
    }
    final String configured = _setting.localLlamaServerPath.value?.trim() ?? '';
    if (configured.isNotEmpty && File(configured).existsSync()) {
      return configured;
    }
    final String environment =
        Platform.environment['JH_LLAMA_SERVER']?.trim() ?? '';
    if (environment.isNotEmpty && File(environment).existsSync()) {
      return environment;
    }
    try {
      final ProcessResult result = Process.runSync(
        Platform.isWindows ? 'where' : 'which',
        <String>['llama-server'],
      );
      if (result.exitCode == 0) {
        final String path = result.stdout.toString().trim().split('\n').first;
        if (path.isNotEmpty) {
          return path;
        }
      }
    } on Object {
      // No executable discovery is available on this platform/environment.
    }
    return null;
  }

  Future<int> _reservePort() async {
    final ServerSocket socket = await ServerSocket.bind(
      InternetAddress.loopbackIPv4,
      0,
    );
    final int port = socket.port;
    await socket.close();
    return port;
  }

  bool get _isDesktop =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;

  String _mimeType(String path) {
    switch (path.toLowerCase().split('.').last) {
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'webp':
        return 'image/webp';
      case 'gif':
        return 'image/gif';
      default:
        return 'image/png';
    }
  }
}
