import 'dart:async';
import 'dart:io';

import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/enum/config_enum.dart';
import 'package:jhentai/src/service/engine/gguf_model_store.dart';
import 'package:jhentai/src/service/engine/local_translation_model_catalog.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/lan_compute_protocol.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';

/// What has to change before a page can be translated. Null fields keep the
/// user's own choice.
class TranslationSetupPlan {
  const TranslationSetupPlan({
    this.available = true,
    this.ocrEngine,
    this.ocrModelId,
    this.translatorEngine,
    this.localModelId,
    this.downloadOcr = false,
    this.downloadTranslation = false,
  });

  /// False when nothing on this device can ever translate (Lite edition).
  final bool available;
  final ImageOcrEngine? ocrEngine;
  final String? ocrModelId;
  final ImageTranslationEngine? translatorEngine;
  final String? localModelId;
  final bool downloadOcr;
  final bool downloadTranslation;

  bool get needsDownload => downloadOcr || downloadTranslation;
}

/// Picks something that works: a connected computer, then the user's own
/// choice, then Apple's built-in engines, then an installed model, and only
/// then a download. A configured API that the user did not select is never
/// used, since it sends page text elsewhere and may cost money.
TranslationSetupPlan planTranslationSetup({
  required ImageOcrEngine ocrEngine,
  required String ocrModelId,
  required List<String> installedOcrModels,
  required bool remoteOcr,
  required ImageTranslationEngine translatorEngine,
  required bool apiConfigured,
  required String localModelId,
  required List<String> installedLocalModels,
  required bool remoteTranslation,
  required bool appleSystemAi,
  required bool bundledAi,
}) {
  bool available = true;

  ImageOcrEngine? nextOcr;
  String? nextOcrModel;
  bool downloadOcr = false;
  final bool ocrReady =
      ocrEngine == ImageOcrEngine.appleLiveText
          ? appleSystemAi
          : bundledAi && installedOcrModels.contains(ocrModelId);
  if (!remoteOcr && !ocrReady) {
    if (appleSystemAi) {
      nextOcr = ImageOcrEngine.appleLiveText;
    } else if (!bundledAi) {
      available = false;
    } else {
      if (ocrEngine == ImageOcrEngine.appleLiveText) {
        nextOcr = ImageOcrEngine.onnx;
      }
      if (installedOcrModels.isNotEmpty) {
        nextOcrModel = installedOcrModels.first;
      } else {
        nextOcrModel = OnnxModelStore.ocrManifestId;
        downloadOcr = true;
      }
    }
  }

  ImageTranslationEngine? nextTranslator;
  String? nextLocalModel;
  bool downloadTranslation = false;
  final bool translatorReady = switch (translatorEngine) {
    ImageTranslationEngine.api => apiConfigured,
    ImageTranslationEngine.appleOnDevice => appleSystemAi,
    ImageTranslationEngine.localGguf =>
      bundledAi && installedLocalModels.contains(localModelId),
  };
  if (!remoteTranslation && !translatorReady) {
    if (appleSystemAi &&
        translatorEngine != ImageTranslationEngine.localGguf) {
      nextTranslator = ImageTranslationEngine.appleOnDevice;
    } else if (!bundledAi) {
      available = false;
    } else {
      if (translatorEngine != ImageTranslationEngine.localGguf) {
        nextTranslator = ImageTranslationEngine.localGguf;
      }
      if (installedLocalModels.isNotEmpty) {
        nextLocalModel = installedLocalModels.first;
      } else if (appleSystemAi) {
        nextTranslator = ImageTranslationEngine.appleOnDevice;
      } else {
        // An explicitly picked local model is downloaded as picked.
        nextLocalModel =
            translatorEngine == ImageTranslationEngine.localGguf
                ? localModelId
                : LocalTranslationModelCatalog.defaultModelId;
        downloadTranslation = true;
      }
    }
  }

  if (!available) {
    return const TranslationSetupPlan(available: false);
  }
  return TranslationSetupPlan(
    ocrEngine: nextOcr,
    ocrModelId: nextOcrModel,
    translatorEngine: nextTranslator,
    localModelId: nextLocalModel,
    downloadOcr: downloadOcr,
    downloadTranslation: downloadTranslation,
  );
}

