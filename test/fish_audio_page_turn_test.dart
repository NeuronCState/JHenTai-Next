import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/image_translation.dart';
import 'package:jhentai/src/service/fish_audio_page_turn.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';

void main() {
  late int page;
  late List<int> spoken;
  late int interrupts;
  late bool autoSpeak;
  late bool interruptOnTurn;

  FishAudioPageTurnController controller() => FishAudioPageTurnController(
    currentPage: () => page,
    speak: spoken.add,
    interrupt: () => interrupts++,
    autoSpeak: () => autoSpeak,
    interruptOnTurn: () => interruptOnTurn,
    debounceMs: () => 300,
  );

  setUp(() {
    page = 0;
    spoken = <int>[];
    interrupts = 0;
    autoSpeak = true;
    interruptOnTurn = true;
  });

  void turn(FishAudioPageTurnController c, int to) {
    page = to;
    c.onPageChanged(to);
  }

  testWidgets('quick page turns speak only the settled page', (tester) async {
    final FishAudioPageTurnController c = controller();
    turn(c, 1);
    await tester.pump(const Duration(milliseconds: 100));
    turn(c, 2);
    await tester.pump(const Duration(milliseconds: 299));
    expect(spoken, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));

    expect(spoken, <int>[2]);
    expect(interrupts, 2);
  });

  testWidgets('interrupt and auto speak are independent', (tester) async {
    final FishAudioPageTurnController c = controller();
    autoSpeak = false;
    turn(c, 1);
    await tester.pump(const Duration(seconds: 1));
    expect(interrupts, 1);
    expect(spoken, isEmpty);

    autoSpeak = true;
    interruptOnTurn = false;
    turn(c, 2);
    await tester.pump(const Duration(seconds: 1));
    expect(interrupts, 1);
    expect(spoken, <int>[2]);
  });

  testWidgets('a pending auto speak is dropped on dispose, stop or page move', (
    tester,
  ) async {
    final FishAudioPageTurnController c = controller();
    turn(c, 1);
    c.cancelPending();
    await tester.pump(const Duration(seconds: 1));

    turn(c, 2);
    page = 5;
    await tester.pump(const Duration(seconds: 1));

    turn(c, 3);
    c.dispose();
    await tester.pump(const Duration(seconds: 1));
    turn(c, 4);
    await tester.pump(const Duration(seconds: 1));

    expect(spoken, isEmpty);
  });

  test('page text follows the source and vlmScript acts as translatedFirst', () {
    const ImageTranslationResult translating = ImageTranslationResult(
      status: ImageTranslationStatus.translating,
      sourceText: 'original',
    );
    const ImageTranslationResult done = ImageTranslationResult(
      status: ImageTranslationStatus.success,
      sourceText: 'original',
      translatedText: 'translated',
    );

    expect(
      fishAudioPageText(done, FishAudioTextSource.translatedFirst),
      'translated',
    );
    expect(fishAudioPageText(done, FishAudioTextSource.vlmScript), 'translated');
    expect(fishAudioPageText(done, FishAudioTextSource.ocrOriginal), 'original');
    expect(
      fishAudioPageText(translating, FishAudioTextSource.translatedFirst),
      isEmpty,
    );
    expect(
      fishAudioPageText(translating, FishAudioTextSource.ocrOriginal),
      'original',
    );
    expect(
      fishAudioPageText(
        const ImageTranslationResult.idle(),
        FishAudioTextSource.translatedFirst,
      ),
      isEmpty,
    );
  });
}
