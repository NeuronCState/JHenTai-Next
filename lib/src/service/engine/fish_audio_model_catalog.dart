import 'fish_audio_host_probe.dart';

// Order matters: recommendations sort by index, so append only.
enum FishAudioGeneration { fishAudio3, fishAudio2, ming3 }

enum FishAudioRuntimeKind { mlxAudio, sglangOmni, fishSpeech, audioCpp }

/// Describes a Fish Audio 3 (Drama 3) or Fish Audio 2 (S2-Pro) model
/// repository hosted on Hugging Face / domestic mirror (`hf-mirror.com`).
/// Ming 3.0 TTS variants (desktop only) use the same descriptor.
class FishAudioModelDescriptor {
  const FishAudioModelDescriptor({
    required this.id,
    required this.displayName,
    required this.generation,
    required this.quantization,
    required this.runtimeKind,
    required this.repoId,
    required this.estimatedSizeBytes,
    required this.sizeLabel,
    required this.minRamBytes,
    this.minVramBytes,
    required this.supportedOs,
    this.requiresAppleSilicon = false,
    required this.description,
    required this.recommendedCommandTemplate,
    this.repoSubfolder,
    this.includeFiles,
  });

  static const String modelScopeHost = 'modelscope.cn';
  static const String domesticMirrorHost = 'hf-mirror.com';
  static const String upstreamHost = 'huggingface.co';

  final String id;
  final String displayName;
  final FishAudioGeneration generation;
  final String quantization;
  final FishAudioRuntimeKind runtimeKind;
  final String repoId;
  final int estimatedSizeBytes;
  final String sizeLabel;
  final int minRamBytes;
  final int? minVramBytes;
  final Set<FishAudioHostOs> supportedOs;
  final bool requiresAppleSilicon;
  final String description;

  /// Command template containing `{modelDir}` and `{port}` placeholders.
  final String recommendedCommandTemplate;

  /// When set, only this repository folder is downloaded; the folder prefix is
  /// stripped locally.
  final String? repoSubfolder;

  /// When set, only these files (relative to [repoSubfolder]) are downloaded.
  final Set<String>? includeFiles;

  String get mirrorTreeApiUrl =>
      'https://$domesticMirrorHost/api/models/$repoId/tree/main?recursive=true';

  String get upstreamTreeApiUrl =>
      'https://$upstreamHost/api/models/$repoId/tree/main?recursive=true';

  String get generationBadge => switch (generation) {
    FishAudioGeneration.fishAudio3 => 'Fish Audio 3',
    FishAudioGeneration.fishAudio2 => 'Fish Audio 2',
    FishAudioGeneration.ming3 => 'Ming 3.0',
  };

  String get runtimeLabel => switch (runtimeKind) {
    FishAudioRuntimeKind.mlxAudio => 'mlx-audio',
    FishAudioRuntimeKind.sglangOmni => 'SGLang-Omni',
    FishAudioRuntimeKind.fishSpeech => 'fish-speech',
    FishAudioRuntimeKind.audioCpp => 'audio.cpp',
  };

  String resolveFileUrl(
    String filePath, {
    required bool useMirror,
    String? baseUrlOverride,
  }) {
    final String encodedPath = filePath
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
    final String base =
        baseUrlOverride ??
        'https://${useMirror ? domesticMirrorHost : upstreamHost}';
    return '$base/$repoId/resolve/main/$encodedPath?download=true';
  }

  String resolveTreeApiUrl({
    required bool useMirror,
    String? baseUrlOverride,
  }) {
    final String base =
        baseUrlOverride ??
        'https://${useMirror ? domesticMirrorHost : upstreamHost}';
    return '$base/api/models/$repoId/tree/main?recursive=true';
  }

  String resolveModelScopeTreeApiUrl({String? baseUrlOverride}) {
    final String base = baseUrlOverride ?? 'https://$modelScopeHost';
    return '$base/api/v1/models/$repoId/repo/files?Recursive=true';
  }

