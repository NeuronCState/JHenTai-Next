import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:battery_plus/battery_plus.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/widgets.dart'
    show AppLifecycleListener, AppLifecycleState, WidgetsBinding;
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import '../config/edition_config.dart';
import 'package:get/get.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';

import 'inference/bubble_segmentation_inference_engine.dart';
import 'inference/ctd_model_evidence.dart';
import 'inference/inference_accelerator_gate.dart';
import 'inference/inference_policy.dart';
import 'inference/inference_probe.dart';
import 'inference/inference_probe_worker.dart';
import 'inference/inference_task.dart';
import 'inference/ocr_inference_engine.dart';
import 'inference/inference_safety.dart';
import 'inference/onnx_model_store.dart';
import 'inference/onnx_ocr_worker.dart';
import 'inference/onnx_runtime.dart';
import 'inference/onnx_super_resolution_engine.dart';
import 'inference/onnx_super_resolution_worker.dart';
import 'inference/super_resolution_inference_engine.dart';
import 'jh_service.dart';
import 'log.dart';

InferenceService inferenceService = InferenceService();

/// What the settings page shows for one domain.
class InferenceDomainStatus {
  const InferenceDomainStatus({
    required this.resolved,
    required this.effective,
    this.reason,
    this.detail,
    this.probe,
    this.hasRecords = false,
  });

  /// What the settings ask for.
  final InferenceBackend? resolved;

  /// What the next inference will use.
  final InferenceBackend? effective;
  final InferenceFallbackReason? reason;
  final String? detail;

