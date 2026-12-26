import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/image_translation_service.dart';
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
}
