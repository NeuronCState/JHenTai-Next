import 'dart:async';

import '../model/image_translation.dart';
import '../setting/fish_audio_setting.dart';

/// The text of a page to read aloud, or an empty string when it is not yet
/// available. `vlmScript` has no implementation and behaves as
/// `translatedFirst`.
String fishAudioPageText(
  ImageTranslationResult result,
  FishAudioTextSource source,
) {
  if (source == FishAudioTextSource.ocrOriginal) {
    return result.sourceText.trim();
  }
  final String translated = result.translatedText.trim();
  if (translated.isNotEmpty) {
    return translated;
  }
  // The translation is still on its way; do not read the original meanwhile.
  if (result.status == ImageTranslationStatus.translating) {
    return '';
  }
  return result.sourceText.trim();
}

/// Interrupt and auto-speak behaviour of the reader on page turns.
class FishAudioPageTurnController {
  FishAudioPageTurnController({
    required this.currentPage,
    required this.speak,
    required this.interrupt,
    bool Function()? autoSpeak,
    bool Function()? interruptOnTurn,
    int Function()? debounceMs,
  }) : autoSpeak =
           autoSpeak ?? (() => fishAudioSetting.autoSpeakOnPageTurn.value),
       interruptOnTurn =
           interruptOnTurn ??
           (() => fishAudioSetting.interruptOnPageTurn.value),
       debounceMs =
           debounceMs ?? (() => fishAudioSetting.pageTurnDebounceMs.value);

  final int Function() currentPage;
  final void Function(int pageIndex) speak;
  final void Function() interrupt;
  final bool Function() autoSpeak;
  final bool Function() interruptOnTurn;
  final int Function() debounceMs;

  Timer? _debounce;
  bool _disposed = false;

  void onPageChanged(int pageIndex) {
    if (_disposed) {
      return;
    }
    if (interruptOnTurn()) {
      _debounce?.cancel();
      interrupt();
    }
    if (!autoSpeak()) {
      return;
    }
    _debounce?.cancel();
    final int delay = debounceMs();
    _debounce = Timer(Duration(milliseconds: delay < 0 ? 0 : delay), () {
      if (!_disposed && currentPage() == pageIndex) {
        speak(pageIndex);
      }
    });
  }

  /// Drops a pending auto-speak (e.g. the user pressed stop).
  void cancelPending() => _debounce?.cancel();

  void dispose() {
    _disposed = true;
    _debounce?.cancel();
  }
}