enum TranslationSetupStatus { ready, needsDownload, downloading, unavailable }

final ReaderTranslationSetupService readerTranslationSetupService =
    ReaderTranslationSetupService();

/// Makes one-tap translation possible in both readers: picks a working engine,
/// downloads what is missing after the user agreed, and remembers per gallery
/// whether translation is on.
class ReaderTranslationSetupService extends GetxController {
  static const String updateId = 'readerTranslationSetup';

  Future<bool>? _download;
  bool _cancelled = false;
  String? _activeOcrDownload;
  String? _activeLocalDownload;

  bool get isDownloading => _download != null;

  /// 0..1 over everything being downloaded.
  double progress = 0;

  Future<bool> isEnabledFor(String galleryKey) async =>
      await localConfigService.read(
        configKey: ConfigEnum.readerContinuousTranslation,
        subConfigKey: galleryKey,
      ) ==
      'true';

  Future<void> setEnabledFor(String galleryKey, bool enabled) async {
    if (enabled) {
      await localConfigService.write(
        configKey: ConfigEnum.readerContinuousTranslation,
        subConfigKey: galleryKey,
        value: 'true',
      );
    } else {
      await localConfigService.delete(
        configKey: ConfigEnum.readerContinuousTranslation,
        subConfigKey: galleryKey,
      );
    }
  }

  TranslationSetupPlan currentPlan() {
    final OnnxModelStore ocrStore = OnnxModelStore.instance;
    final GgufModelStore localStore = GgufModelStore.instance;
    return planTranslationSetup(
      ocrEngine: imageTranslationSetting.ocrEngine.value,
      ocrModelId: imageTranslationSetting.onnxModelId.value,
      installedOcrModels: <String>[
        for (final String id in const <String>[
          OnnxModelStore.ocrManifestId,
          OnnxModelStore.ocrTinyManifestId,
        ])
          if (!isLiteEdition && ocrStore.isManifestDownloaded(id)) id,
      ],
      remoteOcr: lanSharingRuntime.hasReadyRemoteCompute(
        LanComputeCapability.ocr,
      ),
      translatorEngine: imageTranslationSetting.translatorEngine.value,
      apiConfigured: imageTranslationSetting.isTranslatorConfigured,
      localModelId: imageTranslationSetting.localModelId.value,
      installedLocalModels: <String>[
        if (!isLiteEdition)
          for (final ModelDescriptor model in localStore.catalog.models)
            if (localStore.isInstalledSync(model.id)) model.id,
      ],
      remoteTranslation: lanSharingRuntime.hasReadyRemoteCompute(
        LanComputeCapability.translation,
      ),
      appleSystemAi:
          kEnableAppleSystemAi && (Platform.isIOS || Platform.isMacOS),
      bundledAi: !isLiteEdition,
    );
  }

  /// Applies whatever makes translation work right away, without downloading.
  Future<TranslationSetupStatus> prepare() async {
    if (isDownloading) {
      return TranslationSetupStatus.downloading;
    }
    final TranslationSetupPlan plan = currentPlan();
    if (!plan.available) {
      return TranslationSetupStatus.unavailable;
    }
    if (plan.needsDownload) {
      return TranslationSetupStatus.needsDownload;
    }
    await _apply(plan);
    return TranslationSetupStatus.ready;
  }

  /// Name and size of each missing model, for the one question asked.
  List<({String name, String size})> missingModels() {
    final TranslationSetupPlan plan = currentPlan();
    return <({String name, String size})>[
      if (plan.downloadOcr) _ocrDescription(plan.ocrModelId!),
      if (plan.downloadTranslation) _localDescription(plan.localModelId!),
    ];
  }

