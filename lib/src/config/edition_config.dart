/// Compile-time edition flags injected via `--dart-define-from-file`.
/// Defaults to Full edition so plain `flutter test` / `flutter run` work out of the box.
const String kAppEdition = String.fromEnvironment(
  'JH_EDITION',
  defaultValue: 'full',
);

/// Whether third-party bundled AI runtimes (ONNX Runtime, llama.cpp,
/// Whisper-Tiny INT8) are included in this build.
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

bool get isLiteEdition => !kEnableBundledAi || kAppEdition == 'lite';