  String resolveModelScopeFileUrl(
    String filePath, {
    String? baseUrlOverride,
  }) {
    final String encodedPath = filePath
        .split('/')
        .map(Uri.encodeComponent)
        .join('/');
    final String base = baseUrlOverride ?? 'https://$modelScopeHost';
    return '$base/models/$repoId/resolve/master/$encodedPath';
  }

  String buildLaunchCommand({required String modelDir, int port = 8080}) =>
      recommendedCommandTemplate
          .replaceAll('{modelDir}', modelDir)
          .replaceAll('{port}', port.toString());
}

class FishAudioModelRecommendation {
  const FishAudioModelRecommendation({
    required this.model,
    required this.isRecommended,
    required this.reasonKey,
    required this.reasonText,
    required this.hasEnoughDisk,
    required this.hasEnoughMemory,
    required this.isCompatibleOs,
  });

  final FishAudioModelDescriptor model;
  final bool isRecommended;
  final String reasonKey;
  final String reasonText;
  final bool hasEnoughDisk;
  final bool hasEnoughMemory;
  final bool isCompatibleOs;
}

class FishAudioEvaluationResult {
  const FishAudioEvaluationResult({
    required this.recommended,
    required this.all,
  });

  final List<FishAudioModelRecommendation> recommended;
  final List<FishAudioModelRecommendation> all;
}

class FishAudioModelCatalog {
  static const int _gib = 1024 * 1024 * 1024;
  static const int _diskReserveBytes = 1 * _gib;