  /// Latest probe of this domain.
  final InferenceProbeRecord? probe;
  final bool hasRecords;
}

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
  late final InferenceAcceleratorGate _gate = InferenceAcceleratorGate(
    inferenceSetting,
  );
  final InferenceProbeScheduler _probeScheduler = InferenceProbeScheduler();
  final InferenceTaskQueue _precompileQueue = InferenceTaskQueue();
  final Set<String> _precompilingManifestIds = <String>{};
  final InferencePlatform _platform = InferencePlatform.current;
  AppLifecycleListener? _lifecycleListener;
  Timer? _exitAbortTimer;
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

    if (!kEnableBundledAi) {
      runtimeReady.value = false;
      return;
    }

    runtimeReady.value = await OnnxRuntime.instance.initialize();
    _canaryEnvironment = await _readCanaryEnvironment();
    InferenceProviderPolicy.onAcceleratorCancelled = _canaryCancelled;
    _lifecycleListener = AppLifecycleListener(
      onExitRequested: () async {
        await _releaseForExit();
        return AppExitResponse.exit;
      },
      onDetach: () => unawaited(_releaseForExit()),
      onResume: _resumeAfterExit,
    );
    _refreshAvailableBackends();
    await OnnxModelStore.instance.refreshInstalledState();
    OnnxModelStore.instance.onModelInstalled =
        (String manifestId) => unawaited(enqueuePrecompile(manifestId));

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
          (String hash, {int? srScale}) => sessionConfigFor(
            InferenceDomain.superResolution,
            hash,
            srScale: srScale,
          ),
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
    InferenceProviderPolicy.onAcceleratorCancelled = null;
    _lifecycleListener?.dispose();
    _exitAbortTimer?.cancel();
    _probeScheduler.reset();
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

  /// An orderly exit must not leave crash markers behind.
  Future<void> _releaseForExit() async {
    _probeScheduler.reset();
    // Another listener may veto the exit and leave the app running.
    _exitAbortTimer?.cancel();
    _exitAbortTimer = Timer(const Duration(seconds: 10), _resumeAfterExit);
    try {
      await _gate.releaseForExit().timeout(const Duration(seconds: 2));
    } catch (e) {
      log.warning('Failed to clear inference crash markers on exit: $e');
    }
  }

  void _resumeAfterExit() {
    _exitAbortTimer?.cancel();
    unawaited(_gate.resumeAfterExit());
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
    availableBackends.assignAll(
      offeredInferenceBackends(_platform, detected),
    );
  }

  InferenceBackend? resolveBackendFor(InferenceDomain domain) {
    final List<InferenceBackend> offered = availableBackends
        .where(
          (InferenceBackend backend) =>
              backend != InferenceBackend.nnapi ||
              inferenceSetting.enableNnapi.value,
        )
        .toList(growable: false);
    InferenceBackendMode mode = inferenceSetting.mode.value;
    final InferenceBackend preferred = inferenceSetting.preferredBackend.value;
    // A stored choice this platform can never append (synced or migrated
    // config) behaves like automatic.
    if (mode == InferenceBackendMode.manual &&
        (preferred == InferenceBackend.auto ||
            !appendableInferenceBackends(_platform).contains(preferred))) {
      mode = InferenceBackendMode.auto;
    }
    return selectResolvedInferenceBackend(
      mode: mode,
      preferred: preferred,
      detected:
          mode == InferenceBackendMode.auto
              ? automaticInferenceBackends(
                _platform,
                offered,
                nnapiProven: _nnapiProven(domain),
              )
              : offered,
      enableCpuFallback: inferenceSetting.enableCpuFallback.value,
    );
  }

  bool get _autoMode =>
      inferenceSetting.mode.value == InferenceBackendMode.auto ||
      (inferenceSetting.mode.value == InferenceBackendMode.manual &&
          (inferenceSetting.preferredBackend.value == InferenceBackend.auto ||
              !appendableInferenceBackends(
                _platform,
              ).contains(inferenceSetting.preferredBackend.value)));

  bool _requiresProof(InferenceBackend backend) =>
      _platform == InferencePlatform.android &&
      backend == InferenceBackend.nnapi &&
      _autoMode;

  String _primaryModelHash(InferenceDomain domain) =>
      onnxModels.fingerprintOf(_manifestIdFor(domain)) ?? 'unknown';

  bool _nnapiProven(InferenceDomain domain) =>
      _platform == InferencePlatform.android &&
      inferenceSetting.enableNnapi.value &&
      inferenceSetting
              .probeFor(
                _keyForBackend(
                  domain,
                  _primaryModelHash(domain),
                  InferenceBackend.nnapi,
                ),
              )
              ?.outcome
              .verdict ==
          InferenceProbeVerdict.accelerator;

  List<ort.OrtProvider> _providerListFor(InferenceBackend backend) =>
      InferenceProviderPolicy.providers(
        backend: backend.name,
        available: OnnxRuntime.instance.availableProviders,
        enableNnapi: inferenceSetting.enableNnapi.value,
        enableCpuFallback: inferenceSetting.enableCpuFallback.value,
        canaryBlocked: false,
      );

  /// Canary and probe identity of [domain] + model on [backend].
  InferenceCanaryKey _keyForBackend(
    InferenceDomain domain,
    String modelHash,
    InferenceBackend backend,
  ) => _canaryKey(
    domain,
    modelHash,
    _providerListFor(backend),
    backend,
    _sessionConfigForBackend(domain, backend.name),
  );

  /// Providers of the resolved backend. Crash markers and probe verdicts are
  /// applied per model when the run starts, by [InferenceAcceleratorGate].
  List<ort.OrtProvider> providersFor(InferenceDomain domain) {
    final InferenceBackend? backend = resolveBackendFor(domain);
    return backend == null
        ? const <ort.OrtProvider>[]
        : _providerListFor(backend);
  }

  /// Backend that will actually serve [domain] right now. Read-only.
  InferenceBackend? effectiveBackendFor(InferenceDomain domain) =>
      statusFor(domain).effective;

  InferenceDomainStatus statusFor(InferenceDomain domain) {
    final InferenceBackend? resolved = resolveBackendFor(domain);
    InferenceBackend? effective = resolved;
    InferenceFallbackReason? reason;
    String? detail;
    if (resolved != null && resolved != InferenceBackend.cpu) {
      final InferenceCanaryKey key = _keyForBackend(
        domain,
        _primaryModelHash(domain),
        resolved,
      );
      reason = _gate.blockReason(
        key,
        autoMode: _autoMode,
        requiresProof: _requiresProof(resolved),
      );
      if (reason != null) {
        effective = InferenceBackend.cpu;
        detail = inferenceSetting.canaryFor(key)?.failureReason;
      }
    }
    final InferenceBackend preferred = inferenceSetting.preferredBackend.value;
    if (reason == null &&
        inferenceSetting.mode.value == InferenceBackendMode.manual &&
        preferred != InferenceBackend.auto &&
        preferred != resolved) {
      reason = InferenceFallbackReason.preferenceUnavailable;
    }
    bool belongs(InferenceCanaryKey key) => key.domain == domain.name;
    final List<InferenceProbeRecord> probes =
        inferenceSetting.probeRecords.values
            .where((InferenceProbeRecord r) => belongs(r.key))
            .toList()
          ..sort((a, b) => a.timestamp.compareTo(b.timestamp));
    return InferenceDomainStatus(
      resolved: resolved,
      effective: effective,
      reason: reason,
      detail: detail,
      probe: probes.isEmpty ? null : probes.last,
      hasRecords:
          probes.isNotEmpty ||
          inferenceSetting.canaryRecords.values.any(
            (InferenceCanaryRecord r) =>
                belongs(r.key) || r.key.domain.isEmpty,
          ),
    );
  }

  /// Forgets canaries and probe results so the next request tries the
  /// accelerator again.
  Future<void> resetCanary([InferenceDomain? domain]) async {
    _probeScheduler.reset();
    await _gate.reset(domain: domain);
    updateSafely();
  }

  InferenceSessionSafetyConfig sessionConfigFor(
    InferenceDomain domain,
    String modelHash, {
    int? srScale,
  }) => _sessionConfigForBackend(
    domain,
    resolveBackendFor(domain)?.name ?? 'cpu',
    srScale: srScale,
  );

  /// Enqueues background ONNX/CoreML compilation for [manifestId] so first
  /// inference does not stall waiting for CoreML graph compilation.
  Future<void> enqueuePrecompile(String manifestId) async {
    if (!kEnableBundledAi ||
        !runtimeReady.value ||
        !OnnxModelStore.instance.isManifestDownloaded(manifestId) ||
        !_precompilingManifestIds.add(manifestId)) {
      return;
    }
    try {
      await _precompileQueue.run(() async {
        final OnnxModelManifest? manifest = OnnxModelStore.instance.manifestOf(
          manifestId,
        );
        if (manifest == null) {
          return;
        }
        final Stopwatch sw = Stopwatch()..start();
        log.info(
          'ONNX precompile start: $manifestId (kind=${manifest.kind})',
        );
        try {
          if (manifest.kind == 'superResolution') {
            final SuperResolutionInferenceEngine? srEngine =
                _superResolutionEngine;
            if (srEngine is OnnxSuperResolutionIsolateEngine) {
              final bool ok = await srEngine.precompile(manifestId: manifestId);
              log.info(
                'ONNX precompile done: $manifestId ok=$ok '
                'elapsed=${sw.elapsedMilliseconds}ms',
              );
            }
            return;
          }
          final InferenceDomain? domain = switch (manifest.kind) {
            'ocr' => InferenceDomain.ocr,
            'detection' => InferenceDomain.detection,
            'inpaint' || 'inpainting' => InferenceDomain.inpainting,
            _ => null,
          };
          if (domain == null) {
            return;
          }
          final List<ort.OrtProvider> providers = providersFor(domain);
          final String? fingerprint = OnnxModelStore.instance.fingerprintOf(
            manifestId,
          );
          if (providers.isEmpty || fingerprint == null) {
            return;
          }
          final InferenceSessionSafetyConfig safetyConfig = sessionConfigFor(
            domain,
            fingerprint,
          );
          await recordCanaryStarted(domain, fingerprint, providers);
          try {
            for (final OnnxModelFile file in manifest.files) {
              if (!file.fileName.toLowerCase().endsWith('.onnx')) {
                continue;
              }
              final String? filePath = OnnxModelStore.instance.filePath(
                manifestId,
                file.id,
              );
              if (filePath == null) {
                continue;
              }
              await OnnxRuntime.instance.session(
                filePath,
                modelFingerprint: fingerprint,
                providers: providers,
                safetyConfig: safetyConfig,
              );
            }
            await recordCanarySucceeded(domain, fingerprint, providers);
          } on Object catch (error) {
            await recordCanaryFailed(domain, fingerprint, providers, error);
            rethrow;
          }
          log.info(
            'ONNX precompile done: $manifestId '
            'elapsed=${sw.elapsedMilliseconds}ms',
          );
        } on Object catch (error) {
          log.warning('ONNX precompile failed: $manifestId: $error');
        }
      });
    } finally {
      _precompilingManifestIds.remove(manifestId);
    }
  }

  InferenceSessionSafetyConfig _sessionConfigForBackend(
    InferenceDomain domain,
    String backend, {
    int? srScale,
  }) {
    final bool mobile = GetPlatform.isAndroid || GetPlatform.isIOS;
    final int resolvedScale =
        srScale ??
        OnnxModelStore.instance.superResolutionScaleFor(
          superResolutionSetting.onnxModelId.value,
        );
    final int srTileSize = OnnxSuperResolutionInferenceEngine.tileInputSizeForScale(
      resolvedScale,
    );
    String? coreMlCacheDir;
    if (backend == 'coreml' &&
        (Platform.isMacOS || Platform.isIOS)) {
      try {
        final Directory cacheDir = Directory(
          p.join(pathService.tempDir.path, 'coreml-cache'),
        );
        if (!cacheDir.existsSync()) {
          cacheDir.createSync(recursive: true);
        }
        coreMlCacheDir = cacheDir.path;
      } on Object {
        // Best-effort CoreML disk cache directory.
      }
    }
    return InferenceProviderPolicy.sessionConfig(
      backend: backend,
      coreMlCacheDir: coreMlCacheDir,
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
    InferenceBackend backend,
    InferenceSessionSafetyConfig config,
  ) {
    return InferenceCanaryKey(
      domain: domain.name,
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
    final InferenceBackend backend =
        _backendForProvider(providers.first) ?? InferenceBackend.cpu;
    final InferenceCanaryKey key = _canaryKey(
      domain,
      modelHash,
      providers,
      backend,
      _sessionConfigForBackend(domain, backend.name),
    );
    try {
      await _gate.start(
        key,
        providers: providers,
        autoMode: _autoMode,
        requiresProof: _requiresProof(backend),
      );
    } on InferenceAcceleratorBlockedException catch (e) {
      // The task runs on the CPU. An unproven accelerator still gets probed
      // once the app is idle.
      _probeScheduler.touch();
      if (e.reason == InferenceFallbackReason.probeUnproven.name) {
        _scheduleProbe(domain, modelHash);
      }
      rethrow;
    }
    _probeScheduler.activityStarted();
  }

  Future<void> _canarySucceeded(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    final InferenceCanaryKey? key = await _gate.succeeded(
      domain.name,
      modelHash,
      providers,
    );
    if (key == null) return;
    // The user's result is already out; compare backends once idle.
    _scheduleProbe(domain, modelHash);
    _probeScheduler.activityFinished();
  }

  Future<void> _canaryFailed(
    InferenceDomain domain,
    String modelHash,
    List<ort.OrtProvider> providers,
    Object error,
  ) async {
    if (providers.isEmpty || providers.first == ort.OrtProvider.CPU) return;
    await _gate.failed(domain.name, modelHash, providers, error);
    _probeScheduler.activityFinished();
  }

  Future<void> _canaryCancelled(
    String modelHash,
    List<ort.OrtProvider> providers,
  ) async {
    await _gate.cancelled(modelHash, providers);
    _probeScheduler.activityFinished();
  }

  void _scheduleProbe(InferenceDomain domain, String modelHash) {
    if (!_autoMode) return;
    final InferenceBackend? candidate = probeCandidateBackend(
      _platform,
      availableBackends,
      enableNnapi: inferenceSetting.enableNnapi.value,
    );
    if (candidate == null) return;
    final InferenceCanaryKey key = _keyForBackend(domain, modelHash, candidate);
    if (inferenceSetting.probeFor(key) != null ||
        _gate.probeExhausted(key) ||
        inferenceSetting.canaryFor(key)?.status ==
            InferenceCanaryStatus.failed) {
      return;
    }
    _probeScheduler.request(
      key.stableId,
      (InferenceCancellationToken token) =>
          _runProbe(domain, modelHash, candidate, key, token),
    );
  }

  Future<void> _runProbe(
    InferenceDomain domain,
    String modelHash,
    InferenceBackend candidate,
    InferenceCanaryKey key,
    InferenceCancellationToken token,
  ) async {
    if (inferenceSetting.probeFor(key) != null) return;
    // Do not probe a key whose real runs are failing or were interrupted; a
    // success clears that.
    if (_gate.blockReason(key, autoMode: false) != null ||
        await _shouldDeferProbe()) {
      throw const InferenceProbeDeferred();
    }
    token.throwIfCancelled();
    final ({String path, List<InferenceProbeTensor> inputs})? target =
        _probeTarget(domain, modelHash);
    if (target == null) return;

    InferenceProbeConfiguration configuration(InferenceBackend backend) => (
      providers: _providerListFor(backend),
      config: _sessionConfigForBackend(domain, backend.name),
    );
    final double tolerance = inferenceProbeTolerance(domain);
    Future<void> Function({required bool completed})? removeMarker;
    bool completed = false;
    InferenceProbeOutcome outcome;
    try {
      outcome = await runInferenceProbeInIsolate(
        InferenceProbeRequest(
          modelPath: target.path,
          fingerprint: modelHash,
          inputs: target.inputs,
          cpu: configuration(InferenceBackend.cpu),
          accelerator: configuration(candidate),
          // Android's default is XNNPACK: NNAPI has to beat that as well.
          baseline:
              _platform == InferencePlatform.android &&
                      availableBackends.contains(InferenceBackend.xnnpack)
                  ? configuration(InferenceBackend.xnnpack)
                  : null,
          tolerance: tolerance,
        ),
        token: token,
        beforeAccelerator: () async {
          removeMarker = await _gate.beginProbe(key);
          if (removeMarker == null) {
            throw StateError('probe not allowed now');
          }
        },
      );
      completed = true;
    } on InferenceCancelledException {
      rethrow;
    } catch (e) {
      log.warning('inference probe failed for ${domain.name}: $e');
      outcome = InferenceProbeOutcome(
        verdict: InferenceProbeVerdict.inconclusive,
        cause: InferenceProbeCause.failed,
        tolerance: tolerance,
      );
    } finally {
      await removeMarker?.call(completed: completed);
    }
    await inferenceSetting.saveProbe(
      InferenceProbeRecord(
        key: key,
        outcome: outcome,
        timestamp: DateTime.now().toUtc().toIso8601String(),
      ),
    );
    log.info('inference probe ${domain.name}: ${outcome.toJson()}');
    updateSafely();
  }

  Future<bool> _shouldDeferProbe() async {
    final AppLifecycleState? lifecycle =
        WidgetsBinding.instance.lifecycleState;
    if (_platform.isMobile &&
        lifecycle != null &&
        lifecycle != AppLifecycleState.resumed) {
      return true;
    }
    try {
      return await Battery().isInBatterySaveMode.timeout(
        const Duration(seconds: 2),
      );
    } catch (_) {
      // Not available on every platform (Linux).
      return false;
    }
  }

  /// Model file and fixed input of a probe for the model with [modelHash].
  ({String path, List<InferenceProbeTensor> inputs})? _probeTarget(
    InferenceDomain domain,
    String modelHash,
  ) {
    ({String path, List<InferenceProbeTensor> inputs})? target(
      String manifestId,
      String fileId,
      List<InferenceProbeTensor> inputs, {
      String hashSuffix = '',
    }) {
      final String? fingerprint = onnxModels.fingerprintOf(manifestId);
      if (fingerprint == null || '$fingerprint$hashSuffix' != modelHash) {
        return null;
      }
      final String? path = onnxModels.filePath(manifestId, fileId);
      return path == null ? null : (path: path, inputs: inputs);
    }

    const List<InferenceProbeTensor> square640 = <InferenceProbeTensor>[
      InferenceProbeTensor(<int>[1, 3, 640, 640]),
    ];
    final int tile = OnnxSuperResolutionInferenceEngine.tileInputSize;
    const int bubble = BubbleSegmentationInferenceEngine.inputSize;
    return switch (domain) {
      InferenceDomain.ocr => target(_manifestIdFor(domain), 'det', square640),
      InferenceDomain.superResolution => target(
        _manifestIdFor(domain),
        'model',
        <InferenceProbeTensor>[
          InferenceProbeTensor(<int>[1, 3, tile, tile]),
        ],
      ),
      InferenceDomain.detection =>
        target(
              OnnxModelStore.ctdDetectionManifestId,
              'model',
              const <InferenceProbeTensor>[
                InferenceProbeTensor(CtdModelEvidence.inputShape),
              ],
            ) ??
            target(
              OnnxModelStore.ppocrDetDetectionManifestId,
              'model',
              square640,
            ) ??
            target(
              OnnxModelStore.ocrManifestId,
              'det',
              square640,
              hashSuffix: '#det',
            ) ??
            target(
              OnnxModelStore.bubbleSegmentationManifestId,
              'model',
              const <InferenceProbeTensor>[
                InferenceProbeTensor(<int>[1, 3, bubble, bubble]),
              ],
            ),
      InferenceDomain.inpainting =>
        imageTranslationSetting.inpaintingModelId.value ==
                OnnxModelStore.bigLamaInt8InpaintManifestId
            ? target(
              OnnxModelStore.bigLamaInt8InpaintManifestId,
              'model',
              const <InferenceProbeTensor>[
                InferenceProbeTensor(<int>[1, 3, 512, 512], name: 'image'),
                InferenceProbeTensor(<int>[1, 1, 512, 512], name: 'mask'),
              ],
            )
            : target(
              OnnxModelStore.miganInpaintManifestId,
              'model',
              const <InferenceProbeTensor>[
                InferenceProbeTensor(
                  <int>[1, 3, 512, 512],
                  name: 'image',
                  uint8: true,
                ),
                InferenceProbeTensor(
                  <int>[1, 1, 512, 512],
                  name: 'mask',
                  uint8: true,
                ),
              ],
            ),
    };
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
    InferenceDomain.inpainting =>
      imageTranslationSetting.inpaintingModelId.value,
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
        .where(
          (ort.OrtProvider provider) =>
              provider != ort.OrtProvider.CUDA &&
              provider != ort.OrtProvider.TENSOR_RT,
        )
        .map((ort.OrtProvider provider) => provider.name)
        .join(' / ');
    return providers.isEmpty ? 'ONNX Runtime unavailable' : providers;
  }

  Future<void> refreshDetection() async {
    final Stopwatch stopwatch = Stopwatch()..start();
    runtimeReady.value = await OnnxRuntime.instance.initialize();
    _refreshAvailableBackends();
    await OnnxModelStore.instance.refreshInstalledState(force: true);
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
    _probeScheduler.reset();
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
        final String nextModelId = superResolutionSetting.onnxModelId.value;
        if (nextModelId.isNotEmpty) {
          unawaited(enqueuePrecompile(nextModelId));
        }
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
        ort.OrtProvider.OPEN_VINO => InferenceBackend.openvino,
        ort.OrtProvider.NNAPI => InferenceBackend.nnapi,
        ort.OrtProvider.QNN => InferenceBackend.qnn,
        ort.OrtProvider.CORE_ML => InferenceBackend.coreml,
        ort.OrtProvider.XNNPACK => InferenceBackend.xnnpack,
        _ => null,
      };
}
