import 'dart:io';

import 'package:lib_llama_cpp/lib_llama_cpp.dart';
import 'package:lib_llama_cpp_platform_interface/lib_llama_cpp_platform_interface.dart';
import 'package:test/test.dart';

import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/engine/gguf_model_store.dart';
import 'package:jhentai/src/service/engine/llama_cpp_ffi_engine.dart';
import 'package:jhentai/src/service/engine/local_translation_model_catalog.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

class _CpuPlatform extends LibLlamaCppPlatform {
  @override
  Future<LlamaCppLibraryDescriptor> resolveLibrary({
    LlamaCppLibraryRequest request = const LlamaCppLibraryRequest(),
  }) async {
    return const LlamaCppLibraryDescriptor(
      resolution: LlamaCppLibraryResolution.lookupName,
      lookupName: 'lib_llama_cpp_test.so',
      capabilities: <LlamaCppLibraryCapability>{LlamaCppLibraryCapability.cpu},
    );
  }
}

class _GpuPlatform extends LibLlamaCppPlatform {
  @override
  Future<LlamaCppLibraryDescriptor> resolveLibrary({
    LlamaCppLibraryRequest request = const LlamaCppLibraryRequest(),
  }) async {
    return const LlamaCppLibraryDescriptor(
      resolution: LlamaCppLibraryResolution.lookupName,
      lookupName: 'lib_llama_cpp_gpu.so',
      capabilities: <LlamaCppLibraryCapability>{
        LlamaCppLibraryCapability.cpu,
        LlamaCppLibraryCapability.vulkan,
      },
    );
  }
}

class _FailingPlatform extends LibLlamaCppPlatform {
  @override
  Future<LlamaCppLibraryDescriptor> resolveLibrary({
    LlamaCppLibraryRequest request = const LlamaCppLibraryRequest(),
  }) {
    throw UnsupportedError('native library missing');
  }
}

void main() {
  test('native runtime is ready only after a CPU library resolves', () async {
    final LibLlamaCppRuntime runtime = LibLlamaCppRuntime(
      platform: _CpuPlatform(),
    );

    expect(runtime.isAvailable, isFalse);
    expect(await runtime.ensureAvailable(), isTrue);
    expect(runtime.isAvailable, isTrue);
  });

  test('native runtime does not report ready when resolution fails', () async {
    final LibLlamaCppRuntime runtime = LibLlamaCppRuntime(
      platform: _FailingPlatform(),
    );

    expect(await runtime.ensureAvailable(), isFalse);
    expect(runtime.isAvailable, isFalse);
  });

  test(
    'GPU-capable runtime offloads layers and falls back to CPU on failure',
    () async {
      final List<int?> observedGpuLayers = <int?>[];
      final List<bool> observedMmprojGpu = <bool>[];
      final LibLlamaCppRuntime runtime = LibLlamaCppRuntime(
        platform: _GpuPlatform(),
        runnerOverride: ({
          required LlamaModelConfig config,
          required Object input,
          required String instruction,
          required int maxOutputTokens,
        }) async {
          observedGpuLayers.add(config.gpuLayerCount);
          observedMmprojGpu.add(config.mmprojUseGpu);
          if ((config.gpuLayerCount ?? 0) > 0) {
            throw StateError('GPU offload out of memory');
          }
          return '1: cpu fallback ok';
        },
      );

      expect(await runtime.ensureAvailable(), isTrue);
      final String output = await runtime.generate(
        modelPath: '/tmp/model.gguf',
        mmprojPath: '/tmp/mmproj.gguf',
        instruction: 'translate',
        prompt: '1: hello',
        maxOutputTokens: 128,
      );

      expect(output, '1: cpu fallback ok');
      expect(observedGpuLayers, <int?>[99, 0]);
      expect(observedMmprojGpu, <bool>[true, false]);
    },
  );

  test('evaluateModelMemoryGuard blocks oversized models on low-RAM mobile', () {
    final ModelDescriptor model4b =
        LocalTranslationModelCatalog()
            .find('qwen35-4b-hauhaucs-aggressive-q4-k-m')!;
    final ModelDescriptor model08b =
        LocalTranslationModelCatalog().find('qwen35-0.8b-q4-k-m')!;

    // 4 GB phone cannot safely run 4B+mmproj (recommends 8 GB), but can run 0.8B.
    const int fourGb = 4 * 1024 * 1024 * 1024;
    expect(
      evaluateModelMemoryGuard(model4b, deviceRamBytes: fourGb, isMobile: true),
      isNotNull,
    );
    expect(
      evaluateModelMemoryGuard(model08b, deviceRamBytes: fourGb, isMobile: true),
      isNull,
    );
    // Desktop skips the mobile RAM hard block.
    expect(
      evaluateModelMemoryGuard(model4b, deviceRamBytes: fourGb, isMobile: false),
      isNull,
    );
  });

  test('engine fails fast on mobile when device RAM is below threshold', () async {
    final Directory tempDir = await Directory.systemTemp.createTemp(
      'jhentai_ram_guard_',
    );
    addTearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });
    final GgufModelStore store = GgufModelStore(rootDirectory: tempDir);
    final ModelDescriptor model4b =
        LocalTranslationModelCatalog()
            .find('qwen35-4b-hauhaucs-aggressive-q4-k-m')!;
    final Directory modelDir = Directory('${tempDir.path}/${model4b.id}');
    await modelDir.create(recursive: true);
    final List<Map<String, Object>> savedFiles = <Map<String, Object>>[];
    for (final ModelArtifactDescriptor artifact in model4b.artifacts) {
      await File('${modelDir.path}/${artifact.fileName}').writeAsBytes(<int>[1, 2, 3]);
      savedFiles.add(<String, Object>{'id': artifact.id, 'sizeBytes': 3});
    }
    await File('${modelDir.path}/install.json').writeAsString(
      '{"fingerprint":"${model4b.fingerprint}","files":${savedFiles.map((m) => '{"id":"${m['id']}","sizeBytes":${m['sizeBytes']}}').toList()}}',
    );

    final ImageTranslationSetting setting = ImageTranslationSetting();
    setting.localModelId.value = model4b.id;

    final LlamaCppFfiTranslationEngine engine = LlamaCppFfiTranslationEngine(
      setting: setting,
      store: store,
      runtime: LibLlamaCppRuntime(platform: _CpuPlatform()),
      deviceRamBytesProvider: () async => 4 * 1024 * 1024 * 1024,
      isMobileOverride: true,
    );

    await expectLater(
      engine
          .translate(
            const TranslationEngineRequest(
              blocks: <RecognizedTextBlock>[],
              targetLanguage: '简体中文',
            ),
          )
          .future,
      throwsA(
        isA<EngineException>().having(
          (EngineException e) => e.code,
          'code',
          'insufficient_device_memory',
        ),
      ),
    );
  });

  test('local GGUF adapter exposes one contract on every native target', () {
    final LlamaCppFfiTranslationEngine engine = LlamaCppFfiTranslationEngine();

    expect(
      engine.descriptor.platforms,
      containsAll(<EnginePlatform>{
        EnginePlatform.android,
        EnginePlatform.ios,
        EnginePlatform.linux,
        EnginePlatform.macos,
        EnginePlatform.windows,
      }),
    );
  });
}
