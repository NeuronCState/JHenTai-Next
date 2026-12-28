import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/engine/llama_cpp_ffi_engine.dart';
import 'package:jhentai/src/service/engine/llama_server_translation_engine.dart';
import 'package:jhentai/src/service/engine/local_translation_prompt.dart';
import 'package:lib_llama_cpp/lib_llama_cpp.dart';

void main() {
  group('recommendedLlamaServerParallelSlots', () {
    test('uses 2 slots on <8 cores and 4 slots on >=8 cores', () {
      expect(recommendedLlamaServerParallelSlots(processorCount: 4), 2);
      expect(recommendedLlamaServerParallelSlots(processorCount: 6), 2);
      expect(recommendedLlamaServerParallelSlots(processorCount: 8), 4);
      expect(recommendedLlamaServerParallelSlots(processorCount: 12), 4);
    });
  });

  group('buildLlamaServerLaunchArguments', () {
    test('emits tuned GPU, Flash Attention, Q8_0 KV cache, and batching flags', () {
      final List<String> args = buildLlamaServerLaunchArguments(
        modelPath: '/models/qwen.gguf',
        port: 12345,
        mmprojPath: '/models/mmproj.gguf',
        parallelSlots: 4,
        optimized: true,
        deviceArguments: const <String>['--device', 'CUDA0'],
      );

      expect(args, containsAllInOrder(<String>['-m', '/models/qwen.gguf']));
      expect(args, containsAllInOrder(<String>['--host', '127.0.0.1']));
      expect(args, containsAllInOrder(<String>['--port', '12345']));
      expect(args, containsAllInOrder(<String>['-ngl', '99']));
      expect(args, containsAllInOrder(<String>['-fa', 'on']));
      expect(args, containsAllInOrder(<String>['-ctk', 'q8_0']));
      expect(args, containsAllInOrder(<String>['-ctv', 'q8_0']));
      expect(args, containsAllInOrder(<String>['-c', '32768']));
      expect(args, containsAllInOrder(<String>['-b', '2048']));
      expect(args, containsAllInOrder(<String>['-ub', '512']));
      expect(args, contains('--cont-batching'));
      expect(args, containsAllInOrder(<String>['--parallel', '4']));
      expect(args, containsAllInOrder(<String>['--mmproj', '/models/mmproj.gguf']));
      expect(args, containsAllInOrder(<String>['--device', 'CUDA0']));
    });

    test('omits -ngl 99 on CPU retry arguments', () {
      final List<String> argsNone = buildLlamaServerLaunchArguments(
        modelPath: '/models/qwen.gguf',
        port: 12345,
        parallelSlots: 2,
        optimized: true,
        deviceArguments: const <String>['--device', 'none'],
      );
      expect(argsNone, isNot(contains('-ngl')));
      expect(argsNone, containsAllInOrder(<String>['--device', 'none']));

      final List<String> argsZero = buildLlamaServerLaunchArguments(
        modelPath: '/models/qwen.gguf',
        port: 12345,
        parallelSlots: 2,
        optimized: true,
        deviceArguments: const <String>['-ngl', '0'],
      );
      expect(argsZero, isNot(contains('99')));
      expect(argsZero, containsAllInOrder(<String>['-ngl', '0']));
    });

    test('emits minimal compatible flags when optimized is false', () {
      final List<String> args = buildLlamaServerLaunchArguments(
        modelPath: '/models/qwen.gguf',
        port: 12345,
        parallelSlots: 2,
        optimized: false,
      );

      expect(args, isNot(contains('-fa')));
      expect(args, isNot(contains('-ctk')));
      expect(args, isNot(contains('--cont-batching')));
      expect(args, containsAllInOrder(<String>['--parallel', '2']));
    });
  });

  group('LibLlamaCppRuntime tuned config', () {
    test('passes 4K/8K ctx, batch, Flash Attention, and Q8_0 KV cache flags', () async {
      LlamaModelConfig? captured;
      final LibLlamaCppRuntime runtime = LibLlamaCppRuntime(
        runnerOverride: ({
          required LlamaModelConfig config,
          required Object input,
          required String instruction,
          required int maxOutputTokens,
        }) async {
          captured = config;
          return '1: 你好';
        },
      );

      final String out = await runtime.generate(
        modelPath: '/models/qwen.gguf',
        instruction: 'Translate',
        prompt: '1: Hello',
        maxOutputTokens: 128,
      );

      expect(out, '1: 你好');
      expect(captured, isNotNull);
      final bool isMobile = Platform.isAndroid || Platform.isIOS;
      expect(captured!.modelPath, '/models/qwen.gguf');
      expect(captured!.contextSize, isMobile ? 4096 : 8192);
      expect(captured!.batchSize, isMobile ? 512 : 2048);
      expect(captured!.microBatchSize, isMobile ? 256 : 512);
      expect(captured!.flashAttention, 1);
      expect(captured!.cacheTypeK, 8);
      expect(captured!.cacheTypeV, 8);
    });
  });

  group('Qwen thinking and chat template wrapping', () {
    test('wrapChatTemplate: false returns clean prompt without ChatML tags', () {
      final LocalTranslationPrompt prompt = buildLocalTranslationPrompt(
        const <RecognizedTextBlock>[
          RecognizedTextBlock(
            text: 'Hello',
            confidence: 0.99,
            left: 0,
            top: 0,
            width: 100,
            height: 20,
          ),
        ],
        '简体中文',
        modelId: 'qwen3.5-0.8b-q4-k-m',
        wrapChatTemplate: false,
      );
      expect(prompt.instruction, isNotEmpty);
      expect(prompt.prompt, isNot(contains('<|im_start|>')));
      expect(prompt.prompt, isNot(contains('<think>')));
    });

    test('buildRawModelChatPrompt matches Qwen enable_thinking=false format', () {
      final String? off = buildRawModelChatPrompt(
        modelId: 'qwen3.5-0.8b',
        instruction: 'Translate cleanly.',
        prompt: '1: Hello',
        enableThinking: false,
      );
      expect(
        off,
        '<|im_start|>system\nTranslate cleanly.<|im_end|>\n'
        '<|im_start|>user\n1: Hello<|im_end|>\n'
        '<|im_start|>assistant\n<think>\n\n</think>\n\n',
      );

      final String? on = buildRawModelChatPrompt(
        modelId: 'qwen3.5-0.8b',
        instruction: 'Translate cleanly.',
        prompt: '1: Hello',
        enableThinking: true,
      );
      expect(
        on,
        '<|im_start|>system\nTranslate cleanly.<|im_end|>\n'
        '<|im_start|>user\n1: Hello<|im_end|>\n'
        '<|im_start|>assistant\n',
      );
    });
  });
}
