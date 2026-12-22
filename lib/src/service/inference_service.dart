import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';

import 'inference/ocr_inference_engine.dart';
import 'inference/inference_safety.dart';
import 'inference/onnx_model_store.dart';
import 'inference/onnx_ocr_worker.dart';
import 'inference/onnx_runtime.dart';
import 'inference/onnx_super_resolution_engine.dart';
import 'inference/onnx_super_resolution_worker.dart';
import 'inference/super_resolution_inference_engine.dart';
import 'jh_service.dart';

InferenceService inferenceService = InferenceService();

class _InferenceCanaryEnvironment {
  const _InferenceCanaryEnvironment({
    required this.deviceModel,
    required this.systemVersion,
    required this.appVersion,
  });

  final String deviceModel;
  final String systemVersion;
  final String appVersion;
}

enum InferenceSessionState {
  backendUnavailable,
  modelNotInstalled,
  notTested,
  ready,
  failed,
}

InferenceSessionState classifyInferenceSessionState({
  required bool backendAvailable,
  required OnnxModelInstallState modelState,
  required bool hasReadySessions,
  required bool hasSessionError,
}) {
  if (!backendAvailable) {
    return InferenceSessionState.backendUnavailable;
  }
  if (modelState != OnnxModelInstallState.ready) {
    return InferenceSessionState.modelNotInstalled;
  }
  if (hasSessionError) {
    return InferenceSessionState.failed;
  }
  return hasReadySessions
      ? InferenceSessionState.ready
      : InferenceSessionState.notTested;
}

/// Resolves one backend from an already platform-sorted, domain-filtered list.
/// Kept pure so auto/manual/CPU semantics are testable on every host platform.
InferenceBackend? selectResolvedInferenceBackend({
  required InferenceBackendMode mode,
  required InferenceBackend preferred,
  required List<InferenceBackend> detected,
  required bool enableCpuFallback,
}) {
  if (mode == InferenceBackendMode.cpu) {
    return detected.contains(InferenceBackend.cpu)
        ? InferenceBackend.cpu
        : null;
  }
  if (mode == InferenceBackendMode.manual &&
      preferred != InferenceBackend.auto) {
    if (detected.contains(preferred)) {
      return preferred;
    }
    return enableCpuFallback && detected.contains(InferenceBackend.cpu)
        ? InferenceBackend.cpu
        : null;
  }
  return detected.isEmpty ? null : detected.first;
}