  static const List<FishAudioModelDescriptor> models =
      <FishAudioModelDescriptor>[
        FishAudioModelDescriptor(
          id: 'fish-drama-3-mlx-4bit',
          displayName: 'Fish Audio 3 (Drama 3) · MLX 4-bit',
          generation: FishAudioGeneration.fishAudio3,
          quantization: 'MLX 4-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'mlx-community/fish-audio-drama-3-4bit',
          estimatedSizeBytes: 22 * _gib,
          sizeLabel: '~22 GB',
          minRamBytes: 32 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description:
              'Apple Silicon 推荐主力版，支持多角色与自然语言导演指令，峰值内存约 26 GB。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --model "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-drama-3-mlx-3bit',
          displayName: 'Fish Audio 3 (Drama 3) · MLX 3-bit',
          generation: FishAudioGeneration.fishAudio3,
          quantization: 'MLX 3-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'mlx-community/fish-audio-drama-3-3bit',
          estimatedSizeBytes: 17 * _gib,
          sizeLabel: '~17 GB',
          minRamBytes: 24 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '适合 24 GB 统一内存 Mac 的更轻量 Drama 3 MLX 量化版。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --model "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-drama-3-mlx-8bit',
          displayName: 'Fish Audio 3 (Drama 3) · MLX 8-bit',
          generation: FishAudioGeneration.fishAudio3,
          quantization: 'MLX 8-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'mlx-community/fish-audio-drama-3-8bit',
          estimatedSizeBytes: 40 * _gib,
          sizeLabel: '~40 GB',
          minRamBytes: 64 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '高内存 Apple Silicon Mac (64 GB+) 适用的高精度 Drama 3。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --model "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-drama-3-int4',
          displayName: 'Fish Audio 3 (Drama 3) · INT4 (W4A16)',
          generation: FishAudioGeneration.fishAudio3,
          quantization: 'INT4 (W4A16)',
          runtimeKind: FishAudioRuntimeKind.sglangOmni,
          repoId: 'fishaudio/drama-3-int4',
          estimatedSizeBytes: 22 * _gib,
          sizeLabel: '~22 GB',
          minRamBytes: 32 * _gib,
          minVramBytes: 24 * _gib,
          supportedOs: <FishAudioHostOs>{
            FishAudioHostOs.windows,
            FishAudioHostOs.linux,
          },
          description: '官方 W4A16 混合量化，仅量化路由专家，音质接近 FP8，适合 24 GB+ 显卡。',
          recommendedCommandTemplate:
              'python -m sglang_omni.launch_server --model-path "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-drama-3-fp8',
          displayName: 'Fish Audio 3 (Drama 3) · FP8',
          generation: FishAudioGeneration.fishAudio3,
          quantization: 'FP8',
          runtimeKind: FishAudioRuntimeKind.sglangOmni,
          repoId: 'fishaudio/drama-3',
          estimatedSizeBytes: 41 * _gib,
          sizeLabel: '~41 GB',
          minRamBytes: 48 * _gib,
          minVramBytes: 48 * _gib,
          supportedOs: <FishAudioHostOs>{
            FishAudioHostOs.windows,
            FishAudioHostOs.linux,
          },
          description: '官方原版 Block-FP8 MoE 权重，适合 48 GB+ 专业卡或双卡工作站。',
          recommendedCommandTemplate:
              'python -m sglang_omni.launch_server --model-path "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-s2-pro-mlx-8bit',
          displayName: 'Fish Audio 2 (S2-Pro) · MLX 8-bit',
          generation: FishAudioGeneration.fishAudio2,
          quantization: 'MLX 8-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'mlx-community/fish-audio-s2-pro-8bit',
          estimatedSizeBytes: 5 * _gib,
          sizeLabel: '~5 GB',
          minRamBytes: 8 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '轻量高速的 Fish Audio 2 MLX 8-bit（ModelScope 可直连），适合 8 GB+ Apple Silicon。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --model "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-s2-pro-mlx-bf16',
          displayName: 'Fish Audio 2 (S2-Pro) · MLX BF16',
          generation: FishAudioGeneration.fishAudio2,
          quantization: 'MLX BF16',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'mlx-community/fish-audio-s2-pro-bf16',
          estimatedSizeBytes: 10 * _gib,
          sizeLabel: '~10 GB',
          minRamBytes: 16 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '无损 BF16 的 Fish Audio 2 MLX 版本（ModelScope 可直连），适合 16 GB+ Apple Silicon。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --model "{modelDir}" --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'fish-s2-pro-bf16',
          displayName: 'Fish Audio 2 (S2-Pro) · BF16',
          generation: FishAudioGeneration.fishAudio2,
          quantization: 'BF16',
          runtimeKind: FishAudioRuntimeKind.fishSpeech,
          repoId: 'fishaudio/s2-pro',
          estimatedSizeBytes: 9 * _gib,
          sizeLabel: '~9 GB',
          minRamBytes: 12 * _gib,
          minVramBytes: 12 * _gib,
          supportedOs: <FishAudioHostOs>{
            FishAudioHostOs.windows,
            FishAudioHostOs.linux,
            FishAudioHostOs.macos,
          },
          description: '跨平台 Fish Audio 2 原版权重，12–16 GB 显卡即可流畅运行。',
          recommendedCommandTemplate:
              'python -m tools.api_server --llama-checkpoint-path "{modelDir}" --listen 127.0.0.1:{port}',
        ),
        FishAudioModelDescriptor(
          id: 'ming3-tts-0.5b-mlx-8bit',
          displayName: 'Ming 3.0 TTS 0.5B · MLX 8-bit',
          generation: FishAudioGeneration.ming3,
          quantization: 'MLX 8-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          // Same weights as moonbox-dev, but also published on ModelScope.
          repoId: 'mlx-community/Ming-3.0-tts-0.5B-8bit',
          estimatedSizeBytes: 1500000000,
          sizeLabel: '~1.5 GB',
          minRamBytes: 8 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '轻量 Ming 3.0 语音模型，适合 8 GB+ Apple Silicon。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --host 127.0.0.1 --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'ming3-tts-0.5b-mlx-4bit',
          displayName: 'Ming 3.0 TTS 0.5B · MLX 4-bit',
          generation: FishAudioGeneration.ming3,
          quantization: 'MLX 4-bit',
          runtimeKind: FishAudioRuntimeKind.mlxAudio,
          repoId: 'moonbox-dev/Ming-3.0-tts-0.5B-MLX',
          repoSubfolder: '4bit',
          estimatedSizeBytes: 900000000,
          sizeLabel: '~0.9 GB',
          minRamBytes: 8 * _gib,
          supportedOs: <FishAudioHostOs>{FishAudioHostOs.macos},
          requiresAppleSilicon: true,
          description: '实验版：体积最小，但中文错误率较高，且 ModelScope 没有，需从 Hugging Face 镜像下载。',
          recommendedCommandTemplate:
              'python -m mlx_audio.server --host 127.0.0.1 --port {port}',
        ),
        FishAudioModelDescriptor(
          id: 'ming3-tts-0.5b-gguf-q8',
          displayName: 'Ming 3.0 TTS 0.5B · GGUF Q8',
          generation: FishAudioGeneration.ming3,
          quantization: 'GGUF Q8_0',
          runtimeKind: FishAudioRuntimeKind.audioCpp,
          repoId: 'audio-cpp/Ming-3.0-TTS-0.5B-GGUF',
          includeFiles: <String>{'ming-3.0-tts-0.5b-q8_0.gguf'},
          estimatedSizeBytes: 1740000000,
          sizeLabel: '~1.7 GB',
          minRamBytes: 8 * _gib,
          supportedOs: <FishAudioHostOs>{
            FishAudioHostOs.windows,
            FishAudioHostOs.linux,
          },
          description: '轻量 Ming 3.0 语音模型，支持各品牌显卡（Vulkan）和 CPU。',
          recommendedCommandTemplate:
              'audiocpp_server --config "{modelDir}/server.json"',
        ),
      ];

