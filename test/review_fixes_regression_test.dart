import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:jhentai/src/service/image_translation_service.dart';
import 'package:jhentai/src/service/isolate_service.dart';
import 'package:jhentai/src/service/inference/audio_pcm_decoder.dart';
import 'package:jhentai/src/service/inference/native_image_decoder.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:path/path.dart' as p;

void main() {
  group('ImageTranslationService.cancelBatch session isolation', () {
    tearDown(() {
      imageTranslationService.setActiveBatchOwner(null);
      imageTranslationService.resetCancelFlag();
    });

    test('closing another session does not cancel active batch', () {
      imageTranslationService.resetCancelFlag();
      imageTranslationService.setActiveBatchOwner('session-A');

      imageTranslationService.cancelBatch(ownerId: 'session-B');
      expect(imageTranslationService.isCancelRequested, isFalse);

      imageTranslationService.cancelBatch(ownerId: 'session-A');
      expect(imageTranslationService.isCancelRequested, isTrue);
    });

    test('global cancelBatch (null ownerId) cancels any active batch', () {
      imageTranslationService.resetCancelFlag();
      imageTranslationService.setActiveBatchOwner('session-A');

      imageTranslationService.cancelBatch();
      expect(imageTranslationService.isCancelRequested, isTrue);
    });
  });

  group('FishAudioSetting.resolveReferenceAudioPath', () {
    late Directory tempRoot;

    setUp(() {
      tempRoot = Directory.systemTemp.createTempSync('jhentai_ref_test_');
      pathService.jhDataDir = Directory(p.join(tempRoot.path, 'JHTData'));
      pathService.jhFishAudioModelDir = Directory(
        p.join(pathService.jhDataDir.path, 'FishAudioModel'),
      );
      pathService.tempDir = Directory(p.join(pathService.jhDataDir.path, 'temp'));
      pathService.appDocDir = tempRoot;
    });

    tearDown(() {
      fishAudioSetting.referenceAudioPath.value = null;
      fishAudioSetting.referenceAudioMissing.value = false;
      try {
        if (tempRoot.existsSync()) {
          tempRoot.deleteSync(recursive: true);
        }
      } catch (_) {}
    });

    test('resolves relative voice_refs path against JHTData', () async {
      final File audio = File(
        p.join(pathService.jhDataDir.path, 'voice_refs', 'ref_1_sample.wav'),
      );
      await audio.parent.create(recursive: true);
      await audio.writeAsBytes(const <int>[1, 2, 3, 4]);

      fishAudioSetting.referenceAudioPath.value = 'voice_refs/ref_1_sample.wav';
      expect(fishAudioSetting.resolveReferenceAudioPath(), audio.path);
    });

    test('recovers relocated legacy absolute path by basename', () async {
      final File audio = File(
        p.join(pathService.jhDataDir.path, 'voice_refs', 'ref_2_moved.mp3'),
      );
      await audio.parent.create(recursive: true);
      await audio.writeAsBytes(const <int>[5, 6, 7, 8]);

      const String oldAbsolute =
          '/private/var/mobile/Containers/Data/Application/OLD-UUID/Documents/JHTData/FishAudioModel/reference_audio/ref_2_moved.mp3';
      expect(
        fishAudioSetting.resolveReferenceAudioPath(oldAbsolute),
        audio.path,
      );
    });
  });

  group('Cross-platform native image decoder & ffmpeg discovery', () {
    test('decodeImageFast decodes and downscales a PNG cleanly', () async {
      final img.Image src = img.Image(width: 120, height: 80, numChannels: 3);
      for (int y = 0; y < src.height; y++) {
        for (int x = 0; x < src.width; x++) {
          src.setPixelRgb(x, y, x * 2, y * 3, (x + y) & 0xff);
        }
      }
      final encoded = img.encodePng(src);
      final img.Image? decoded = await decodeImageFast(
        encoded,
        maxLongEdge: 60,
      );
      expect(decoded, isNotNull);
      expect(decoded!.width, 60);
      expect(decoded.height, 40);
    });

    test('decodeImageFast and decodeRgbFast safely skip dart:ui in background isolates', () async {
      final img.Image src = img.Image(width: 120, height: 80, numChannels: 3);
      for (int y = 0; y < src.height; y++) {
        for (int x = 0; x < src.width; x++) {
          src.setPixelRgb(x, y, x * 2, y * 3, (x + y) & 0xff);
        }
      }
      final Uint8List encoded = img.encodePng(src);
      final ({int width, int height})? decoded = await Isolate.run(() async {
        final img.Image? res = await decodeImageFast(encoded, maxLongEdge: 60);
        if (res == null) {
          return null;
        }
        return (width: res.width, height: res.height);
      });
      final Object? rgb = await Isolate.run(
        () => decodeRgbFast(encoded, maxLongEdge: 60),
      );
      expect(decoded, isNotNull);
      expect(decoded!.width, 60);
      expect(decoded.height, 40);
      expect(rgb, isNull);
    });

    test('AudioPcmDecoder.resolveFfmpegExecutable finds bundled bin/ffmpeg', () async {
      final Directory tmp = Directory.systemTemp.createTempSync('jht_ffmpeg_');
      try {
        final String binName = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
        final File fake = File(p.join(tmp.path, 'bin', binName));
        await fake.parent.create(recursive: true);
        await fake.writeAsBytes(const <int>[0, 1, 2, 3]);
        final String? resolved = await AudioPcmDecoder.resolveFfmpegExecutable(
          exeDirOverride: tmp.path,
        );
        expect(resolved, fake.path);
      } finally {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    test('IsolateService.runOrCompute round-trips TransferableTypedData', () async {
      final Uint8List input = Uint8List.fromList(List<int>.generate(64, (i) => i));
      final TransferableTypedData out = await isolateService.runOrCompute(
        _gzipRoundTripTransferable,
        TransferableTypedData.fromList(<TypedData>[input]),
      );
      expect(out.materialize().asUint8List(), input);
    });
  });
}

TransferableTypedData _gzipRoundTripTransferable(
  TransferableTypedData transfer,
) {
  final Uint8List raw = transfer.materialize().asUint8List();
  final Uint8List encoded = Uint8List.fromList(gzip.encode(raw));
  final Uint8List decoded = Uint8List.fromList(gzip.decode(encoded));
  return TransferableTypedData.fromList(<TypedData>[decoded]);
}