/// Unified AI Core for OCR and image super-resolution.
///
/// The service owns native runtime detection, provider policy, model/session
/// lifecycle, and the domain engines. UI reads the same resolved providers that
/// are passed to native session creation; there is no separate cosmetic path.
class InferenceService extends GetxController
    with JHLifeCircleBeanErrorCatch
    implements JHLifeCircleBean {
  OcrInferenceEngine? _ocrEngine;
  SuperResolutionInferenceEngine? _superResolutionEngine;
  Future<void> Function()? _closeVisionSessions;
  Future<void> Function()? _disposeVisionWorker;
  final RxList<InferenceBackend> availableBackends = <InferenceBackend>[].obs;
  final RxBool runtimeReady = false.obs;
  final List<Worker> _settingWorkers = <Worker>[];

  /// OCR and super-resolution sessions live inside worker isolates, so the
  /// main-isolate session registry never sees them. These reactive flags mirror
  /// the worker's session state so the Obx-based inference settings page
  /// live-updates when the workers report readiness.
  final RxBool _ocrSessionsVerified = false.obs;
  final RxnString _ocrSessionError = RxnString();
  final RxBool _srSessionsVerified = false.obs;
  final RxnString _srSessionError = RxnString();
  /// Canary keys that already used their one accelerated probe in this
  /// process; see [InferenceProviderPolicy.blocksAccelerator].
  final Set<String> _probedCanaryKeys = <String>{};
  _InferenceCanaryEnvironment _canaryEnvironment =
      const _InferenceCanaryEnvironment(
        deviceModel: 'unknown',
        systemVersion: 'unknown',
        appVersion: 'unknown',
      );

  @override
  List<JHLifeCircleBean> get initDependencies =>
      super.initDependencies..add(inferenceSetting);

  @override
  Future<void> doInitBean() async {
    Get.put(this, permanent: true);
    Get.put(OnnxModelStore.instance, permanent: true);

    runtimeReady.value = await OnnxRuntime.instance.initialize();
    _canaryEnvironment = await _readCanaryEnvironment();
    _refreshAvailableBackends();
    await OnnxModelStore.instance.refreshInstalledState();

    _ocrEngine = OnnxOcrIsolateEngine(
      providerResolver: () => providersFor(InferenceDomain.ocr),
      modelIdResolver: () => imageTranslationSetting.onnxModelId.value,
      safetyConfigResolver:
          (String hash) => sessionConfigFor(InferenceDomain.ocr, hash),
      onCanaryStarted:
          (String hash, List<ort.OrtProvider> providers) =>
              _canaryStarted(InferenceDomain.ocr, hash, providers),
      onCanarySucceeded:
          (String hash, List<ort.OrtProvider> providers) =>
              _canarySucceeded(InferenceDomain.ocr, hash, providers),
      onCanaryFailed:
          (String hash, List<ort.OrtProvider> providers, Object error) =>
              _canaryFailed(InferenceDomain.ocr, hash, providers, error),
      onSessionStateChanged: ({required bool verified, String? error}) {
        _ocrSessionsVerified.value = verified;
        _ocrSessionError.value = error;
        updateSafely();
      },
    );
    _superResolutionEngine = OnnxSuperResolutionIsolateEngine(
      providerResolver: () => providersFor(InferenceDomain.superResolution),
      modelIdResolver: () => superResolutionSetting.onnxModelId.value,
      safetyConfigResolver:
          (String hash) =>
              sessionConfigFor(InferenceDomain.superResolution, hash),
      onCanaryStarted:
          (String hash, List<ort.OrtProvider> providers) =>
              _canaryStarted(InferenceDomain.superResolution, hash, providers),
      onCanarySucceeded:
          (String hash, List<ort.OrtProvider> providers) => _canarySucceeded(
            InferenceDomain.superResolution,
            hash,
            providers,
          ),
      onCanaryFailed:
          (String hash, List<ort.OrtProvider> providers, Object error) =>
              _canaryFailed(
                InferenceDomain.superResolution,
                hash,
                providers,
                error,
              ),
      onSessionStateChanged: ({required bool verified, String? error}) {
        _srSessionsVerified.value = verified;
        _srSessionError.value = error;
        updateSafely();
      },
    );

    _settingWorkers.addAll(<Worker>[
      ever<InferenceBackendMode>(
        inferenceSetting.mode,
        (_) => _backendPolicyChanged(),
      ),
      ever<InferenceBackend>(
        inferenceSetting.preferredBackend,
        (_) => _backendPolicyChanged(),
      ),
      ever<bool>(
        inferenceSetting.enableCpuFallback,
        (_) => _backendPolicyChanged(),
      ),
      ever<bool>(inferenceSetting.enableNnapi, (_) => _backendPolicyChanged()),
      // Switching the active ONNX super-resolution model must drop the old
      // model's native session; the new manifest resolves lazily on the next
      // upscale. In-flight tasks finish (they hold a session lease), so a tap
      // mid-batch cannot close a session out from under a running tile.
      ever<String>(
        superResolutionSetting.onnxModelId,
        (_) => _superResolutionModelChanged(),
      ),
      // Same for the active ONNX OCR model (e.g. PP-OCRv6 small vs tiny).
      ever<String>(
        imageTranslationSetting.onnxModelId,
        (_) => _ocrModelChanged(),
      ),
    ]);
    await _saveDetectionSummary();
  }

  @override
  Future<void> doAfterBeanReady() async {}

  @override
  void onClose() {
    for (final Worker worker in _settingWorkers) {
      worker.dispose();
    }
    unawaited(OnnxRuntime.instance.dispose());
    final OcrInferenceEngine? ocrEngine = _ocrEngine;
    if (ocrEngine is OnnxOcrIsolateEngine) {
      unawaited(ocrEngine.dispose());
    }
    final SuperResolutionInferenceEngine? srEngine = _superResolutionEngine;
    if (srEngine is OnnxSuperResolutionIsolateEngine) {
      unawaited(srEngine.dispose());
    }
    final Future<void> Function()? disposeVision = _disposeVisionWorker;
    if (disposeVision != null) {
      unawaited(disposeVision());
    }
    super.onClose();
  }

  void registerVisionLifecycle({
    required Future<void> Function() closeSessions,
    required Future<void> Function() dispose,
  }) {
    _closeVisionSessions = closeSessions;
    _disposeVisionWorker = dispose;
  }

  Future<void> recordCanaryStarted(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) => _canaryStarted(domain, modelHash, providers);

  Future<void> recordCanarySucceeded(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) => _canarySucceeded(domain, modelHash, providers);

  Future<void> recordCanaryFailed(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
    Object error,
  ) => _canaryFailed(domain, modelHash, providers, error);

  OnnxModelStore get onnxModels => OnnxModelStore.instance;

  OcrInferenceEngine get ocrEngine =>
      _ocrEngine ?? const NotConfiguredOcrInferenceEngine();

  SuperResolutionInferenceEngine get superResolutionEngine =>
      _superResolutionEngine ??
      const NotConfiguredSuperResolutionInferenceEngine();

  void registerOcrEngine(OcrInferenceEngine engine) {
    _ocrEngine = engine;
    updateSafely();
  }

  void registerSuperResolutionEngine(SuperResolutionInferenceEngine engine) {
    _superResolutionEngine = engine;
    updateSafely();
  }

  List<InferenceBackend> detectAvailableBackends() =>
      List<InferenceBackend>.unmodifiable(availableBackends);

  void _refreshAvailableBackends() {
    final Set<InferenceBackend> detected =
        OnnxRuntime.instance.availableProviders
            .map(_backendForProvider)
            .whereType<InferenceBackend>()
            .toSet();
    final List<InferenceBackend> platformPriority =
        GetPlatform.isWindows
            ? const <InferenceBackend>[
              InferenceBackend.directml,
              InferenceBackend.cuda,
              InferenceBackend.xnnpack,
              InferenceBackend.cpu,
            ]
            : GetPlatform.isLinux
            ? const <InferenceBackend>[
              InferenceBackend.cuda,
              InferenceBackend.openvino,
              InferenceBackend.xnnpack,
              InferenceBackend.cpu,
            ]
            : GetPlatform.isAndroid
            ? const <InferenceBackend>[
              InferenceBackend.nnapi,
              InferenceBackend.qnn,
              InferenceBackend.xnnpack,
              InferenceBackend.cpu,
            ]
            : (GetPlatform.isIOS || GetPlatform.isMacOS)
            ? const <InferenceBackend>[
              InferenceBackend.coreml,
              InferenceBackend.xnnpack,
              InferenceBackend.cpu,
            ]
            : const <InferenceBackend>[
              InferenceBackend.xnnpack,
              InferenceBackend.cpu,
            ];
    availableBackends.assignAll(
      platformPriority.where(detected.contains).toList(growable: false),
    );
  }

  Set<InferenceBackend> _supportedBy(InferenceDomain domain) =>
      switch (domain) {
        InferenceDomain.ocr ||
        InferenceDomain.superResolution ||
        InferenceDomain.detection ||
        InferenceDomain.inpainting => const <InferenceBackend>{
          InferenceBackend.directml,
          InferenceBackend.cuda,
          InferenceBackend.openvino,
          InferenceBackend.nnapi,
          InferenceBackend.qnn,
          InferenceBackend.coreml,
          InferenceBackend.xnnpack,
          InferenceBackend.cpu,
        },
      };

  InferenceBackend? resolveBackendFor(InferenceDomain domain) {
    final Set<InferenceBackend> supported = _supportedBy(domain);
    final List<InferenceBackend> detected = availableBackends
        .where(supported.contains)
        .where(
          (InferenceBackend backend) =>
              backend != InferenceBackend.nnapi ||
              inferenceSetting.enableNnapi.value,
        )
        .toList(growable: false);

    // Auto follows the platform-specific priority already established by
    // [_refreshAvailableBackends]. Accelerated attempts are still guarded by
    // the persisted canary in [providersFor], and CPU remains the final item.
    return selectResolvedInferenceBackend(
      mode: inferenceSetting.mode.value,
      preferred: inferenceSetting.preferredBackend.value,
      detected: detected,
      enableCpuFallback: inferenceSetting.enableCpuFallback.value,
    );
  }

  /// Canary key of the configuration [domain] would use without a block.
  InferenceCanaryKey? _candidateCanaryKey(InferenceDomain domain) {
    final InferenceBackend? backend = resolveBackendFor(domain);
    if (backend == null) {
      return null;
    }
    final String modelHash =
        onnxModels.fingerprintOf(_manifestIdFor(domain)) ?? 'unknown';
    final InferenceSessionSafetyConfig config = sessionConfigFor(
      domain,
      modelHash,
    );
    final List<ort.OrtProvider> candidateProviders =
        InferenceProviderPolicy.providers(
          backend: backend.name,
          available: OnnxRuntime.instance.availableProviders,
          enableNnapi: inferenceSetting.enableNnapi.value,
          enableCpuFallback: inferenceSetting.enableCpuFallback.value,
          canaryBlocked: false,
        );
    return _canaryKey(domain, modelHash, candidateProviders, config);
  }

  List<ort.OrtProvider> providersFor(InferenceDomain domain) {
    final InferenceCanaryKey? key = _candidateCanaryKey(domain);
    if (key == null) {
      return const <ort.OrtProvider>[];
    }
    final bool blocked = InferenceProviderPolicy.blocksAccelerator(
      key,
      inferenceSetting.canaryRecord.value,
      _probedCanaryKeys,
    );
    return InferenceProviderPolicy.providers(
      backend: resolveBackendFor(domain)!.name,
      available: OnnxRuntime.instance.availableProviders,
      enableNnapi: inferenceSetting.enableNnapi.value,
      enableCpuFallback: inferenceSetting.enableCpuFallback.value,
      canaryBlocked: blocked,
    );
  }

  /// Backend that will actually serve [domain] right now, i.e. the resolved
  /// backend unless the persisted canary keeps it on the CPU. Read-only,
  /// unlike [providersFor], which may arm this launch's re-probe.
  InferenceBackend? effectiveBackendFor(InferenceDomain domain) {
    final InferenceBackend? backend = resolveBackendFor(domain);
    if (backend == null || !InferenceProviderPolicy.isAccelerated(backend.name)) {
      return backend;
    }
    final InferenceCanaryKey? key = _candidateCanaryKey(domain);
    final bool blocked =
        key != null &&
        InferenceProviderPolicy.isCanaryBlocked(
          key,
          inferenceSetting.canaryRecord.value,
        );
    return blocked ? InferenceBackend.cpu : backend;
  }

  /// Result of the last accelerated probe, as shown by the settings page.
  InferenceCanaryRecord? get canaryRecord => inferenceSetting.canaryRecord.value;

  /// Forgets the last accelerated probe so the next request tries the
  /// accelerator again.
  Future<void> resetCanary() async {
    await inferenceSetting.clearCanary();
    updateSafely();
  }

  InferenceSessionSafetyConfig sessionConfigFor(
    InferenceDomain domain,
    String modelHash,
  ) {
    final String backend = resolveBackendFor(domain)?.name ?? 'cpu';
    final bool mobile = GetPlatform.isAndroid || GetPlatform.isIOS;
    final int srTileSize = OnnxSuperResolutionInferenceEngine.tileInputSize;
    return InferenceProviderPolicy.sessionConfig(
      backend: backend,
      freeDimensionOverrides:
          domain == InferenceDomain.superResolution
              ? <String, int>{
                'batch_size': 1,
                'height': srTileSize,
                'width': srTileSize,
              }
              : null,
      requireStaticShapes: switch (domain) {
        // Dynamic input shapes make the CoreML EP fail at session creation
        // with an Espresso compiler error, and every SR tile is a fixed-size
        // square anyway.
        InferenceDomain.ocr ||
        InferenceDomain.superResolution ||
        InferenceDomain.detection => true,
        InferenceDomain.inpainting => false,
      },
      maxInputPixels: switch (domain) {
        InferenceDomain.ocr => mobile ? 4 * 1024 * 1024 : 6 * 1024 * 1024,
        InferenceDomain.superResolution =>
          mobile ? 12 * 1024 * 1024 : 24 * 1024 * 1024,
        InferenceDomain.detection => 1600 * 1600,
        InferenceDomain.inpainting =>
          mobile ? 8 * 1024 * 1024 : 24 * 1024 * 1024,
      },
      memoryBudgetBytes: switch (domain) {
        InferenceDomain.ocr ||
        InferenceDomain.detection ||
        InferenceDomain.inpainting =>
          (mobile ? 128 : 256) * 1024 * 1024,
        InferenceDomain.superResolution => (mobile ? 192 : 512) * 1024 * 1024,
      },
    );
  }

  InferenceCanaryKey _canaryKey(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
    InferenceSessionSafetyConfig config,
  ) {
    final InferenceBackend backend =
        resolveBackendFor(domain) ?? InferenceBackend.cpu;
    return InferenceCanaryKey(
      deviceModel: _canaryEnvironment.deviceModel,
      systemVersion: _canaryEnvironment.systemVersion,
      appVersion: _canaryEnvironment.appVersion,
      ortVersion: OnnxRuntime.instance.runtimeVersion,
      modelHash: modelHash,
      epConfig: jsonEncode(<String, dynamic>{
        'backend': backend.name,
        'providers': providers.map((ort.OrtProvider p) => p.name).toList(),
        'session': config.stableId,
      }),
    );
  }

  Future<void> _canaryStarted(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    if (providers.isEmpty || providers.first == ort.OrtProvider.CPU) return;
    final InferenceSessionSafetyConfig config = sessionConfigFor(
      domain,
      modelHash,
    );
    await inferenceSetting.saveCanaryStarted(
      _canaryKey(domain, modelHash, providers, config),
    );
  }

  Future<void> _canarySucceeded(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    if (providers.isEmpty || providers.first == ort.OrtProvider.CPU) return;
    final InferenceSessionSafetyConfig config = sessionConfigFor(
      domain,
      modelHash,
    );
    await inferenceSetting.saveCanarySucceeded(
      _canaryKey(domain, modelHash, providers, config),
    );
  }

  Future<void> _canaryFailed(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
    Object error,
  ) async {
    if (providers.isEmpty || providers.first == ort.OrtProvider.CPU) return;
    final InferenceSessionSafetyConfig config = sessionConfigFor(
      domain,
      modelHash,
    );
    await inferenceSetting.saveCanaryFailed(
      _canaryKey(domain, modelHash, providers, config),
      error,
    );
  }

  Future<_InferenceCanaryEnvironment> _readCanaryEnvironment() async {
    try {
      final packageInfo = await PackageInfo.fromPlatform();
      final deviceInfo = DeviceInfoPlugin();
      String model = Platform.operatingSystem;
      if (Platform.isAndroid) {
        model = (await deviceInfo.androidInfo).model;
      } else if (Platform.isIOS) {
        model = (await deviceInfo.iosInfo).utsname.machine;
      } else if (Platform.isMacOS) {
        model = (await deviceInfo.macOsInfo).model;
      } else if (Platform.isWindows) {
        model = (await deviceInfo.windowsInfo).computerName;
      } else if (Platform.isLinux) {
        model = (await deviceInfo.linuxInfo).name;
      }
      return _InferenceCanaryEnvironment(
        deviceModel: model,
        systemVersion: Platform.operatingSystemVersion,
        appVersion: '${packageInfo.version}+${packageInfo.buildNumber}',
      );
    } catch (_) {
      return _canaryEnvironment;
    }
  }

  InferenceSessionState sessionStateFor(InferenceDomain domain) {
    final String manifestId = _manifestIdFor(domain);
    final OnnxModelInstallState modelState =
        onnxModels.installStates[manifestId] ??
        OnnxModelInstallState.notInstalled;
    final List<String> paths = _modelPathsFor(domain);
    final bool isOcr = domain == InferenceDomain.ocr;
    final bool isSr = domain == InferenceDomain.superResolution;
    return classifyInferenceSessionState(
      backendAvailable: runtimeReady.value && resolveBackendFor(domain) != null,
      modelState: modelState,
      // OCR and super-resolution sessions are owned by worker isolates; mirror
      // their state.
      hasReadySessions:
          OnnxRuntime.instance.hasReadySessions(paths) ||
          (isOcr && _ocrSessionsVerified.value) ||
          (isSr && _srSessionsVerified.value),
      hasSessionError:
          OnnxRuntime.instance.sessionErrorFor(paths) != null ||
          (isOcr && _ocrSessionError.value != null) ||
          (isSr && _srSessionError.value != null),
    );
  }

  String _manifestIdFor(InferenceDomain domain) => switch (domain) {
    // Follow the active ONNX model the user selected.
    InferenceDomain.ocr => imageTranslationSetting.onnxModelId.value,
    InferenceDomain.superResolution => superResolutionSetting.onnxModelId.value,
    InferenceDomain.detection => OnnxModelStore.ctdDetectionManifestId,
    InferenceDomain.inpainting => OnnxModelStore.miganInpaintManifestId,
  };

  List<String> _modelPathsFor(InferenceDomain domain) {
    final Map<String, String>? files = onnxModels.manifestFilePaths(
      _manifestIdFor(domain),
    );
    if (files == null) {
      return const <String>[];
    }
    return switch (domain) {
      InferenceDomain.ocr => <String>[
        if (files['det'] case final String path) path,
        if (files['cls'] case final String path) path,
        if (files['rec'] case final String path) path,
      ],
      InferenceDomain.superResolution ||
      InferenceDomain.detection ||
      InferenceDomain.inpainting => <String>[
        if (files['model'] case final String path) path,
      ],
    };
  }

  String frameworkDetectionSummary() {
    final String providers = OnnxRuntime.instance.availableProviders
        .map((ort.OrtProvider provider) => provider.name)
        .join(' / ');
    return providers.isEmpty ? 'ONNX Runtime unavailable' : providers;
  }

  Future<void> refreshDetection() async {
    final Stopwatch stopwatch = Stopwatch()..start();
    runtimeReady.value = await OnnxRuntime.instance.initialize();
    _refreshAvailableBackends();
    await OnnxModelStore.instance.refreshInstalledState();
    stopwatch.stop();
    await _saveDetectionSummary();
    await inferenceSetting.saveBenchmarkSummary(
      'provider/model probe ${stopwatch.elapsedMilliseconds} ms',
    );
    // Provider availability may have changed: reset the mirrors and ask the
    // worker isolates to re-initialize (which also retries a transient startup
    // failure), re-arming the mirrors from their results.
    _resetSessionMirrors();
    unawaited(_reinitializeWorkers());
    updateSafely();
  }

  Future<void> _saveDetectionSummary() =>
      inferenceSetting.saveDetectedDeviceLabel(frameworkDetectionSummary());

  void _backendPolicyChanged() {
    _resetSessionMirrors();
    updateSafely();
    final List<Future<void>> closes = <Future<void>>[
      OnnxRuntime.instance.closeSessions(),
    ];
    final OcrInferenceEngine? ocrEngine = _ocrEngine;
    if (ocrEngine is OnnxOcrIsolateEngine) {
      closes.add(ocrEngine.closeSessions());
    }
    final SuperResolutionInferenceEngine? srEngine = _superResolutionEngine;
    if (srEngine is OnnxSuperResolutionIsolateEngine) {
      closes.add(srEngine.closeSessions());
    }
    final Future<void> Function()? closeVision = _closeVisionSessions;
    if (closeVision != null) {
      closes.add(closeVision());
    }
    // Re-arm the mirrors only after the workers acknowledge the close, so a
    // racing in-flight success cannot leave the mirror stale once the sessions
    // are gone.
    Future.wait(closes).whenComplete(() {
      _resetSessionMirrors();
      updateSafely();
    });
  }

  /// Clears both session mirrors back to the "not verified / no error" state.
  void _resetSessionMirrors() {
    _ocrSessionsVerified.value = false;
    _ocrSessionError.value = null;
    _srSessionsVerified.value = false;
    _srSessionError.value = null;
  }

  /// Asks each spawned worker isolate to re-run its ONNX runtime
  /// initialization and re-arms its mirror from the outcome. A worker that was
  /// never spawned stays "not tested"; a spawned worker that fails to
  /// re-initialize is marked failed so the settings page shows it.
  Future<void> _reinitializeWorkers() async {
    final OcrInferenceEngine? ocrEngine = _ocrEngine;
    if (ocrEngine is OnnxOcrIsolateEngine) {
      final bool? ok = await ocrEngine.reinitialize();
      if (ok != null) {
        _ocrSessionsVerified.value = ok;
        _ocrSessionError.value =
            ok ? null : 'ONNX runtime reinitialization failed';
        updateSafely();
      }
    }
    final SuperResolutionInferenceEngine? srEngine = _superResolutionEngine;
    if (srEngine is OnnxSuperResolutionIsolateEngine) {
      final bool? ok = await srEngine.reinitialize();
      if (ok != null) {
        _srSessionsVerified.value = ok;
        _srSessionError.value =
            ok ? null : 'ONNX runtime reinitialization failed';
        updateSafely();
      }
    }
  }

  /// The active ONNX super-resolution model changed: re-validate the session
  /// state (the new manifest resolves lazily on the next upscale) and drop the
  /// old model's cached native sessions.
  void _superResolutionModelChanged() {
    _resetSessionMirrors();
    updateSafely();
    final SuperResolutionInferenceEngine? srEngine = _superResolutionEngine;
    if (srEngine is OnnxSuperResolutionIsolateEngine) {
      srEngine.closeSessions().whenComplete(() {
        _resetSessionMirrors();
        updateSafely();
      });
    }
  }

  /// The active ONNX OCR model changed (e.g. PP-OCRv6 small vs tiny): drop the
  /// old model's cached native sessions; the new manifest resolves lazily on
  /// the next recognize.
  void _ocrModelChanged() {
    _resetSessionMirrors();
    updateSafely();
    final OcrInferenceEngine? ocrEngine = _ocrEngine;
    if (ocrEngine is OnnxOcrIsolateEngine) {
      ocrEngine.closeSessions().whenComplete(() {
        _resetSessionMirrors();
        updateSafely();
      });
    }
  }

  InferenceBackend? _backendForProvider(ort.OrtProvider provider) =>
      switch (provider) {
        ort.OrtProvider.CPU => InferenceBackend.cpu,
        ort.OrtProvider.DIRECT_ML => InferenceBackend.directml,
        ort.OrtProvider.CUDA => InferenceBackend.cuda,
        ort.OrtProvider.OPEN_VINO => InferenceBackend.openvino,
        ort.OrtProvider.NNAPI => InferenceBackend.nnapi,
        ort.OrtProvider.QNN => InferenceBackend.qnn,
        ort.OrtProvider.CORE_ML => InferenceBackend.coreml,
        ort.OrtProvider.XNNPACK => InferenceBackend.xnnpack,
        _ => null,
      };
}
