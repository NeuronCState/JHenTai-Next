import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/llama_cpp_ffi_engine.dart';
import 'package:jhentai/src/service/engine/llama_server_translation_engine.dart';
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
      expect(args, containsAllInOrder(<String>['-c', '16384']));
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

  group('LibLlamaCppRuntime config', () {
    test('passes contextSize and modelPath to runner config', () async {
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
      expect(captured!.contextSize, isMobile ? 2048 : 4096);
    });
  });
}
