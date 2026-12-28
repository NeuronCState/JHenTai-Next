import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

import 'bundled_runtime_locator.dart';
import 'engine_contract.dart';
import 'context_translation_contract.dart';
import 'gguf_model_store.dart';
import 'llama_runtime_store.dart';
import 'local_translation_prompt.dart';
import 'model_catalog.dart';

/// Device names from `llama-server --list-devices` output.
List<String> parseLlamaDevices(String output) => RegExp(
  r'^\s+([A-Za-z]+\d*):\s',
  multiLine: true,
).allMatches(output).map((RegExpMatch m) => m.group(1)!).toList();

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
          .where(
            (String d) => d.startsWith('ROCm') || d.startsWith('HIP'),
          )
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

/// Desktop-only adapter. Each translation owns a localhost llama-server
/// process; a server crash is therefore contained to the current task and the
/// runtime binary can be upgraded independently of the Flutter bundle.
class LlamaServerTranslationEngine
    implements TranslationEngine, ContextTranslationEngine {
  LlamaServerTranslationEngine({
    ImageTranslationSetting? setting,
    GgufModelStore? store,
    LlamaRuntimeStore? runtimeStore,
    HttpClient? client,
  }) : _setting = setting ?? imageTranslationSetting,
       _store = store ?? GgufModelStore.instance,
       _runtimeStore = runtimeStore ?? LlamaRuntimeStore.instance,
       _client = client ?? HttpClient();

  final ImageTranslationSetting _setting;
  final GgufModelStore _store;
  final LlamaRuntimeStore _runtimeStore;
  final HttpClient _client;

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

  @override
  bool get isReady =>
      _isDesktop &&
      _resolveExecutable() != null &&
      _store.isInstalledSync(_setting.localModelId.value);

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
      final String modelId = _setting.localModelId.value;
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
        final int port = await _reservePort();
        final List<String> arguments = <String>[
          '-m',
          _store.artifactPath(modelId, model.artifacts.first.id),
          '--host',
          '127.0.0.1',
          '--port',
          '$port',
          '--parallel',
          '1',
        ];
        if (model.imageProjectorArtifactId != null) {
          arguments.addAll(<String>[
            '--mmproj',
            _store.artifactPath(modelId, model.imageProjectorArtifactId!),
          ]);
        }
        return await _withServer<TranslationResult>(
          executable,
          arguments,
          port,
          context,
          () async {
          context.report(EngineTaskStage.processing, 0.35);
          final LocalTranslationPrompt prompt = buildLocalTranslationPrompt(
            request.blocks,
            request.targetLanguage,
            mergeTextBlocks: request.mergeTextBlocks,
            containers: request.containers,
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
      final String modelId = _setting.localModelId.value;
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
        final int port = await _reservePort();
        return await _withServer<ContextTranslationResult>(
          executable,
          <String>[
            '-m',
            _store.artifactPath(modelId, model.artifacts.first.id),
            '--host',
            '127.0.0.1',
            '--port',
            '$port',
            '--parallel',
            '1',
          ],
          port,
          context,
          () async {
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

  /// Starts a server, runs [use] against it and stops it, retrying on the CPU
  /// when the accelerated server fails to start or to answer.
  Future<T> _withServer<T>(
    String executable,
    List<String> arguments,
    int port,
    EngineTaskContext context,
    Future<T> Function() use,
  ) async {
    final ({List<String> primary, List<String>? cpuRetry}) devices =
        llamaServerDeviceArguments(
          operatingSystem: Platform.operatingSystem,
          devices: await (_devices[executable] ??= _listDevices(executable)),
        );
    context.cancellation.throwIfCancelled();
    return runLlamaServerWithCpuRetry<T>(
      arguments: devices,
      isCancelled: () => context.cancellation.isCancelled,
      attempt: (List<String> deviceArguments) async {
        final Process process = await Process.start(executable, <String>[
          ...arguments,
          ...deviceArguments,
        ], environment: _environmentFor(executable));
        // Drain both pipes so a verbose server cannot block on a full pipe.
        unawaited(process.stdout.drain<void>());
        unawaited(process.stderr.drain<void>());
        try {
          context.report(EngineTaskStage.loading, 0.15);
          await _waitUntilHealthy(process, port, context.cancellation);
          return await use();
        } finally {
          process.kill();
          await Future.any<void>(<Future<void>>[
            process.exitCode.then<void>((int _) {}),
            Future<void>.delayed(const Duration(seconds: 2)),
          ]);
        }
      },
    );
  }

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
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    throw TimeoutException('llama-server health check timed out.');
  }

  Future<dynamic> _complete(
    int port,
    String modelId,
    LocalTranslationPrompt prompt,
    TranslationEngineRequest request,
    ModelDescriptor model,
    EngineCancellationToken cancellation,
  ) async {
    final Map<String, dynamic> userMessage = <String, dynamic>{
      'role': 'user',
      'content': await _messageContent(prompt.prompt, request, model),
    };
    final HttpClientRequest httpRequest = await _client.postUrl(
      Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
    );
    httpRequest.headers.contentType = ContentType.json;
    httpRequest.write(
      jsonEncode(<String, dynamic>{
        'model': modelId,
        'temperature': 0.2,
        'max_tokens': 2048,
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{'role': 'system', 'content': prompt.instruction},
          userMessage,
        ],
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
    final int lineCount = request.pages.fold<int>(
      0,
      (int total, ContextTranslationPageRequest page) =>
          total + page.lines.length,
    );
    final int maxTokens = (lineCount * 128 + 512).clamp(2048, 8192);
    // NB: llama-server models often have a smaller context window than the
    // API models; a request whose prompt + max_tokens exceeds n_ctx returns
    // HTTP 400. The reader's per-page fallback absorbs that failure.
    final HttpClientRequest httpRequest = await _client.postUrl(
      Uri.parse('http://127.0.0.1:$port/v1/chat/completions'),
    );
    httpRequest.headers.contentType = ContentType.json;
    httpRequest.write(
      jsonEncode(<String, dynamic>{
        'model': modelId,
        'temperature': 0.2,
        'max_tokens': maxTokens,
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
