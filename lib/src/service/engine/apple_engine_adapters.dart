import 'dart:io';

import 'package:flutter/services.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/utils/image_text_grouping.dart';
import 'package:jhentai/src/utils/ocr_layout_protocol.dart';

import 'engine_contract.dart';

const String liveTextOcrChannelName = 'top.jtmonster.jhentai.live_text_ocr';

class AppleLiveTextOcrEngine implements OcrEngine {
  AppleLiveTextOcrEngine({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(liveTextOcrChannelName);

  final MethodChannel _channel;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'apple-live-text-ocr',
    kind: EngineKind.ocr,
    displayName: 'Apple Live Text',
    platforms: <EnginePlatform>{EnginePlatform.ios, EnginePlatform.macos},
  );

  @override
  bool get isReady => Platform.isIOS || Platform.isMacOS;

  @override
  EngineTask<OcrResult> recognize(
    OcrEngineRequest request,
  ) => EngineTask<OcrResult>.start(
    operation: (EngineTaskContext context) async {
      if (!isReady) {
        throw const EngineException(
          code: 'unsupported_platform',
          message: 'Apple Live Text OCR is available only on iOS/macOS.',
          engineId: 'apple-live-text-ocr',
        );
      }
      context.report(EngineTaskStage.processing, 0.1);
      final String languageSetting =
          request.configuration['language']?.toString().trim() ?? 'auto';
      final bool isAuto = languageSetting.isEmpty || languageSetting == 'auto';
      // Pass an empty list in auto mode so Apple Vision detects across all
      // system-supported languages rather than a hardcoded 5-language subset.
      final List<String> languages =
          isAuto
              ? const <String>[]
              : languageSetting
                  .split(',')
                  .map((String language) => language.trim())
                  .where((String language) => language.isNotEmpty)
                  .toList(growable: false);
      try {
        final Map<dynamic, dynamic>? response = await _channel.invokeMethod<
          Map<dynamic, dynamic>
        >('recognizeText', <String, dynamic>{
          'path': request.imagePath,
          'languages': languages,
          'automaticallyDetectsLanguage': isAuto,
          'recognitionLevel': 'accurate',
          'maxDimension': request.maxDimension,
        });
        context.cancellation.throwIfCancelled();
        if (response == null) {
          throw const EngineException(
            code: 'recognition_failed',
            message: 'Apple Vision returned no response.',
            engineId: 'apple-live-text-ocr',
          );
        }
        final List<RecognizedTextBlock> rawBlocks =
            (response['lines'] as List?)
                ?.whereType<Map>()
                .map(_blockFromJson)
                .toList(growable: false) ??
            const <RecognizedTextBlock>[];
        final List<RecognizedTextBlock> blocks = <RecognizedTextBlock>[];
        final Map<int, int> rawToKept = <int, int>{};
        for (int i = 0; i < rawBlocks.length; i++) {
          if (rawBlocks[i].text.trim().isNotEmpty) {
            rawToKept[i] = blocks.length;
            blocks.add(rawBlocks[i]);
          }
        }
        if (blocks.isEmpty) {
          throw const EngineException(
            code: 'no_text',
            message: 'Apple Vision recognized no text.',
            engineId: 'apple-live-text-ocr',
          );
        }
        final List<OcrLayoutBox> orderedBoxes = sortOcrReadingOrder(<OcrLayoutBox>[
          for (int i = 0; i < blocks.length; i++)
            OcrLayoutBox(
              sourceIndex: i,
              left: blocks[i].left,
              top: blocks[i].top,
              width: blocks[i].width,
              height: blocks[i].height,
            ),
        ]);
        final List<RecognizedTextBlock> sortedBlocks = orderedBoxes
            .map((OcrLayoutBox box) => blocks[box.sourceIndex])
            .toList(growable: false);
        final Map<int, int> keptToSorted = <int, int>{
          for (int sortedIdx = 0; sortedIdx < orderedBoxes.length; sortedIdx++)
            orderedBoxes[sortedIdx].sourceIndex: sortedIdx,
        };
        final List<RecognizedTextContainer> containers = <RecognizedTextContainer>[];
        for (final dynamic rawContainer in (response['containers'] as List? ?? const [])) {
          if (rawContainer is! Map) continue;
          final List<int> mappedIndices = <int>[];
          for (final dynamic rawIdx in (rawContainer['blockIndices'] as List? ?? const [])) {
            if (rawIdx is! num) continue;
            final int? keptIdx = rawToKept[rawIdx.toInt()];
            final int? sortedIdx = keptIdx == null ? null : keptToSorted[keptIdx];
            if (sortedIdx != null) mappedIndices.add(sortedIdx);
          }
          if (mappedIndices.isEmpty) continue;
          mappedIndices.sort();
          final double left = (rawContainer['left'] as num?)?.toDouble() ?? 0;
          final double top = (rawContainer['top'] as num?)?.toDouble() ?? 0;
          final double width = (rawContainer['width'] as num?)?.toDouble() ?? 0;
          final double height = (rawContainer['height'] as num?)?.toDouble() ?? 0;
          if (width <= 0 || height <= 0) continue;
          containers.add(
            RecognizedTextContainer(
              blockIndices: mappedIndices,
              left: left,
              top: top,
              width: width,
              height: height,
              confidence: (rawContainer['confidence'] as num?)?.toDouble() ?? 0,
            ),
          );
        }
        context.report(EngineTaskStage.finalizing, 0.98);
        return OcrResult(
          blocks: sortedBlocks,
          containers: containers,
          imageWidth: (response['width'] as num?)?.toInt(),
          imageHeight: (response['height'] as num?)?.toInt(),
        );
      } on PlatformException catch (error) {
        throw EngineException(
          code:
              error.code == 'OCR_FAILED'
                  ? 'recognition_failed'
                  : error.code.toLowerCase(),
          message: error.message ?? error.code,
          engineId: descriptor.id,
          cause: error,
        );
      }
    },
  );

  RecognizedTextBlock _blockFromJson(Map<dynamic, dynamic> raw) =>
      RecognizedTextBlock(
        text: raw['text'] as String? ?? '',
        confidence: (raw['confidence'] as num?)?.toDouble() ?? 0,
        left: (raw['left'] as num?)?.toDouble() ?? 0,
        top: (raw['top'] as num?)?.toDouble() ?? 0,
        width: (raw['width'] as num?)?.toDouble() ?? 0,
        height: (raw['height'] as num?)?.toDouble() ?? 0,
      );
}

class AppleTranslationEngine implements TranslationEngine {
  AppleTranslationEngine({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel(liveTextOcrChannelName);

  final MethodChannel _channel;

  @override
  final EngineDescriptor descriptor = const EngineDescriptor(
    id: 'apple-translation',
    kind: EngineKind.translation,
    displayName: 'Apple On-Device Translation',
    platforms: <EnginePlatform>{EnginePlatform.ios, EnginePlatform.macos},
  );

  @override
  bool get isReady => Platform.isIOS || Platform.isMacOS;

  @override
  EngineTask<TranslationResult> translate(
    TranslationEngineRequest request,
  ) => EngineTask<TranslationResult>.start(
    operation: (EngineTaskContext context) async {
      if (!isReady) {
        throw const EngineException(
          code: 'unsupported_platform',
          message: 'Apple Translation is available only on iOS/macOS.',
          engineId: 'apple-translation',
        );
      }
      final List<RecognizedTextGroup> groups = translationTextGroups(
        request.blocks,
        merge: request.mergeTextBlocks,
        containers: request.containers,
      );
      final List<String> groupSources = groups
          .map(
            (RecognizedTextGroup group) =>
                _groupSourceForApple(group, request.blocks),
          )
          .toList(growable: false);
      context.report(EngineTaskStage.processing, 0.1);
      try {
        final Map<dynamic, dynamic>? response = await _channel.invokeMethod<
          Map<dynamic, dynamic>
        >('translateText', <String, dynamic>{
          'lines': groupSources,
          'target': request.targetLanguage,
          'source': request.sourceLanguage,
        });
        context.cancellation.throwIfCancelled();
        final List<String> rawTranslatedGroups =
            (response?['lines'] as List?)
                ?.map((Object? line) => line?.toString() ?? '')
                .toList(growable: false) ??
            const <String>[];
        if (rawTranslatedGroups.isEmpty) {
          throw const EngineException(
            code: 'translation_failed',
            message: 'Apple Translation returned no lines.',
            engineId: 'apple-translation',
          );
        }
        final List<String> translatedGroups = <String>[
          for (int index = 0; index < rawTranslatedGroups.length; index++)
            sanitizeAppleTranslationOutput(
              rawTranslatedGroups[index],
              source: index < groupSources.length ? groupSources[index] : '',
            ),
        ];
        // Expand back into the ORIGINAL OCR-block order. Group creation order
        // is not necessarily block order when two side-by-side bubbles
        // interleave (for example [A1, B1, A2, B2] => groups [0, 2], [1, 3]).
        // Appending each group's lines would silently put B's translation on
        // A's box during embedding.
        final List<String> lines = expandGroupTranslationsToLines(
          blocks: request.blocks,
          groups: groups,
          groupTranslations: <String>[
            for (int index = 0; index < groups.length; index++)
              index < translatedGroups.length &&
                      translatedGroups[index].trim().isNotEmpty
                  ? translatedGroups[index]
                  : groupSources[index],
          ],
        );
        context.report(EngineTaskStage.finalizing, 0.98);
        return TranslationResult(
          translatedText: lines.join('\n'),
          lines: lines,
          groupTranslations: translatedGroups,
        );
      } on PlatformException catch (error) {
        final String code = switch (error.code) {
          'TRANSLATION_UNAVAILABLE' => 'translation_unavailable',
          'TRANSLATION_NOT_INSTALLED' => 'translation_not_installed',
          _ => 'translation_failed',
        };
        throw EngineException(
          code: code,
          message: error.message ?? error.code,
          engineId: descriptor.id,
          cause: error,
        );
      }
    },
  );

  /// Apple Translation handles a complete sentence much better than a list
  /// of OCR line fragments. Preserve the original block list for layout, but
  /// remove artificial line breaks in the source sent to Apple: Latin text
  /// needs spaces, while CJK text should remain contiguous.
  String _groupSourceForApple(
    RecognizedTextGroup group,
    List<RecognizedTextBlock> blocks,
  ) {
    final List<String> lines = group.blockIndices
        .map((int index) => blocks[index].text.trim())
        .where((String line) => line.isNotEmpty)
        .toList(growable: false);
    if (lines.isEmpty) {
      return '';
    }
    final bool hasCjk = RegExp(
      r'[\u3040-\u30ff\u3400-\u9fff]',
    ).hasMatch(lines.join());
    return hasCjk ? lines.join() : rejoinHyphenatedEnglishLines(lines);
  }
}

/// Joins English lines with spaces while reconnecting hyphenated line breaks
/// (e.g. `["CONGRATU-", "LATIONS"]` → `"CONGRATULATIONS"`), avoiding broken
/// words in Apple on-device Translation without altering real dashes.
String rejoinHyphenatedEnglishLines(List<String> lines) {
  final StringBuffer buffer = StringBuffer();
  for (int i = 0; i < lines.length; i++) {
    final String line = lines[i];
    if (i == 0) {
      buffer.write(line);
      continue;
    }
    final String prev = buffer.toString();
    final bool prevEndsWithWordHyphen =
        prev.length >= 2 &&
        (prev.endsWith('-') || prev.endsWith('\u00AD')) &&
        RegExp(r'[A-Za-z]$').hasMatch(prev[prev.length - 2]);
    final bool nextStartsWithLetter =
        line.isNotEmpty && RegExp(r'^[A-Za-z]').hasMatch(line);
    if (prevEndsWithWordHyphen && nextStartsWithLetter) {
      final String trimmedPrev = prev.substring(0, prev.length - 1);
      buffer
        ..clear()
        ..write(trimmedPrev)
        ..write(line);
    } else {
      buffer
        ..write(' ')
        ..write(line);
    }
  }
  return buffer.toString();
}

/// Collapses unintended back-to-back repetition in Apple on-device translation
/// output (e.g. `"你好！你好！"` or `"你好\n你好"`) when [source] itself is not
/// a doubled repeat.
String sanitizeAppleTranslationOutput(String raw, {String source = ''}) {
  String trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return trimmed;
  }
  trimmed = trimmed.replaceAll(RegExp(r'\n\s*\n+'), '\n');
  trimmed = trimmed.replaceAll('\uFFFD', '');
  trimmed = trimmed.replaceAll(RegExp(r'[・•·.…]{3,}'), '……');
  trimmed = trimmed.replaceAllMapped(
    RegExp(r'([。！？])・+'),
    (Match m) => m.group(1)!,
  );
  trimmed = trimmed.replaceAll(RegExp(r'……+'), '……');
  trimmed = trimmed.replaceAllMapped(
    RegExp(r'([。！？，：；、」』）]) +'),
    (Match m) => m.group(1)!,
  );
  trimmed = trimmed.replaceAllMapped(
    RegExp(r' +([。！？，：；、」』）])'),
    (Match m) => m.group(1)!,
  );
  if (trimmed.length < 4) {
    return trimmed;
  }
  if (_hasDoubledRepeat(source.trim())) {
    return trimmed;
  }
  final List<String> nonEmptyLines = trimmed
      .split(RegExp(r'\r?\n'))
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .toList(growable: false);
  if (nonEmptyLines.length >= 2) {
    final String first = nonEmptyLines.first;
    if (first.length >= 2 &&
        nonEmptyLines.every((String line) => line == first)) {
      return first;
    }
  }
  return _collapseExactRepeat(trimmed) ?? trimmed;
}

bool _hasDoubledRepeat(String text) {
  if (text.length < 4) {
    return false;
  }
  final List<String> nonEmptyLines = text
      .split(RegExp(r'\r?\n'))
      .map((String line) => line.trim())
      .where((String line) => line.isNotEmpty)
      .toList(growable: false);
  if (nonEmptyLines.length >= 2 &&
      nonEmptyLines.first.length >= 2 &&
      nonEmptyLines.every((String line) => line == nonEmptyLines.first)) {
    return true;
  }
  return _collapseExactRepeat(text) != null;
}

String? _collapseExactRepeat(String text) {
  final List<int> runes = text.runes.toList(growable: false);
  final int n = runes.length;
  for (final int k in const <int>[2, 3]) {
    if (n >= k * 2 && n % k == 0) {
      final int partLen = n ~/ k;
      final String first = String.fromCharCodes(runes.sublist(0, partLen)).trim();
      if (first.length >= 2) {
        bool allMatch = true;
        for (int copy = 1; copy < k; copy++) {
          final String slice = String.fromCharCodes(
            runes.sublist(copy * partLen, (copy + 1) * partLen),
          ).trim();
          if (slice != first) {
            allMatch = false;
            break;
          }
        }
        if (allMatch) {
          return first;
        }
      }
    }
  }
  final int mid = n ~/ 2;
  for (int delta = -2; delta <= 2; delta++) {
    final int splitIdx = mid + delta;
    if (splitIdx <= 1 || splitIdx >= n - 1) {
      continue;
    }
    final String left = String.fromCharCodes(runes.sublist(0, splitIdx)).trim();
    final String right = String.fromCharCodes(runes.sublist(splitIdx)).trim();
    if (left.length >= 2 && left == right) {
      return left;
    }
  }
  return null;
}
