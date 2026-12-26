import 'dart:async';

import 'package:get/get.dart';

import '../../../../service/engine/fish_audio_host_probe.dart';
import '../../../../service/engine/fish_audio_model_catalog.dart';
import '../../../../service/engine/fish_audio_model_store.dart';
import '../../../../service/engine/model_catalog.dart';
import '../../../../service/engine/voice_runtime_installer.dart';
import '../../../../service/path_service.dart';
import '../../../../setting/fish_audio_setting.dart';
import '../../../../utils/toast_util.dart';

/// Long-lived controller for Fish Audio 3 & 2 host probing, recommendations,
/// downloads, and runtime configuration. Keeping this alive outside the widget
/// prevents navigating away from cancelling an active multi-GB download.
class FishAudioController extends GetxController {
  FishAudioController({
    FishAudioHostProbe? probe,
    FishAudioModelStore? store,
    String? storagePathOverride,
  }) : _probe = probe ?? FishAudioHostProbe(),
       store = store ?? FishAudioModelStore.instance,
       _storagePathOverride = storagePathOverride;

  static FishAudioController? _instance;

  static FishAudioController get instance =>
      _instance ??= FishAudioController();

  final FishAudioHostProbe _probe;
  final FishAudioModelStore store;
  final String? _storagePathOverride;

  FishAudioHostEnvironment? hostEnv;
  bool probing = false;
  bool _initialized = false;

  List<FishAudioModelRecommendation> recommended =
      const <FishAudioModelRecommendation>[];
  List<FishAudioModelRecommendation> all =
      const <FishAudioModelRecommendation>[];

  final Map<String, ModelInstallState> states = <String, ModelInstallState>{};
  final Map<String, FishAudioDownloadProgress> progress =
      <String, FishAudioDownloadProgress>{};
  final Map<String, String> errors = <String, String>{};
  final Set<String> activeDownloads = <String>{};

  /// Models whose runtime is being installed, with the download fraction or
  /// null while it is being set up.
  final Map<String, double?> runtimeInstalls = <String, double?>{};
  final Map<String, bool> runtimeReady = <String, bool>{};

  bool isDownloading(String modelId) => activeDownloads.contains(modelId);