  static FishAudioModelDescriptor? find(String id) {
    for (final FishAudioModelDescriptor model in models) {
      if (model.id == id) return model;
    }
    return null;
  }

  static FishAudioEvaluationResult evaluateForHost(
    FishAudioHostEnvironment env,
  ) {
    final bool isAppleMac =
        env.os == FishAudioHostOs.macos && env.isAppleSilicon;
    final bool isWinOrLinux =
        env.os == FishAudioHostOs.windows || env.os == FishAudioHostOs.linux;

    final List<FishAudioModelRecommendation> all =
        <FishAudioModelRecommendation>[];

    for (final FishAudioModelDescriptor model in models) {
      final bool isCompatibleOs =
          model.supportedOs.contains(env.os) &&
          (!model.requiresAppleSilicon || env.isAppleSilicon);
      final bool hasEnoughDisk =
          env.freeDiskBytes == null ||
          env.freeDiskBytes! >= model.estimatedSizeBytes + _diskReserveBytes;
      final bool hasEnoughMemory = _checkMemory(model, env);

      bool isRec = false;
      String reasonKey = 'not_recommended';
      String reasonText = '不匹配当前系统';

      if (model.id == 'ming3-tts-0.5b-mlx-4bit' && isCompatibleOs) {
        reasonKey = 'experimental';
        reasonText = '实验版，中文错误率较高';
      } else if (isAppleMac &&
          model.runtimeKind == FishAudioRuntimeKind.mlxAudio) {
        if (hasEnoughMemory && hasEnoughDisk) {
          isRec = true;
          reasonKey = 'mlx_match';
          reasonText = '匹配 Apple Silicon MLX';
        } else if (!hasEnoughMemory) {
          reasonKey = 'low_memory';
          reasonText = '内存可能不足';
        } else if (!hasEnoughDisk) {
          reasonKey = 'low_disk';
          reasonText = '可用存储不足';
        }
      } else if (isWinOrLinux &&
          model.runtimeKind != FishAudioRuntimeKind.mlxAudio &&
          isCompatibleOs) {
        if (hasEnoughMemory && hasEnoughDisk) {
          isRec = true;
          reasonKey = 'gpu_match';
          reasonText =
              model.generation == FishAudioGeneration.ming3
                  ? '轻量推荐（无需独显）'
                  : model.id == 'fish-drama-3-int4'
                  ? 'Windows/Linux 推荐 INT4'
                  : model.id == 'fish-drama-3-fp8'
                  ? '大显存推荐 FP8'
                  : '轻量兼容推荐';
        } else if (!hasEnoughMemory) {
          reasonKey = 'low_memory';
          reasonText = '显存/内存可能不足';
        } else if (!hasEnoughDisk) {
          reasonKey = 'low_disk';
          reasonText = '可用存储不足';
        }
      } else if (!isAppleMac && !isWinOrLinux && isCompatibleOs) {
        if (model.id == 'fish-s2-pro-bf16') {
          isRec = true;
          reasonKey = 'fallback';
          reasonText = '跨平台兼容推荐';
        } else {
          reasonKey = 'non_mlx';
          reasonText = '通用备选';
        }
      } else if (!isCompatibleOs) {
        reasonKey = 'os_mismatch';
        reasonText =
            model.requiresAppleSilicon ? '仅 Apple Silicon MLX' : '适用于其他系统';
      } else {
        reasonKey = 'alternative';
        reasonText = '备选模型';
      }

      all.add(
        FishAudioModelRecommendation(
          model: model,
          isRecommended: isRec,
          reasonKey: reasonKey,
          reasonText: reasonText,
          hasEnoughDisk: hasEnoughDisk,
          hasEnoughMemory: hasEnoughMemory,
          isCompatibleOs: isCompatibleOs,
        ),
      );
    }

    List<FishAudioModelRecommendation> recommended = all
        .where((FishAudioModelRecommendation item) => item.isRecommended)
        .toList(growable: true);

    // Ensure supported hosts always see a concrete fallback recommendation.
    if (recommended.isEmpty) {
      final String fallbackId =
          isAppleMac ? 'fish-s2-pro-mlx-8bit' : 'fish-s2-pro-bf16';
      final int idx = all.indexWhere(
        (FishAudioModelRecommendation item) => item.model.id == fallbackId,
      );
      if (idx >= 0) {
        final FishAudioModelRecommendation base = all[idx];
        final FishAudioModelRecommendation promoted =
            FishAudioModelRecommendation(
              model: base.model,
              isRecommended: true,
              reasonKey: base.hasEnoughDisk ? 'fallback' : 'low_disk',
              reasonText: base.hasEnoughDisk ? '默认轻量推荐' : '最轻量推荐（存储空间偏紧）',
              hasEnoughDisk: base.hasEnoughDisk,
              hasEnoughMemory: base.hasEnoughMemory,
              isCompatibleOs: base.isCompatibleOs,
            );
        all[idx] = promoted;
        recommended = <FishAudioModelRecommendation>[promoted];
      }
    }

    // Prefer Fish Audio 3 first, then lighter Fish Audio 2 variants. Hosts with
    // 16 GB or less list Ming first.
    final bool preferMing =
        env.totalRamBytes != null && env.totalRamBytes! <= 17 * _gib;
    recommended.sort((a, b) {
      final bool aMing = a.model.generation == FishAudioGeneration.ming3;
      final bool bMing = b.model.generation == FishAudioGeneration.ming3;
      if (preferMing && aMing != bMing) return aMing ? -1 : 1;
      final int genCmp = a.model.generation.index.compareTo(
        b.model.generation.index,
      );
      if (genCmp != 0) return genCmp;
      return b.model.estimatedSizeBytes.compareTo(a.model.estimatedSizeBytes);
    });

    return FishAudioEvaluationResult(
      recommended: List<FishAudioModelRecommendation>.unmodifiable(recommended),
      all: List<FishAudioModelRecommendation>.unmodifiable(all),
    );
  }

  static bool _checkMemory(
    FishAudioModelDescriptor model,
    FishAudioHostEnvironment env,
  ) {
    // Allow 10% tolerance for OS-reserved unified/physical memory.
    const double tolerance = 0.90;
    if (env.os == FishAudioHostOs.macos && env.isAppleSilicon) {
      if (env.totalRamBytes == null) return true;
      return env.totalRamBytes! >= (model.minRamBytes * tolerance).round();
    }
    if (model.minVramBytes != null && env.vramBytes != null) {
      return env.vramBytes! >= (model.minVramBytes! * tolerance).round();
    }
    if (env.totalRamBytes != null) {
      return env.totalRamBytes! >= (model.minRamBytes * tolerance).round();
    }
    // When hardware telemetry is unavailable, treat S2-Pro as safe and
    // Drama 3 as conservatively needing explicit user choice.
    return model.generation != FishAudioGeneration.fishAudio3;
  }
}
