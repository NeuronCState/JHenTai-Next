import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

import 'context_translation_contract.dart';
import 'engine_contract.dart';

class ApiTranslationEngine
    implements TranslationEngine, ContextTranslationEngine {
  ApiTranslationEngine({
    ImageTranslationSetting? setting,
    Dio Function(BaseOptions options)? dioFactory,
  }) : _setting = setting ?? imageTranslationSetting,
       _dioFactory = dioFactory ?? Dio.new;

  final ImageTranslationSetting _setting;
  final Dio Function(BaseOptions options) _dioFactory;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'api-translation',
    kind: EngineKind.translation,
    displayName: 'Configured Translation API',
    platforms: <EnginePlatform>{
      EnginePlatform.android,
      EnginePlatform.ios,
      EnginePlatform.linux,
      EnginePlatform.macos,
      EnginePlatform.windows,
      EnginePlatform.web,
    },
  );

  @override
  bool get isReady => _setting.isTranslatorConfigured;

  @override
  EngineTask<TranslationResult> translate(
    TranslationEngineRequest request,
  ) => EngineTask<TranslationResult>.start(
    operation: (EngineTaskContext context) async {
      final String? configEndpoint =
          (request.configuration['endpoint'] as String?)?.trim();
      final String? configApiKey =
          (request.configuration['apiKey'] as String?)?.trim();
      final String? configModel =
          (request.configuration['model'] as String?)?.trim();
      final String? configProviderName =
          (request.configuration['provider'] as String?)?.trim();
      final ImageTranslationProvider provider =
          configProviderName != null && configProviderName.isNotEmpty
              ? ImageTranslationProvider.values.firstWhere(
                (p) => p.name == configProviderName,
                orElse: () => _setting.translatorProvider.value,
              )
              : _setting.translatorProvider.value;
      final String? hostEndpoint = _setting.translatorEndpoint.value?.trim();
      final String? hostApiKey = _setting.translatorApiKey.value?.trim();
      final bool hasClientEndpoint =
          configEndpoint != null && configEndpoint.isNotEmpty;
      final bool hasClientApiKey =
          configApiKey != null && configApiKey.isNotEmpty;
      // Treat (endpoint, apiKey) as an atomic credential pair so a client-supplied
      // endpoint can never exfiltrate the host's own API key.
      final String? effectiveEndpoint;
      final String? effectiveApiKey;
      if (hasClientEndpoint && hasClientApiKey) {
        effectiveEndpoint = configEndpoint;
        effectiveApiKey = configApiKey;
      } else if (hasClientEndpoint) {
        effectiveEndpoint = configEndpoint;
        effectiveApiKey =
            configEndpoint == hostEndpoint ? hostApiKey : null;
      } else {
        effectiveEndpoint = hostEndpoint;
        effectiveApiKey = hasClientApiKey ? configApiKey : hostApiKey;
      }
      final String effectiveModel =
          configModel != null && configModel.isNotEmpty
              ? configModel
              : _setting.translatorModel.value.trim();
      final bool? configThinking =
          request.configuration['thinking'] is bool
              ? request.configuration['thinking'] as bool
              : null;
      if (effectiveEndpoint == null ||
          effectiveEndpoint.isEmpty ||
          effectiveApiKey == null ||
          effectiveApiKey.isEmpty ||
          effectiveModel.isEmpty) {
        throw const EngineException(
          code: 'not_configured',
          message: 'A translation API endpoint, key and model are required.',
          engineId: 'api-translation',
        );
      }
      final List<String> sourceLines = request.blocks
          .map((RecognizedTextBlock block) => block.text.trim())
          .toList(growable: false);
      final List<RecognizedTextGroup> groups = translationTextGroups(
        request.blocks,
        merge: request.mergeTextBlocks,
        containers: request.containers,
      );
      final String numberedSource = buildGroupedTranslationSource(
        request.blocks,
        groups,
      );
      const String instruction =
          'You translate comic dialogue accurately. Each numbered group is one speech bubble or utterance. '
          'Translate the whole group as one natural, context-aware utterance. Keep names, tone, hesitation, '
          'sound effects and profanity faithful to the source. Return exactly one translated line per group, '
          'using the same group number (for example "1: ..."). Do not split a group into extra lines, '
          'add headings or commentary, or include reasoning/think blocks.';
      final String prompt =
          'Translate the following comic text into ${request.targetLanguage}. Keep the same group numbers:\n\n$numberedSource';
      final Dio dio = _dioFactory(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 90),
        ),
      );
      final CancelToken cancelToken = CancelToken();
      final subscription = context.cancellation.onCancel.listen(
        (_) => cancelToken.cancel('engine task cancelled'),
      );
      context.report(EngineTaskStage.processing, 0.1);
      final Stopwatch sw = Stopwatch()..start();
      try {
        final String endpoint = _translationEndpoint(
          effectiveEndpoint,
          provider,
        );
        final Uri parsedEndpoint = Uri.parse(endpoint);
        log.info(
          '[api-translation] -> POST ${parsedEndpoint.origin}${parsedEndpoint.path} provider=${provider.name} '
          'model=$effectiveModel groups=${groups.length}',
        );
        final Response<dynamic> response;
        if (provider == ImageTranslationProvider.anthropic) {
          response = await dio.post(
            endpoint,
            options: Options(
              headers: _anthropicHeaders(effectiveApiKey),
            ),
            cancelToken: cancelToken,
            data: <String, dynamic>{
              'model': effectiveModel,
              'max_tokens': 2048,
              'system': instruction,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'user', 'content': prompt},
              ],
              ...?_thinkingParam(
                provider: provider,
                model: effectiveModel,
                enableThinking: configThinking,
              ),
            },
          );
        } else {
          response = await dio.post(
            endpoint,
            options: Options(
              headers: _openAIHeaders(effectiveApiKey),
            ),
            cancelToken: cancelToken,
            data: <String, dynamic>{
              'model': effectiveModel,
              'temperature': 0.2,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'system', 'content': instruction},
                <String, String>{'role': 'user', 'content': prompt},
              ],
              ...?_thinkingParam(
                provider: provider,
                model: effectiveModel,
                enableThinking: configThinking,
              ),
            },
          );
        }
        final String? content = _contentFromResponse(
          response.data,
          provider: provider,
        );
        log.info(
          '[api-translation] <- ${response.statusCode} provider=${provider.name} '
          'model=$effectiveModel elapsed=${sw.elapsedMilliseconds}ms '
          'contentChars=${content?.length ?? 0}',
        );
        if (content == null || content.trim().isEmpty) {
          throw const EngineException(
            code: 'invalid_response',
            message: 'The translation API returned no text.',
            engineId: 'api-translation',
          );
        }
        final List<String> groupTranslations = parseNumberedTranslations(
          _stripReasoning(content),
          groups.length,
          legacyCount: sourceLines.length,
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
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        throw EngineException(
          code: 'request_failed',
          message: error.message ?? error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      } on TimeoutException catch (error) {
        throw EngineException(
          code: 'timeout',
          message: error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      } finally {
        await subscription.cancel();
      }
    },
  );

  @override
  EngineTask<ContextTranslationResult> translateContext(
    ContextTranslationEngineRequest request,
  ) => EngineTask<ContextTranslationResult>.start(
    operation: (EngineTaskContext context) async {
      if (!isReady) {
        throw const EngineException(
          code: 'not_configured',
          message: 'A translation API endpoint, key and model are required.',
          engineId: 'api-translation',
        );
      }
      final int lineCount = request.pages.fold<int>(
        0,
        (int total, ContextTranslationPageRequest page) =>
            total + page.lines.length,
      );
      // Estimate ~128 tokens per source line. The old 8192 cap truncated the
      // structured JSON once a batch reached ~60 lines (4 pages of a dense
      // comic), so every page in the batch failed to parse. Modern API models
      // allow well above 16k output tokens; a model with a lower cap simply
      // rejects the request, which the reader's per-page fallback absorbs.
      final int maxTokens = (lineCount * 128 + 512).clamp(2048, 16384);
      const String instruction =
          'Translate comic dialogue using neighboring pages as context. '
          'Return only one JSON object with a translations array. Every item must contain the exact input pageId and lineId plus translated text. '
          'Return items only for targetPageIds, preserve every target line exactly once, and never add markdown, commentary, or reasoning.';
      final String prompt = jsonEncode(<String, dynamic>{
        'targetLanguage': request.targetLanguage,
        'sourceLanguage': request.sourceLanguage,
        'targetPageIds': request.targetPageIds,
        'pages': request.pages
            .map((ContextTranslationPageRequest page) => page.toJson())
            .toList(growable: false),
        'responseSchema': <String, dynamic>{
          'translations': <Map<String, String>>[
            <String, String>{
              'pageId': 'exact input pageId',
              'lineId': 'exact input lineId',
              'text': 'translated text',
            },
          ],
        },
      });
      final Dio dio = _dioFactory(
        BaseOptions(
          connectTimeout: const Duration(seconds: 20),
          receiveTimeout: const Duration(seconds: 120),
        ),
      );
      final CancelToken cancelToken = CancelToken();
      final StreamSubscription<String> subscription = context
          .cancellation
          .onCancel
          .listen((_) => cancelToken.cancel('engine task cancelled'));
      context.report(EngineTaskStage.processing, 0.1);
      try {
        final String endpoint = _translationEndpoint(
          _setting.translatorEndpoint.value!,
          _setting.translatorProvider.value,
        );
        final Response<dynamic> response;
        if (_setting.translatorProvider.value ==
            ImageTranslationProvider.anthropic) {
          response = await dio.post(
            endpoint,
            options: Options(
              headers: _anthropicHeaders(_setting.translatorApiKey.value!),
            ),
            cancelToken: cancelToken,
            data: <String, dynamic>{
              'model': _setting.translatorModel.value,
              'max_tokens': maxTokens,
              'system': instruction,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'user', 'content': prompt},
              ],
              ...?_thinkingParam(),
            },
          );
        } else {
          response = await dio.post(
            endpoint,
            options: Options(
              headers: _openAIHeaders(_setting.translatorApiKey.value!),
            ),
            cancelToken: cancelToken,
            data: <String, dynamic>{
              'model': _setting.translatorModel.value,
              'temperature': 0.2,
              'max_tokens': maxTokens,
              'messages': <Map<String, String>>[
                <String, String>{'role': 'system', 'content': instruction},
                <String, String>{'role': 'user', 'content': prompt},
              ],
              ...?_thinkingParam(),
            },
          );
        }
        final String? content = _contentFromResponse(response.data);
        if (content == null || content.trim().isEmpty) {
          throw const EngineException(
            code: 'invalid_response',
            message: 'The context translation API returned no text.',
            engineId: 'api-translation',
          );
        }
        context.report(EngineTaskStage.finalizing, 0.98);
        return ContextTranslationResult.fromJson(
          jsonDecode(_extractJsonObject(_stripReasoning(content))),
        );
      } on DioException catch (error) {
        if (CancelToken.isCancel(error) || context.cancellation.isCancelled) {
          throw EngineTaskCancelledException(context.cancellation.reason);
        }
        throw EngineException(
          code: 'request_failed',
          message: error.message ?? error.toString(),
          engineId: descriptor.id,
          cause: error,
        );
      } on FormatException catch (error) {
        throw EngineException(
          code: 'invalid_response',
          message: error.message,
          engineId: descriptor.id,
          cause: error,
        );
      } finally {
        await subscription.cancel();
      }
    },
  );

  Future<List<String>> fetchModels({
    required ImageTranslationProvider provider,
    required String apiBaseUrl,
    required String apiKey,
  }) async {
    final String baseUrl = _trimUrl(apiBaseUrl);
    if (baseUrl.isEmpty || apiKey.trim().isEmpty) {
      throw const EngineException(
        code: 'configuration_required',
        message: 'API base URL and key are required.',
        engineId: 'api-translation',
      );
    }
    final Dio dio = _dioFactory(
      BaseOptions(
        connectTimeout: const Duration(seconds: 20),
        receiveTimeout: const Duration(seconds: 30),
      ),
    );
    final Response<dynamic> response = await dio.get(
      _modelsEndpoint(baseUrl),
      options: Options(
        headers:
            provider == ImageTranslationProvider.anthropic
                ? _anthropicHeaders(apiKey)
                : _openAIHeaders(apiKey),
      ),
    );
    final dynamic models = response.data is Map ? response.data['data'] : null;
    if (models is! List) {
      throw const EngineException(
        code: 'invalid_response',
        message: 'The model list response is invalid.',
        engineId: 'api-translation',
      );
    }
    final List<String> ids =
        models
            .whereType<Map>()
            .map((Map<dynamic, dynamic> model) => model['id'])
            .whereType<String>()
            .where((String id) => id.trim().isNotEmpty)
            .toSet()
            .toList()
          ..sort();
    if (ids.isEmpty) {
      throw const EngineException(
        code: 'empty_models',
        message: 'The model list is empty.',
        engineId: 'api-translation',
      );
    }
    return ids;
  }

  String? _contentFromResponse(
    dynamic data, {
    ImageTranslationProvider? provider,
  }) {
    if ((provider ?? _setting.translatorProvider.value) ==
        ImageTranslationProvider.anthropic) {
      final dynamic blocks = data is Map ? data['content'] : null;
      return blocks is List
          ? blocks
              .whereType<Map>()
              .map((Map<dynamic, dynamic> block) => block['text'])
              .whereType<String>()
              .join('\n')
              .trim()
          : null;
    }
    final dynamic choices = data is Map ? data['choices'] : null;
    if (choices is! List || choices.isEmpty || choices.first is! Map) {
      return null;
    }
    final dynamic message = choices.first['message'];
    final dynamic content = message is Map ? message['content'] : null;
    return content is String ? content.trim() : null;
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

  String _extractJsonObject(String text) {
    final String withoutFence =
        text
            .replaceFirst(
              RegExp(r'^\s*```(?:json)?\s*', caseSensitive: false),
              '',
            )
            .replaceFirst(RegExp(r'\s*```\s*$'), '')
            .trim();
    final int start = withoutFence.indexOf('{');
    final int end = withoutFence.lastIndexOf('}');
    if (start < 0 || end < start) {
      throw const FormatException(
        'Context translation response did not contain a JSON object.',
      );
    }
    return withoutFence.substring(start, end + 1);
  }

  Map<String, dynamic>? _thinkingParam({
    ImageTranslationProvider? provider,
    String? model,
    bool? enableThinking,
  }) {
    final String normalizedModel =
        (model ?? _setting.translatorModel.value).toLowerCase();
    if (!normalizedModel.contains('minimax') &&
        !normalizedModel.contains('m3')) {
      return null;
    }
    return <String, dynamic>{
      'thinking': <String, String>{
        'type':
            (enableThinking ?? _setting.enableThinking.value)
                ? 'adaptive'
                : 'disabled',
      },
    };
  }

  String _modelsEndpoint(String baseUrl) => '${_trimUrl(baseUrl)}/models';

  String _translationEndpoint(
    String baseUrl,
    ImageTranslationProvider provider,
  ) =>
      '${_trimUrl(baseUrl)}/${provider == ImageTranslationProvider.anthropic ? 'messages' : 'chat/completions'}';

  String _trimUrl(String value) =>
      value.trim().replaceFirst(RegExp(r'/+$'), '');

  Map<String, String> _openAIHeaders(String apiKey) => <String, String>{
    'Authorization': 'Bearer ${apiKey.trim()}',
    'Content-Type': 'application/json',
  };

  Map<String, String> _anthropicHeaders(String apiKey) => <String, String>{
    'x-api-key': apiKey.trim(),
    'anthropic-version': '2023-06-01',
    'Content-Type': 'application/json',
  };
}