  String get resolvedStoragePath {
    if (_storagePathOverride != null) return _storagePathOverride;
    try {
      return store.rootDirectory.path;
    } on Object {
      try {
        return pathService.jhFishAudioModelDir.path;
      } on Object {
        return '';
      }
    }
  }

  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    _initialized = true;
    await refreshEnvironmentAndStates();
  }

  Future<void> refreshEnvironmentAndStates() async {
    probing = true;
    update();
    try {
      final FishAudioHostEnvironment env = await _probe.probe(
        storagePath: resolvedStoragePath,
      );
      hostEnv = env;
      final FishAudioEvaluationResult eval =
          FishAudioModelCatalog.evaluateForHost(env);
      recommended = eval.recommended;
      all = eval.all;
      await refreshStates();
    } on Object catch (error) {
      errors['__probe__'] = error.toString();
    } finally {
      probing = false;
      update();
    }
  }

  Future<void> refreshStates([String? modelId]) async {
    final Iterable<FishAudioModelDescriptor> models =
        modelId == null
            ? FishAudioModelCatalog.models
            : FishAudioModelCatalog.models.where(
              (FishAudioModelDescriptor m) => m.id == modelId,
            );
    for (final FishAudioModelDescriptor model in models) {
      try {
        states[model.id] = await store.installState(model.id);
        if (states[model.id] == ModelInstallState.ready) {
          runtimeReady[model.id] = await store.runtimeReady(
            model,
            endpointUrl: fishAudioSetting.endpointUrl.value,
          );
        }
      } on Object {
        states[model.id] = ModelInstallState.notInstalled;
      }
    }
    update();
  }

  Future<void> downloadModel(String modelId) async {
    if (activeDownloads.contains(modelId)) {
      return;
    }
    activeDownloads.add(modelId);
    errors.remove(modelId);
    states[modelId] = ModelInstallState.validating;
    update();

    try {
      await store.download(
        modelId,
        preferDomesticMirror: fishAudioSetting.preferDomesticMirror.value,
        bypassProxyForMirror: fishAudioSetting.bypassProxyForMirror.value,
        threads: fishAudioSetting.downloadThreads.value,
        autoConfigure: fishAudioSetting.autoConfigureOnDownload.value,
        endpointUrl: fishAudioSetting.endpointUrl.value,
        onProgress: (FishAudioDownloadProgress event) {
          progress[modelId] = event;
          update();
        },
      );
      states[modelId] = ModelInstallState.ready;
      if (fishAudioSetting.autoConfigureOnDownload.value) {
        await fishAudioSetting.saveSelectedModelId(modelId);
        await fishAudioSetting.saveEnabled(true);
      }
      progress.remove(modelId);
      await _ensureRuntime(modelId);
      toast('fishAudioDownloadComplete'.tr);
    } on FishAudioModelDownloadCancelled {
      states[modelId] = await store.installState(modelId);
    } on Object catch (error) {
      errors[modelId] = error.toString();
      states[modelId] = await store.installState(modelId);
    } finally {
      activeDownloads.remove(modelId);
      progress.remove(modelId);
      update();
    }
  }

  bool needsRuntimeInstall(FishAudioModelDescriptor model) =>
      runtimeReady[model.id] == false &&
      store.runtime.canInstall(model.runtimeKind);

  Future<void> installRuntime(String modelId) async {
    if (!activeDownloads.add(modelId)) {
      return;
    }
    errors.remove(modelId);
    update();
    try {
      await _ensureRuntime(modelId);
    } finally {
      activeDownloads.remove(modelId);
      update();
    }
  }

  /// A failure is shown on the model, which itself stays usable.
  Future<void> _ensureRuntime(String modelId) async {
    final FishAudioModelDescriptor? model = FishAudioModelCatalog.find(modelId);
    if (model == null) {
      return;
    }
    final String endpointUrl = fishAudioSetting.endpointUrl.value;
    try {
      await store.ensureRuntime(
        model,
        endpointUrl: endpointUrl,
        preferDomesticMirror: fishAudioSetting.preferDomesticMirror.value,
        bypassProxyForMirror: fishAudioSetting.bypassProxyForMirror.value,
        onProgress: (double? fraction) {
          runtimeInstalls[modelId] = fraction;
          update();
        },
      );
    } on VoiceRuntimeInstallCancelled {
      // The page offers the installation again.
    } on Object catch (error) {
      errors[modelId] = '${'fishAudioRuntimeFailed'.tr}: $error';
    } finally {
      runtimeInstalls.remove(modelId);
    }
    // One runtime serves several models.
    await refreshStates();
  }

  Future<void> cancelDownload(String modelId) async {
    await store.cancel(modelId);
    update();
  }

  Future<void> deleteModel(String modelId) async {
    try {
      await store.delete(modelId);
      errors.remove(modelId);
      states[modelId] = ModelInstallState.notInstalled;
      if (fishAudioSetting.selectedModelId.value == modelId) {
        await fishAudioSetting.saveSelectedModelId(null);
      }
      update();
    } on Object catch (error) {
      errors[modelId] = error.toString();
      update();
    }
  }

  Future<void> configureModel(String modelId) async {
    final FishAudioModelDescriptor? model = FishAudioModelCatalog.find(modelId);
    if (model == null) return;
    try {
      await store.writeRuntimeConfig(
        model,
        endpointUrl: fishAudioSetting.endpointUrl.value,
      );
      await fishAudioSetting.saveSelectedModelId(modelId);
      await fishAudioSetting.saveEnabled(true);
      toast('fishAudioConfigured'.tr);
      update();
    } on Object catch (error) {
      errors[modelId] = error.toString();
      update();
    }
  }
}
