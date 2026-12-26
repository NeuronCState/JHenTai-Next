import 'dart:convert';

import 'package:get/get.dart';
import 'package:jhentai/src/enum/config_enum.dart';

import '../service/jh_service.dart';
import '../service/inference/inference_probe.dart';
import '../service/inference/inference_safety.dart';
import '../service/log.dart';

/// 全局"推理后端"设置：OCR 与图像超分共用一个入口。
InferenceSetting inferenceSetting = InferenceSetting();

/// 后端选择模式。
enum InferenceBackendMode {
  /// 自动检测：按平台与可用性挑选最佳后端，GPU 不可用时回退 CPU。
  auto,

  /// 手动指定：使用 [InferenceSetting.preferredBackend]。
  manual,

  /// 强制 CPU。
  cpu,
}

/// 推理后端（执行提供器）。顺序即各平台探测时的优先级参考。
enum InferenceBackend {
  auto,

  /// 通用 CPU 后端（所有平台兜底）。
  cpu,

  /// Windows DirectX 12 —— 通吃 NVIDIA / AMD / Intel。
  directml,

  /// Intel CPU/GPU（Linux）。
  openvino,

  /// Android Neural Network API（API 27+，可路由到 NPU/GPU/DSP）。
  nnapi,

  /// 高通 QNN（Hexagon NPU / HTP，Android）。
  qnn,

  /// Apple CoreML（iOS / macOS，Metal GPU + Apple Neural Engine）。
  coreml,

  /// Vulkan（ncnn-vulkan 超分使用，桌面）。
  vulkan,

  /// 浮点加速 CPU 后端（ARM 设备常用）。
  xnnpack,
}

/// 使用推理后端的业务领域。
enum InferenceDomain {
  /// 图片文字识别（图片翻译的 OCR 阶段）。
  ocr,

  /// 图像超分（Real-ESRGAN / CUGAN）。
  superResolution,

  /// 文本区域 / 气泡检测（CTD / YOLO 气泡分割）。
  detection,

  /// 文字背景擦除修复（MI-GAN）。
  inpainting,
}

