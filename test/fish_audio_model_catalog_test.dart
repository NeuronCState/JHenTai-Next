import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/fish_audio_host_probe.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';

const int _gib = 1024 * 1024 * 1024;

void main() {
  test('catalog includes both Fish Audio 3 and Fish Audio 2 models', () {
    expect(
      FishAudioModelCatalog.models.any(
        (m) => m.generation == FishAudioGeneration.fishAudio3,
      ),
      isTrue,
    );
    expect(
      FishAudioModelCatalog.models.any(
        (m) => m.generation == FishAudioGeneration.fishAudio2,
      ),
      isTrue,
    );
  });

  test('macOS Apple Silicon 16GB recommends MLX S2-Pro models only', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: '/tmp/fish',
      arch: 'arm64',
      isAppleSilicon: true,
      totalRamBytes: 16 * _gib,
      freeDiskBytes: 100 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, containsAll(<String>[
      'fish-s2-pro-mlx-8bit',
      'fish-s2-pro-mlx-bf16',
    ]));
    expect(recIds, isNot(contains('fish-drama-3-mlx-4bit')));
    expect(recIds, isNot(contains('fish-drama-3-mlx-8bit')));
    expect(recIds, isNot(contains('fish-drama-3-int4')));
    expect(result.all.length, FishAudioModelCatalog.models.length);
  });

  test('macOS Apple Silicon 32GB recommends Drama 3 MLX 4-bit and S2-Pro MLX', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: '/tmp/fish',
      arch: 'arm64',
      isAppleSilicon: true,
      totalRamBytes: 32 * _gib,
      freeDiskBytes: 100 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, contains('fish-drama-3-mlx-4bit'));
    expect(recIds, contains('fish-drama-3-mlx-3bit'));
    expect(recIds, contains('fish-s2-pro-mlx-8bit'));
    expect(recIds, isNot(contains('fish-drama-3-mlx-8bit')));
    expect(recIds, isNot(contains('fish-drama-3-int4')));
  });

  test('macOS Apple Silicon 64GB recommends Drama 3 MLX 8-bit as well', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: '/tmp/fish',
      arch: 'arm64',
      isAppleSilicon: true,
      totalRamBytes: 64 * _gib,
      freeDiskBytes: 200 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, contains('fish-drama-3-mlx-8bit'));
    expect(recIds, contains('fish-drama-3-mlx-4bit'));
  });

  test('macOS Apple Silicon with low disk falls back to lightest MLX model', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.macos,
      storagePath: '/tmp/fish',
      arch: 'arm64',
      isAppleSilicon: true,
      totalRamBytes: 64 * _gib,
      freeDiskBytes: 1 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);

    expect(result.recommended.length, 1);
    expect(result.recommended.first.model.id, 'fish-s2-pro-mlx-8bit');
    expect(result.recommended.first.hasEnoughDisk, isFalse);
  });

  test('Windows 16GB VRAM recommends S2-Pro BF16 and excludes MLX', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.windows,
      storagePath: r'C:\fish',
      arch: 'AMD64',
      totalRamBytes: 32 * _gib,
      vramBytes: 16 * _gib,
      freeDiskBytes: 100 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, contains('fish-s2-pro-bf16'));
    expect(recIds, isNot(contains('fish-drama-3-int4')));
    expect(recIds, isNot(contains('fish-drama-3-fp8')));
    expect(
      result.recommended.any(
        (r) => r.model.runtimeKind == FishAudioRuntimeKind.mlxAudio,
      ),
      isFalse,
    );
  });

  test('Windows 24GB VRAM recommends Drama 3 INT4 and excludes FP8/MLX', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.windows,
      storagePath: r'C:\fish',
      arch: 'AMD64',
      totalRamBytes: 32 * _gib,
      vramBytes: 24 * _gib,
      freeDiskBytes: 100 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, contains('fish-drama-3-int4'));
    expect(recIds, contains('fish-s2-pro-bf16'));
    expect(recIds, isNot(contains('fish-drama-3-fp8')));
    expect(
      result.recommended.any(
        (r) => r.model.runtimeKind == FishAudioRuntimeKind.mlxAudio,
      ),
      isFalse,
    );
  });

  test('Windows 48GB VRAM recommends Drama 3 FP8 and INT4', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.windows,
      storagePath: r'C:\fish',
      arch: 'AMD64',
      totalRamBytes: 64 * _gib,
      vramBytes: 48 * _gib,
      freeDiskBytes: 200 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);
    final recIds = result.recommended.map((r) => r.model.id).toSet();

    expect(recIds, contains('fish-drama-3-fp8'));
    expect(recIds, contains('fish-drama-3-int4'));
    expect(recIds, contains('fish-s2-pro-bf16'));
  });

  test('Windows with low disk falls back to S2-Pro BF16 flagged low disk', () {
    final env = FishAudioHostEnvironment(
      os: FishAudioHostOs.windows,
      storagePath: r'C:\fish',
      arch: 'AMD64',
      totalRamBytes: 64 * _gib,
      vramBytes: 48 * _gib,
      freeDiskBytes: 1 * _gib,
    );
    final result = FishAudioModelCatalog.evaluateForHost(env);

    expect(result.recommended.length, 1);
    expect(result.recommended.first.model.id, 'fish-s2-pro-bf16');
    expect(result.recommended.first.hasEnoughDisk, isFalse);
  });
}
