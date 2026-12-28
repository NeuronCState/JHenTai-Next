import 'dart:convert';

import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';

import 'context_translation_contract.dart';

class LocalTranslationPrompt {
  const LocalTranslationPrompt({
    required this.instruction,
    required this.prompt,
    required this.sourceLines,
  });

  final String instruction;
  final String prompt;
  final List<String> sourceLines;
}

class LocalContextTranslationPrompt {
  const LocalContextTranslationPrompt({
    required this.instruction,
    required this.prompt,
  });

  final String instruction;
  final String prompt;
}

LocalContextTranslationPrompt buildLocalContextTranslationPrompt(
  ContextTranslationEngineRequest request,
) {
  const String instruction =
      'Translate comic dialogue using neighboring pages as context. '
      'Return only one JSON object with a translations array. Every item must contain the exact input pageId and lineId plus translated text. '
      'Return items only for targetPageIds, preserve every target line exactly once, and never add markdown, commentary, or reasoning.';
  return LocalContextTranslationPrompt(
    instruction: instruction,
    prompt: jsonEncode(<String, dynamic>{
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
    }),
  );
}

ContextTranslationResult parseLocalContextTranslationResponse(dynamic value) {
  if (value is Map && value['translations'] is List) {
    return ContextTranslationResult.fromJson(value);
  }
  final String? text =
      value is String
          ? value
          : value is Map
          ? (value['translatedText'] ?? value['text'])?.toString()
          : null;
  if (text == null || text.trim().isEmpty) {
    throw const FormatException(
      'The local translation runtime returned no context translation.',
    );
  }
  final String cleaned =
      stripLocalReasoning(text)
          .replaceFirst(
            RegExp(r'^\s*```(?:json)?\s*', caseSensitive: false),
            '',
          )
          .replaceFirst(RegExp(r'\s*```\s*$'), '')
          .trim();
  final int start = cleaned.indexOf('{');
  final int end = cleaned.lastIndexOf('}');
  if (start < 0 || end < start) {
    throw const FormatException(
      'The local context translation did not contain a JSON object.',
    );
  }
  return ContextTranslationResult.fromJson(
    jsonDecode(cleaned.substring(start, end + 1)),
  );
}

/// Formats a single-turn raw ChatML / HY-MT prompt for engines that use raw
/// completion (`LlamaGenerateCommand`) instead of a Jinja chat-template API.
/// For Qwen3/3.5, appending `<think>\n\n</think>\n\n` when [enableThinking] is
/// false matches the exact output of Qwen's official `enable_thinking=false`
/// Jinja template without double-wrapping.
String? buildRawModelChatPrompt({
  required String modelId,
  required String instruction,
  required String prompt,
  bool enableThinking = false,
}) {
  final String normalized = modelId.toLowerCase();
  if (normalized.contains('qwen')) {
    final StringBuffer buffer = StringBuffer();
    if (instruction.trim().isNotEmpty) {
      buffer.write('<|im_start|>system\n${instruction.trim()}<|im_end|>\n');
    }
    buffer.write('<|im_start|>user\n$prompt<|im_end|>\n');
    buffer.write('<|im_start|>assistant\n');
    if (!enableThinking) {
      buffer.write('<think>\n\n</think>\n\n');
    }
    return buffer.toString();
  }
  if (normalized.contains('hy-mt') || normalized.contains('hunyuan')) {
    final String userContent =
        instruction.trim().isEmpty
            ? prompt
            : '${instruction.trim()}\n\n$prompt';
    return '<｜hy_begin▁of▁sentence｜><｜hy_User｜>$userContent<｜hy_Assistant｜>';
  }
  return null;
}

LocalTranslationPrompt buildLocalTranslationPrompt(
  List<RecognizedTextBlock> blocks,
  String targetLanguage, {
  bool mergeTextBlocks = true,
  List<RecognizedTextContainer> containers = const <RecognizedTextContainer>[],
  String? modelId,
  bool wrapChatTemplate = true,
}) {
  final List<String> sourceLines = blocks
      .map((RecognizedTextBlock block) => block.text.trim())
      .toList(growable: false);
  final List<RecognizedTextGroup> groups = translationTextGroups(
    blocks,
    merge: mergeTextBlocks,
    containers: containers,
  );
  final String normalizedModelId = (modelId ?? '').toLowerCase();
  if (normalizedModelId.contains('hy-mt') ||
      normalizedModelId.contains('hunyuan')) {
    final String numericSource = buildNumericGroupedTranslationSource(
      blocks,
      groups,
    );
    final String userPrompt =
        targetLanguage.contains('中文') ||
                targetLanguage.toLowerCase().startsWith('zh')
            ? '将以下文本翻译为$targetLanguage，注意只需要输出翻译后的结果，不要额外解释：\n\n$numericSource'
            : 'Translate the following segment into $targetLanguage, without additional explanation.\n\n$numericSource';
    return LocalTranslationPrompt(
      instruction: '',
      prompt:
          wrapChatTemplate
              ? '<｜hy_begin▁of▁sentence｜><｜hy_User｜>$userPrompt<｜hy_Assistant｜>'
              : userPrompt,
      sourceLines: sourceLines,
    );
  }
  final String numberedSource = buildGroupedTranslationSource(blocks, groups);
  const String instruction =
      'You translate comic dialogue accurately. Each numbered group is one speech bubble or utterance. '
      'Translate the whole group as one natural, context-aware utterance. Keep names, tone, hesitation, '
      'sound effects and profanity faithful to the source. Return exactly one translated line per group, '
      'using the same group number (for example "1: ..."). Do not split a group into extra lines, '
      'add headings or commentary, or include reasoning/think blocks.';
  final String userPrompt =
      'Translate the following comic text into $targetLanguage. Keep the same group numbers:\n\n$numberedSource';
  if (wrapChatTemplate && normalizedModelId.contains('qwen')) {
    return LocalTranslationPrompt(
      instruction: '',
      prompt:
          '<|im_start|>system\n$instruction<|im_end|>\n'
          '<|im_start|>user\n$userPrompt<|im_end|>\n'
          '<|im_start|>assistant\n<think>\n\n</think>\n\n',
      sourceLines: sourceLines,
    );
  }
  return LocalTranslationPrompt(
    instruction: instruction,
    prompt: userPrompt,
    sourceLines: sourceLines,
  );
}

List<String> parseLocalNumberedTranslations(String text, int lineCount) {
  return parseNumberedTranslations(text, lineCount);
}

String stripLocalReasoning(String text) =>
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