class InferenceSetting
    with JHLifeCircleBeanWithConfigStorage
    implements JHLifeCircleBean {
  /// 后端选择模式。
  final Rx<InferenceBackendMode> mode = InferenceBackendMode.auto.obs;

  /// 手动模式下指定的后端。
  final Rx<InferenceBackend> preferredBackend = InferenceBackend.auto.obs;

  /// Android 上是否允许 NNAPI 硬件加速（不可用时自动回退 CPU）。
  ///
  /// It is opt-in because NNAPI faults can terminate native code before Dart
  /// gets a chance to catch an exception.
  final RxBool enableNnapi = false.obs;

  /// 后端不可用时是否允许回退 CPU。
  final RxBool enableCpuFallback = true.obs;

  /// 最近一次从 ONNX Runtime 读取到的 provider 摘要。
  final RxnString detectedDeviceLabel = RxnString();

  /// 最近一次实际运行时/模型探测耗时摘要。
  final RxnString benchmarkSummary = RxnString();

  static const int maxRecords = 48;

  /// Accelerator canaries by [InferenceCanaryKey.stableId]. A `running` record
  /// left behind by an earlier process counts as one interruption.
  final RxMap<String, InferenceCanaryRecord> canaryRecords =
      <String, InferenceCanaryRecord>{}.obs;

  /// First-use probe results by [InferenceCanaryKey.stableId].
  final RxMap<String, InferenceProbeRecord> probeRecords =
      <String, InferenceProbeRecord>{}.obs;

  /// Crash markers of the probe's accelerator phase, kept apart so that a real
  /// run succeeding does not forgive a probe that kills the process.
  final Map<String, InferenceCanaryRecord> probeMarkers =
      <String, InferenceCanaryRecord>{};

  final InferenceTaskQueue _saveQueue = InferenceTaskQueue();

  @override
  ConfigEnum get configEnum => ConfigEnum.inferenceSetting;

  @override
  void applyBeanConfig(String configString) {
    final Map<String, dynamic> config = jsonDecode(configString);
    mode.value = InferenceBackendMode.values.firstWhere(
      (value) => value.name == config['mode'],
      orElse: () => InferenceBackendMode.auto,
    );
    preferredBackend.value = InferenceBackend.values.firstWhere(
      (value) => value.name == config['preferredBackend'],
      orElse: () => InferenceBackend.auto,
    );
    // Missing legacy values are migrated to the safe CPU-only default.
    enableNnapi.value = config['enableNnapi'] ?? false;
    enableCpuFallback.value = config['enableCpuFallback'] ?? true;
    detectedDeviceLabel.value = config['detectedDeviceLabel'];
    benchmarkSummary.value = config['benchmarkSummary'];
    // `canary` is the single record written by earlier versions.
    final dynamic rawCanaries =
        config['canaries'] ??
        <dynamic>[if (config['canary'] != null) config['canary']];
    canaryRecords.assignAll(<String, InferenceCanaryRecord>{
      if (rawCanaries is List)
        for (final dynamic raw in rawCanaries)
          if (raw is Map)
            InferenceCanaryRecord.fromJson(raw).key.stableId:
                InferenceCanaryRecord.fromJson(raw),
    });
    final Map<String, InferenceProbeRecord> probes =
        <String, InferenceProbeRecord>{};
    final dynamic rawProbes = config['probes'];
    if (rawProbes is List) {
      for (final dynamic raw in rawProbes) {
        if (raw is Map && raw['key'] is Map && raw['outcome'] is Map) {
          final InferenceProbeRecord record = InferenceProbeRecord.fromJson(
            raw,
          );
          probes[record.key.stableId] = record;
        }
      }
    }
    probeRecords.assignAll(probes);
    final dynamic rawMarkers = config['probeMarkers'];
    probeMarkers
      ..clear()
      ..addAll(<String, InferenceCanaryRecord>{
        if (rawMarkers is List)
          for (final dynamic raw in rawMarkers)
            if (raw is Map)
              InferenceCanaryRecord.fromJson(raw).key.stableId:
                  InferenceCanaryRecord.fromJson(raw),
      });
  }

  @override
  String toConfigString() => jsonEncode({
    'mode': mode.value.name,
    'preferredBackend': preferredBackend.value.name,
    'enableNnapi': enableNnapi.value,
    'enableCpuFallback': enableCpuFallback.value,
    'detectedDeviceLabel': detectedDeviceLabel.value,
    'benchmarkSummary': benchmarkSummary.value,
    'canaries':
        canaryRecords.values
            .map((InferenceCanaryRecord r) => r.toJson())
            .toList(),
    'probes':
        probeRecords.values
            .map((InferenceProbeRecord r) => r.toJson())
            .toList(),
    'probeMarkers':
        probeMarkers.values
            .map((InferenceCanaryRecord r) => r.toJson())
            .toList(),
  });

  @override
  Future<void> doInitBean() async {}

  @override
  Future<void> doAfterBeanReady() async {}

  Future<void> saveMode(InferenceBackendMode value) async {
    log.debug('saveInferenceBackendMode:$value');
    mode.value = value;
    await saveBeanConfig();
  }

  Future<void> savePreferredBackend(InferenceBackend value) async {
    log.debug('saveInferencePreferredBackend:$value');
    preferredBackend.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableNnapi(bool value) async {
    log.debug('saveInferenceEnableNnapi:$value');
    enableNnapi.value = value;
    await saveBeanConfig();
  }

  Future<void> saveEnableCpuFallback(bool value) async {
    log.debug('saveInferenceEnableCpuFallback:$value');
    enableCpuFallback.value = value;
    await saveBeanConfig();
  }

  Future<void> saveDetectedDeviceLabel(String? value) async {
    log.debug('saveInferenceDetectedDeviceLabel:$value');
    detectedDeviceLabel.value = value;
    await saveBeanConfig();
  }

  Future<void> saveBenchmarkSummary(String? value) async {
    log.debug('saveInferenceBenchmarkSummary:$value');
    benchmarkSummary.value = value;
    await saveBeanConfig();
  }

  InferenceCanaryRecord? canaryFor(InferenceCanaryKey key) =>
      canaryRecords[key.stableId] ?? canaryRecords[key.withoutDomain.stableId];

  InferenceProbeRecord? probeFor(InferenceCanaryKey key) =>
      probeRecords[key.stableId];

  Future<void> saveCanaryStarted(
    InferenceCanaryKey key, {
    int interruptions = 0,
  }) => _putCanary(
    key,
    InferenceCanaryStatus.running,
    interruptions: interruptions,
  );

  Future<void> saveCanarySucceeded(InferenceCanaryKey key) =>
      _putCanary(key, InferenceCanaryStatus.succeeded);

  Future<void> saveCanaryFailed(
    InferenceCanaryKey key,
    Object error, {
    int interruptions = 0,
  }) => _putCanary(
    key,
    InferenceCanaryStatus.failed,
    reason: error.toString(),
    interruptions: interruptions,
  );

  Future<void> restoreCanary(
    InferenceCanaryKey key,
    InferenceCanaryRecord? previous,
  ) async {
    canaryRecords.remove(key.stableId);
    if (previous != null) {
      canaryRecords[previous.key.stableId] = previous;
    }
    await _persist();
  }

  /// Writes or, with a null [marker], removes a probe crash marker.
  Future<void> setProbeMarker(
    InferenceCanaryKey key,
    InferenceCanaryRecord? marker,
  ) async {
    probeMarkers.remove(key.stableId);
    if (marker != null) {
      probeMarkers[key.stableId] = marker;
    }
    while (probeMarkers.length > maxRecords) {
      probeMarkers.remove(probeMarkers.keys.first);
    }
    await _persist();
  }

  Future<void> saveProbe(InferenceProbeRecord record) async {
    probeRecords.remove(record.key.stableId);
    probeRecords[record.key.stableId] = record;
    while (probeRecords.length > maxRecords) {
      probeRecords.remove(probeRecords.keys.first);
    }
    await _persist();
  }

  /// Forgets canaries and probe results, of one domain or all. Legacy records
  /// without a domain are dropped either way.
  Future<void> clearRecords({InferenceDomain? domain}) async {
    bool matches(InferenceCanaryKey key) =>
        domain == null || key.domain == domain.name || key.domain.isEmpty;
    canaryRecords.removeWhere(
      (String _, InferenceCanaryRecord r) => matches(r.key),
    );
    probeRecords.removeWhere(
      (String _, InferenceProbeRecord r) => matches(r.key),
    );
    probeMarkers.removeWhere(
      (String _, InferenceCanaryRecord r) => matches(r.key),
    );
    await _persist();
  }

  Future<void> _putCanary(
    InferenceCanaryKey key,
    InferenceCanaryStatus status, {
    String? reason,
    int interruptions = 0,
  }) async {
    canaryRecords[key.stableId] = InferenceCanaryRecord(
      status: status,
      key: key,
      failureReason: reason,
      interruptions: interruptions,
      timestamp: DateTime.now().toUtc().toIso8601String(),
    );
    _trimCanaries(keep: key.stableId);
    await _persist();
  }

  /// Keeps the map bounded. Passed records go first; crash markers last.
  void _trimCanaries({required String keep}) {
    const List<InferenceCanaryStatus> evictionOrder = <InferenceCanaryStatus>[
      InferenceCanaryStatus.succeeded,
      InferenceCanaryStatus.failed,
      InferenceCanaryStatus.running,
    ];
    while (canaryRecords.length > maxRecords) {
      final List<MapEntry<String, InferenceCanaryRecord>> candidates =
          canaryRecords.entries
              .where((entry) => entry.key != keep)
              .toList()
            ..sort((a, b) {
              final int status = evictionOrder
                  .indexOf(a.value.status)
                  .compareTo(evictionOrder.indexOf(b.value.status));
              return status != 0
                  ? status
                  : (a.value.timestamp ?? '').compareTo(
                    b.value.timestamp ?? '',
                  );
            });
      canaryRecords.remove(candidates.first.key);
    }
  }

  /// Serialized so that overlapping domains cannot write an older snapshot
  /// after a newer one.
  Future<void> _persist() => _saveQueue.run(() async {
    await saveBeanConfig();
  });
}

/// 后端的 i18n 展示名（key: `inferenceBackendXxx`）。
extension InferenceBackendLabel on InferenceBackend {
  String get label =>
      'inferenceBackend${name[0].toUpperCase()}${name.substring(1)}'.tr;
}

/// 模式的 i18n 展示名（key: `inferenceModeXxx`）。
extension InferenceBackendModeLabel on InferenceBackendMode {
  String get label =>
      'inferenceMode${name[0].toUpperCase()}${name.substring(1)}'.tr;
}
