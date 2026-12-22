import 'dart:io';

import '../../setting/inference_setting.dart';

/// Platform identity used by the backend policy. Injected so the whole matrix
/// can be tested on any host.
enum InferencePlatform {
  android,
  ios,
  macos,
  windows,
  linux,
  other;

  static InferencePlatform fromOperatingSystem(String operatingSystem) =>
      values.firstWhere(
        (InferencePlatform value) => value.name == operatingSystem,
        orElse: () => InferencePlatform.other,
      );

  static InferencePlatform get current =>
      fromOperatingSystem(Platform.operatingSystem);

  bool get isApple => this == ios || this == macos;

  bool get isMobile => this == ios || this == android;
}

/// Why a domain is not running on the backend the settings would suggest.
enum InferenceFallbackReason {
  /// The process died while the accelerator was running.
  crashed,

  /// The accelerator raised a catchable error.
  failed,

  /// The first-use probe measured the CPU as faster.
  probeSlower,

  /// The first-use probe measured wrong accelerator output.
  probeIncorrect,

  /// An accelerator that must prove itself has not done so yet.
  probeUnproven,

  /// The stored manual choice cannot be used on this platform.
  preferenceUnavailable,
}

/// Execution providers the bundled native plugin can actually append on
/// [platform], in priority order. Reporting a provider is not enough: the
/// Windows and Linux plugins reject XNNPACK and OpenVINO, for example.
List<InferenceBackend> appendableInferenceBackends(
  InferencePlatform platform,
) => switch (platform) {
  InferencePlatform.windows => const <InferenceBackend>[
    InferenceBackend.directml,
    InferenceBackend.cpu,
  ],
  InferencePlatform.ios || InferencePlatform.macos => const <InferenceBackend>[
    InferenceBackend.coreml,
    InferenceBackend.xnnpack,
    InferenceBackend.cpu,
  ],
  // NNAPI and QNN follow the CPU providers: automatic selection never takes
  // them on report alone.
  InferencePlatform.android => const <InferenceBackend>[
    InferenceBackend.xnnpack,
    InferenceBackend.cpu,
    InferenceBackend.nnapi,
    InferenceBackend.qnn,
  ],
  InferencePlatform.linux ||
  InferencePlatform.other => const <InferenceBackend>[InferenceBackend.cpu],
};

/// Backends that are both reported by the runtime and appendable.
List<InferenceBackend> offeredInferenceBackends(
  InferencePlatform platform,
  Set<InferenceBackend> reported,
) => appendableInferenceBackends(
  platform,
).where(reported.contains).toList(growable: false);

/// Candidates for automatic selection, best first.
///
/// [nnapiProven] is set once the Android first-use probe measured NNAPI as
/// both correct and faster.
List<InferenceBackend> automaticInferenceBackends(
  InferencePlatform platform,
  List<InferenceBackend> offered, {
  bool nnapiProven = false,
}) => <InferenceBackend>[
  if (platform == InferencePlatform.android &&
      nnapiProven &&
      offered.contains(InferenceBackend.nnapi))
    InferenceBackend.nnapi,
  for (final InferenceBackend backend in offered)
    if (backend != InferenceBackend.nnapi &&
        backend != InferenceBackend.qnn &&
        !(platform.isApple && backend == InferenceBackend.xnnpack))
      backend,
];

/// The accelerator the first-use probe compares against the CPU, if any.
InferenceBackend? probeCandidateBackend(
  InferencePlatform platform,
  List<InferenceBackend> offered, {
  required bool enableNnapi,
}) {
  final InferenceBackend? candidate = switch (platform) {
    InferencePlatform.windows => InferenceBackend.directml,
    InferencePlatform.ios || InferencePlatform.macos => InferenceBackend.coreml,
    InferencePlatform.android => enableNnapi ? InferenceBackend.nnapi : null,
    InferencePlatform.linux || InferencePlatform.other => null,
  };
  return candidate != null && offered.contains(candidate) ? candidate : null;
}

/// Maximum accepted output error (see `inferenceOutputError`) per domain.
double inferenceProbeTolerance(InferenceDomain domain) => switch (domain) {
  InferenceDomain.ocr || InferenceDomain.detection => 0.01,
  InferenceDomain.superResolution || InferenceDomain.inpainting => 0.02,
};
