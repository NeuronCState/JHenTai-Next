import 'package:flutter/foundation.dart';

/// Compile-time edition flags injected via `--dart-define-from-file`.
/// Defaults to Full edition so plain `flutter test` / `flutter run` work out of the box.
const String kAppEdition = String.fromEnvironment(
  'JH_EDITION',
  defaultValue: 'full',
);

/// Whether third-party AI runtimes (ONNX Runtime, llama.cpp) are included in
/// this build. Models are always downloaded on demand.
const bool kEnableBundledAi = bool.fromEnvironment(
  'JH_BUNDLED_AI',
  defaultValue: true,
);

/// Whether zero-bundle-size Apple system AI (Vision Live Text OCR &
/// Apple Translation framework) is enabled. True in both Lite and Full.
const bool kEnableAppleSystemAi = bool.fromEnvironment(
  'JH_APPLE_SYSTEM_AI',
  defaultValue: true,
);

/// Lets tests exercise the Lite UI without a separate `--dart-define` run.
@visibleForTesting
bool? debugLiteEditionOverride;

bool get isLiteEdition =>
    debugLiteEditionOverride ?? (!kEnableBundledAi || kAppEdition == 'lite');