  /// Downloads the missing models and applies them. Returns whether
  /// translation is ready afterwards; false after [cancelDownload].
  Future<bool> downloadMissing() =>
      _download ??= _downloadMissing().whenComplete(() {
        _download = null;
        _activeOcrDownload = null;
        _activeLocalDownload = null;
        update(<Object>[updateId]);
      });

  Future<bool> _downloadMissing() async {
    _cancelled = false;
    progress = 0;
    final TranslationSetupPlan plan = currentPlan();
    if (!plan.available) {
      return false;
    }
    update(<Object>[updateId]);
    final int total =
        (plan.downloadOcr ? 1 : 0) + (plan.downloadTranslation ? 1 : 0);
    int finished = 0;
    void report(int received, int size) {
      final double next =
          (finished + (size > 0 ? (received / size).clamp(0.0, 1.0) : 0.0)) /
          total;
      // Whole percents only: this is called for every network chunk.
      if ((next * 100).floor() != (progress * 100).floor()) {
        progress = next;
        update(<Object>[updateId]);
      }
    }

    try {
      if (plan.downloadOcr) {
        _activeOcrDownload = plan.ocrModelId;
        await OnnxModelStore.instance.downloadManifest(
          plan.ocrModelId!,
          onProgress: (_, int received, int size) => report(received, size),
        );
        _activeOcrDownload = null;
        finished++;
      }
      if (_cancelled) {
        return false;
      }
      if (plan.downloadTranslation) {
        _activeLocalDownload = plan.localModelId;
        await GgufModelStore.instance.download(
          plan.localModelId!,
          onProgress:
              (GgufDownloadProgress value) =>
                  report(value.totalReceivedBytes, value.totalBytes),
        );
        _activeLocalDownload = null;
        finished++;
      }
    } on Object catch (error, stack) {
      if (!_cancelled) {
        log.error('Reader translation model download failed', error, stack);
        rethrow;
      }
    }
    if (_cancelled) {
      return false;
    }
    if (currentPlan().needsDownload) {
      throw StateError('Translation models are missing after the download');
    }
    await _apply(plan);
    return true;
  }

  /// A partly downloaded translation model is kept and resumed next time.
  void cancelDownload() {
    if (!isDownloading) {
      return;
    }
    _cancelled = true;
    final String? ocr = _activeOcrDownload;
    if (ocr != null) {
      OnnxModelStore.instance.cancelDownload(ocr);
    }
    final String? local = _activeLocalDownload;
    if (local != null) {
      unawaited(GgufModelStore.instance.cancel(local));
    }
  }

  Future<void> _apply(TranslationSetupPlan plan) async {
    if (plan.ocrEngine != null) {
      await imageTranslationSetting.saveOcrEngine(plan.ocrEngine!);
    }
    if (plan.ocrModelId != null) {
      await imageTranslationSetting.saveOnnxModelId(plan.ocrModelId!);
    }
    if (plan.localModelId != null) {
      await imageTranslationSetting.saveLocalModelId(plan.localModelId!);
    }
    if (plan.translatorEngine != null) {
      await imageTranslationSetting.saveTranslatorEngine(
        plan.translatorEngine!,
      );
    }
  }

  static ({String name, String size}) _ocrDescription(String id) {
    final OnnxModelManifest manifest =
        OnnxModelStore.instance.manifestOf(id) ??
        OnnxModelStore.instance.manifestOf(OnnxModelStore.ocrManifestId)!;
    return (
      name: manifest.displayName,
      size: '${(manifest.totalBytes / (1024 * 1024)).ceil()} MB',
    );
  }

  static ({String name, String size}) _localDescription(String id) {
    final ModelDescriptor? model = GgufModelStore.instance.catalog.find(id);
    return (
      name: model?.displayName ?? id,
      // The catalog label carries a source note in brackets.
      size:
          model?.artifacts
              .map(
                (ModelArtifactDescriptor artifact) =>
                    artifact.sizeLabel?.split(' (').first,
              )
              .whereType<String>()
              .join(' + ') ??
          '',
    );
  }
}
