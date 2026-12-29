import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:jhentai/src/service/engine/ctd_engine_adapter.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/inference/bubble_segmentation_inference_engine.dart';
import 'package:jhentai/src/service/inference/ctd_model_evidence.dart';
import 'package:jhentai/src/service/inference/ctd_onnx_inference_engine.dart';
import 'package:jhentai/src/service/inference/inference_exception.dart';
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/inference_task.dart';
import 'package:jhentai/src/service/inference/inpainting_inference_engine.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/ppocr_det_inference_engine.dart';
import 'package:jhentai/src/service/inference/onnx_ocr_engine.dart'
    show OnnxProviderResolver;
import 'package:jhentai/src/service/inference/onnx_runtime.dart';

/// Runs heavy vision ONNX tasks (CTD text detection, YOLO11 bubble
/// segmentation, and MI-GAN inpainting) on a dedicated background isolate so
/// Android/desktop UI threads never freeze or trigger ANR.
class OnnxVisionWorker {
  OnnxVisionWorker._(this._workerPort);

  final SendPort _workerPort;
  int _nextCallId = 1;
  bool _closed = false;
  final Set<Completer<dynamic>> _inflight = <Completer<dynamic>>{};

  /// Spawns the worker isolate and waits for its handshake.
  static Future<OnnxVisionWorker> spawn() async {
    final ui.RootIsolateToken? token = ServicesBinding.rootIsolateToken;
    if (token == null) {
      throw StateError('ONNX vision worker requires a root isolate token');
    }
    final ReceivePort handshakePort = ReceivePort();
    final Completer<OnnxVisionWorker> completer = Completer<OnnxVisionWorker>();
    handshakePort.listen((dynamic message) {
      if (message is Map &&
          message['op'] == 'ready' &&
          message['port'] is SendPort &&
          !completer.isCompleted) {
        completer.complete(OnnxVisionWorker._(message['port'] as SendPort));
      }
    });
    unawaited(
      Isolate.spawn(onnxVisionWorkerMain, (token, handshakePort.sendPort)),
    );
    try {
      return await completer.future.timeout(
        const Duration(seconds: 15),
        onTimeout: () => throw StateError('ONNX vision worker failed to start'),
      );
    } finally {
      handshakePort.close();
    }
  }

  Future<CtdDetectionOutput> detectCtd({
    required CtdOnnxModelInfo model,
    required List<ort.OrtProvider> providers,
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) async {
    final Object? raw = await _invoke(
      op: 'ctd',
      payload: <String, dynamic>{
        'modelPath': model.modelPath,
        'fingerprint': model.fingerprint,
        'providers': providers.map((ort.OrtProvider p) => p.name).toList(),
        'imagePath': imagePath,
        'safetyConfig': safetyConfig.toMap(),
      },
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
    return CtdDetectionOutput(polygonMasks: _decodePolygonMasks(raw));
  }

  Future<CtdDetectionOutput> detectPpocrDet({
    required PpocrDetOnnxModelInfo model,
    required List<ort.OrtProvider> providers,
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) async {
    final Object? raw = await _invoke(
      op: 'ppocr_det',
      payload: <String, dynamic>{
        'modelPath': model.modelPath,
        'fingerprint': model.fingerprint,
        'providers': providers.map((ort.OrtProvider p) => p.name).toList(),
        'imagePath': imagePath,
        'safetyConfig': safetyConfig.toMap(),
      },
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
    return CtdDetectionOutput(polygonMasks: _decodePolygonMasks(raw));
  }

  static List<PolygonMask> _decodePolygonMasks(Object? raw) {
    final Map<dynamic, dynamic> map = raw as Map<dynamic, dynamic>;
    return (map['masks'] as List)
        .cast<Map<dynamic, dynamic>>()
        .map(
          (Map<dynamic, dynamic> item) => PolygonMask(
            confidence: (item['confidence'] as num).toDouble(),
            points: (item['points'] as List)
                .cast<Map<dynamic, dynamic>>()
                .map(
                  (Map<dynamic, dynamic> pt) => EnginePoint(
                    x: (pt['x'] as num).toDouble(),
                    y: (pt['y'] as num).toDouble(),
                  ),
                )
                .toList(growable: false),
          ),
        )
        .toList(growable: false);
  }

  Future<DetectionResult> detectBubbles({
    required BubbleSegmentationModelInfo model,
    required List<ort.OrtProvider> providers,
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) async {
    final Object? raw = await _invoke(
      op: 'bubble',
      payload: <String, dynamic>{
        'modelPath': model.modelPath,
        'fingerprint': model.fingerprint,
        'providers': providers.map((ort.OrtProvider p) => p.name).toList(),
        'imagePath': imagePath,
        'safetyConfig': safetyConfig.toMap(),
      },
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
    final Map<dynamic, dynamic> map = raw as Map<dynamic, dynamic>;
    final List<DetectedTextRegion> regions = (map['regions'] as List)
        .cast<Map<dynamic, dynamic>>()
        .map(
          (Map<dynamic, dynamic> item) => DetectedTextRegion(
            left: (item['left'] as num).toDouble(),
            top: (item['top'] as num).toDouble(),
            width: (item['width'] as num).toDouble(),
            height: (item['height'] as num).toDouble(),
            confidence: (item['confidence'] as num).toDouble(),
          ),
        )
        .toList(growable: false);
    return DetectionResult(regions: regions);
  }

  Future<void> inpaintMigan({
    required MiganOnnxModelInfo model,
    required List<ort.OrtProvider> providers,
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) => _inpaintWithOp(
    op: 'migan',
    model: model,
    providers: providers,
    inputPath: inputPath,
    outputPath: outputPath,
    polygonMasks: polygonMasks,
    cancellationToken: cancellationToken,
    safetyConfig: safetyConfig,
    onProgress: onProgress,
  );

  Future<void> inpaintBigLama({
    required MiganOnnxModelInfo model,
    required List<ort.OrtProvider> providers,
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) => _inpaintWithOp(
    op: 'biglama_int8',
    model: model,
    providers: providers,
    inputPath: inputPath,
    outputPath: outputPath,
    polygonMasks: polygonMasks,
    cancellationToken: cancellationToken,
    safetyConfig: safetyConfig,
    onProgress: onProgress,
  );

  Future<void> _inpaintWithOp({
    required String op,
    required MiganOnnxModelInfo model,
    required List<ort.OrtProvider> providers,
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    required InferenceCancellationToken cancellationToken,
    required InferenceSessionSafetyConfig safetyConfig,
    InferenceProgressCallback? onProgress,
  }) async {
    await _invoke(
      op: op,
      payload: <String, dynamic>{
        'modelPath': model.modelPath,
        'fingerprint': model.fingerprint,
        'providers': providers.map((ort.OrtProvider p) => p.name).toList(),
        'inputPath': inputPath,
        'outputPath': outputPath,
        'masks': polygonMasks
            .map(
              (PolygonMask mask) => <String, dynamic>{
                'confidence': mask.confidence,
                'points': mask.points
                    .map(
                      (EnginePoint pt) => <String, double>{
                        'x': pt.x,
                        'y': pt.y,
                      },
                    )
                    .toList(growable: false),
              },
            )
            .toList(growable: false),
        'safetyConfig': safetyConfig.toMap(),
      },
      cancellationToken: cancellationToken,
      onProgress: onProgress,
    );
  }

  Future<Object?> _invoke({
    required String op,
    required Map<String, dynamic> payload,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) async {
    if (_closed) {
      throw StateError('ONNX vision worker is closed');
    }
    final int callId = _nextCallId++;
    final ReceivePort callPort = ReceivePort();
    final Completer<Object?> completer = Completer<Object?>();
    late final Timer pollTimer;
    late final StreamSubscription<dynamic> subscription;
    subscription = callPort.listen((dynamic message) {
      if (message is! Map) {
        return;
      }
      final dynamic progress = message['progress'];
      if (progress is double) {
        onProgress?.call(progress);
        return;
      }
      if (message['done'] == true) {
        if (message['ok'] == true) {
          completer.complete(message['result']);
        } else {
          completer.completeError(
            _mapWorkerError(
              message['code'] as String?,
              message['detail'] as String?,
            ),
          );
        }
        subscription.cancel();
        callPort.close();
        pollTimer.cancel();
      }
    });
    _workerPort.send(<String, dynamic>{
      ...payload,
      'op': op,
      'id': callId,
      'reply': callPort.sendPort,
    });
    pollTimer = Timer.periodic(const Duration(milliseconds: 100), (_) {
      if (cancellationToken.isCancelled) {
        _workerPort.send(<String, dynamic>{'op': 'cancel', 'id': callId});
      }
    });
    _inflight.add(completer);
    try {
      return await completer.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          _workerPort.send(<String, dynamic>{'op': 'cancel', 'id': callId});
          throw StateError('ONNX vision worker timed out');
        },
      );
    } finally {
      _inflight.remove(completer);
      pollTimer.cancel();
      subscription.cancel();
      callPort.close();
    }
  }

  Future<void> closeSessions() async {
    if (_closed) {
      return;
    }
    await _sendControl('closeSessions');
  }

  Future<void> dispose() async {
    if (_closed) {
      return;
    }
    _closed = true;
    final Object disposeError = StateError('ONNX vision worker disposed');
    for (final Completer<dynamic> completer in _inflight.toList()) {
      if (!completer.isCompleted) {
        completer.completeError(disposeError);
      }
    }
    _inflight.clear();
    await _sendControl('dispose');
  }

  Future<void> _sendControl(String op) async {
    final ReceivePort replyPort = ReceivePort();
    _workerPort.send(<String, dynamic>{
      'op': op,
      'reply': replyPort.sendPort,
    });
    try {
      await replyPort.first.timeout(const Duration(seconds: 5));
    } on TimeoutException {
      // Worker is shutting down or already terminated.
    } finally {
      replyPort.close();
    }
  }

  Object _mapWorkerError(String? code, String? detail) {
    return switch (code) {
      'cancelled' => InferenceCancelledException(detail ?? 'cancelled'),
      'not_ready' => InferenceNotReadyException(detail ?? 'onnx-vision'),
      _ => StateError(detail ?? 'ONNX vision worker failed'),
    };
  }
}

/// Coordinates the background [OnnxVisionWorker] with serialized execution,
/// hardware acceleration, Canary crash protection, and CPU fallback.
class OnnxVisionIsolateRunner {
  OnnxVisionIsolateRunner({
    required this.detectionProviderResolver,
    required this.inpaintingProviderResolver,
    required this.detectionSafetyConfigResolver,
    required this.inpaintingSafetyConfigResolver,
    this.onDetectionCanaryStarted,
    this.onDetectionCanarySucceeded,
    this.onDetectionCanaryFailed,
    this.onInpaintingCanaryStarted,
    this.onInpaintingCanarySucceeded,
    this.onInpaintingCanaryFailed,
  });

  final OnnxProviderResolver detectionProviderResolver;
  final OnnxProviderResolver inpaintingProviderResolver;
  final InferenceSessionSafetyConfig Function(String modelHash)
  detectionSafetyConfigResolver;
  final InferenceSessionSafetyConfig Function(String modelHash)
  inpaintingSafetyConfigResolver;
  final InferenceCanaryLifecycle? onDetectionCanaryStarted;
  final InferenceCanaryLifecycle? onDetectionCanarySucceeded;
  final InferenceCanaryFailureLifecycle? onDetectionCanaryFailed;
  final InferenceCanaryLifecycle? onInpaintingCanaryStarted;
  final InferenceCanaryLifecycle? onInpaintingCanarySucceeded;
  final InferenceCanaryFailureLifecycle? onInpaintingCanaryFailed;

  OnnxVisionWorker? _worker;
  Future<OnnxVisionWorker>? _spawnFuture;
  final InferenceTaskQueue _queue = InferenceTaskQueue();

  bool isModelReady(String manifestId) {
    final String? path =
        OnnxModelStore.instance.manifestFilePaths(manifestId)?['model'];
    final String? fingerprint = OnnxModelStore.instance.fingerprintOf(
      manifestId,
    );
    return OnnxModelStore.instance.installStates[manifestId] ==
            OnnxModelInstallState.ready &&
        fingerprint != null &&
        fingerprint.isNotEmpty &&
        path != null &&
        File(path).existsSync();
  }

  Future<CtdDetectionOutput> detectCtd({
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) => _queue.run(() async {
    final String manifestId = OnnxModelStore.ctdDetectionManifestId;
    final CtdOnnxModelInfo model = _ctdModel();
    final List<ort.OrtProvider> primaryProviders = detectionProviderResolver();
    final InferenceSessionSafetyConfig primarySafety =
        detectionSafetyConfigResolver(model.fingerprint);
    final OnnxVisionWorker worker = await _ensureWorker();
    return runOnnxWithCpuFallback<CtdDetectionOutput>(
      primaryProviders: primaryProviders,
      primarySafetyConfig: primarySafety,
      modelHash: model.fingerprint,
      onAcceleratorStarted: onDetectionCanaryStarted,
      onAcceleratorSucceeded: onDetectionCanarySucceeded,
      onAcceleratorFailed: onDetectionCanaryFailed,
      resetAcceleratedSessions: worker.closeSessions,
      isCancelledError: (Object error) => error is InferenceCancelledException,
      throwIfCancelled: cancellationToken.throwIfCancelled,
      attempt: ({required providers, required safetyConfig}) async {
        cancellationToken.throwIfCancelled();
        if (model.modelPath == null ||
            !isModelReady(manifestId) ||
            providers.isEmpty) {
          throw InferenceNotReadyException(manifestId);
        }
        return worker.detectCtd(
          model: model,
          providers: providers,
          imagePath: imagePath,
          cancellationToken: cancellationToken,
          safetyConfig: safetyConfig,
          onProgress: onProgress,
        );
      },
    );
  });

  bool isPpocrDetReady() =>
      isModelReady(OnnxModelStore.ppocrDetDetectionManifestId) ||
      _ocrDetFallbackModel() != null;

  Future<CtdDetectionOutput> detectPpocrDet({
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) => _queue.run(() async {
    final PpocrDetOnnxModelInfo model = _ppocrDetModel();
    final List<ort.OrtProvider> primaryProviders = detectionProviderResolver();
    final InferenceSessionSafetyConfig primarySafety =
        detectionSafetyConfigResolver(model.fingerprint);
    final OnnxVisionWorker worker = await _ensureWorker();
    return runOnnxWithCpuFallback<CtdDetectionOutput>(
      primaryProviders: primaryProviders,
      primarySafetyConfig: primarySafety,
      modelHash: model.fingerprint,
      onAcceleratorStarted: onDetectionCanaryStarted,
      onAcceleratorSucceeded: onDetectionCanarySucceeded,
      onAcceleratorFailed: onDetectionCanaryFailed,
      resetAcceleratedSessions: worker.closeSessions,
      isCancelledError: (Object error) => error is InferenceCancelledException,
      throwIfCancelled: cancellationToken.throwIfCancelled,
      attempt: ({required providers, required safetyConfig}) async {
        cancellationToken.throwIfCancelled();
        if (model.modelPath == null ||
            !isPpocrDetReady() ||
            providers.isEmpty) {
          throw const InferenceNotReadyException(
            OnnxModelStore.ppocrDetDetectionManifestId,
          );
        }
        return worker.detectPpocrDet(
          model: model,
          providers: providers,
          imagePath: imagePath,
          cancellationToken: cancellationToken,
          safetyConfig: safetyConfig,
          onProgress: onProgress,
        );
      },
    );
  });

  Future<DetectionResult> detectBubbles({
    required String imagePath,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) => _queue.run(() async {
    final String manifestId = OnnxModelStore.bubbleSegmentationManifestId;
    final BubbleSegmentationModelInfo model = _bubbleModel();
    final List<ort.OrtProvider> primaryProviders = detectionProviderResolver();
    final InferenceSessionSafetyConfig primarySafety =
        detectionSafetyConfigResolver(model.fingerprint);
    final OnnxVisionWorker worker = await _ensureWorker();
    return runOnnxWithCpuFallback<DetectionResult>(
      primaryProviders: primaryProviders,
      primarySafetyConfig: primarySafety,
      modelHash: model.fingerprint,
      onAcceleratorStarted: onDetectionCanaryStarted,
      onAcceleratorSucceeded: onDetectionCanarySucceeded,
      onAcceleratorFailed: onDetectionCanaryFailed,
      resetAcceleratedSessions: worker.closeSessions,
      isCancelledError: (Object error) => error is InferenceCancelledException,
      throwIfCancelled: cancellationToken.throwIfCancelled,
      attempt: ({required providers, required safetyConfig}) async {
        cancellationToken.throwIfCancelled();
        if (model.modelPath == null ||
            !isModelReady(manifestId) ||
            providers.isEmpty) {
          throw InferenceNotReadyException(manifestId);
        }
        return worker.detectBubbles(
          model: model,
          providers: providers,
          imagePath: imagePath,
          cancellationToken: cancellationToken,
          safetyConfig: safetyConfig,
          onProgress: onProgress,
        );
      },
    );
  });

  Future<void> inpaintMigan({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) => _queue.run(() async {
    final String manifestId = OnnxModelStore.miganInpaintManifestId;
    final MiganOnnxModelInfo model = _miganModel();
    final List<ort.OrtProvider> primaryProviders = inpaintingProviderResolver();
    final InferenceSessionSafetyConfig primarySafety =
        inpaintingSafetyConfigResolver(model.fingerprint);
    final OnnxVisionWorker worker = await _ensureWorker();
    await runOnnxWithCpuFallback<void>(
      primaryProviders: primaryProviders,
      primarySafetyConfig: primarySafety,
      modelHash: model.fingerprint,
      onAcceleratorStarted: onInpaintingCanaryStarted,
      onAcceleratorSucceeded: onInpaintingCanarySucceeded,
      onAcceleratorFailed: onInpaintingCanaryFailed,
      resetAcceleratedSessions: worker.closeSessions,
      isCancelledError: (Object error) => error is InferenceCancelledException,
      throwIfCancelled: cancellationToken.throwIfCancelled,
      attempt: ({required providers, required safetyConfig}) async {
        cancellationToken.throwIfCancelled();
        if (model.modelPath == null ||
            !isModelReady(manifestId) ||
            providers.isEmpty) {
          throw InferenceNotReadyException(manifestId);
        }
        return worker.inpaintMigan(
          model: model,
          providers: providers,
          inputPath: inputPath,
          outputPath: outputPath,
          polygonMasks: polygonMasks,
          cancellationToken: cancellationToken,
          safetyConfig: safetyConfig,
          onProgress: onProgress,
        );
      },
    );
  });

  Future<void> inpaintBigLama({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    required InferenceCancellationToken cancellationToken,
    InferenceProgressCallback? onProgress,
  }) => _queue.run(() async {
    final String manifestId = OnnxModelStore.bigLamaInt8InpaintManifestId;
    final MiganOnnxModelInfo model = _bigLamaModel();
    final List<ort.OrtProvider> primaryProviders = inpaintingProviderResolver();
    final InferenceSessionSafetyConfig primarySafety =
        inpaintingSafetyConfigResolver(model.fingerprint);
    final OnnxVisionWorker worker = await _ensureWorker();
    await runOnnxWithCpuFallback<void>(
      primaryProviders: primaryProviders,
      primarySafetyConfig: primarySafety,
      modelHash: model.fingerprint,
      onAcceleratorStarted: onInpaintingCanaryStarted,
      onAcceleratorSucceeded: onInpaintingCanarySucceeded,
      onAcceleratorFailed: onInpaintingCanaryFailed,
      resetAcceleratedSessions: worker.closeSessions,
      isCancelledError: (Object error) => error is InferenceCancelledException,
      throwIfCancelled: cancellationToken.throwIfCancelled,
      attempt: ({required providers, required safetyConfig}) async {
        cancellationToken.throwIfCancelled();
        if (model.modelPath == null ||
            !isModelReady(manifestId) ||
            providers.isEmpty) {
          throw InferenceNotReadyException(manifestId);
        }
        return worker.inpaintBigLama(
          model: model,
          providers: providers,
          inputPath: inputPath,
          outputPath: outputPath,
          polygonMasks: polygonMasks,
          cancellationToken: cancellationToken,
          safetyConfig: safetyConfig,
          onProgress: onProgress,
        );
      },
    );
  });

  Future<void> closeSessions() async {
    final OnnxVisionWorker? worker = _worker;
    if (worker != null) {
      await worker.closeSessions();
    }
  }

  Future<void> dispose() async {
    final OnnxVisionWorker? worker = _worker;
    _worker = null;
    if (worker != null) {
      await worker.dispose();
    }
  }

  Future<OnnxVisionWorker> _ensureWorker() {
    final OnnxVisionWorker? existing = _worker;
    if (existing != null) {
      return Future<OnnxVisionWorker>.value(existing);
    }
    return _spawnFuture ??= OnnxVisionWorker.spawn()
        .then((OnnxVisionWorker spawned) {
          _worker = spawned;
          return spawned;
        })
        .whenComplete(() => _spawnFuture = null);
  }

  CtdOnnxModelInfo _ctdModel() {
    final String id = OnnxModelStore.ctdDetectionManifestId;
    return CtdOnnxModelInfo(
      modelPath: OnnxModelStore.instance.manifestFilePaths(id)?['model'],
      fingerprint: OnnxModelStore.instance.fingerprintOf(id) ?? '',
    );
  }

  PpocrDetOnnxModelInfo _ppocrDetModel() {
    const String id = OnnxModelStore.ppocrDetDetectionManifestId;
    if (isModelReady(id)) {
      return PpocrDetOnnxModelInfo(
        modelPath: OnnxModelStore.instance.manifestFilePaths(id)?['model'],
        fingerprint: OnnxModelStore.instance.fingerprintOf(id) ?? '',
      );
    }
    return _ocrDetFallbackModel() ??
        const PpocrDetOnnxModelInfo(modelPath: null, fingerprint: '');
  }

  PpocrDetOnnxModelInfo? _ocrDetFallbackModel() {
    const String ocrId = OnnxModelStore.ocrManifestId;
    if (OnnxModelStore.instance.installStates[ocrId] !=
        OnnxModelInstallState.ready) {
      return null;
    }
    final String? path =
        OnnxModelStore.instance.manifestFilePaths(ocrId)?['det'];
    final String? fingerprint = OnnxModelStore.instance.fingerprintOf(ocrId);
    if (path == null ||
        fingerprint == null ||
        fingerprint.isEmpty ||
        !File(path).existsSync()) {
      return null;
    }
    return PpocrDetOnnxModelInfo(
      modelPath: path,
      fingerprint: '$fingerprint#det',
    );
  }

  BubbleSegmentationModelInfo _bubbleModel() {
    final String id = OnnxModelStore.bubbleSegmentationManifestId;
    return BubbleSegmentationModelInfo(
      modelPath: OnnxModelStore.instance.manifestFilePaths(id)?['model'],
      fingerprint: OnnxModelStore.instance.fingerprintOf(id) ?? '',
    );
  }

  MiganOnnxModelInfo _miganModel() {
    final String id = OnnxModelStore.miganInpaintManifestId;
    return MiganOnnxModelInfo(
      modelPath: OnnxModelStore.instance.manifestFilePaths(id)?['model'],
      fingerprint: OnnxModelStore.instance.fingerprintOf(id) ?? '',
    );
  }

  MiganOnnxModelInfo _bigLamaModel() {
    final String id = OnnxModelStore.bigLamaInt8InpaintManifestId;
    return MiganOnnxModelInfo(
      modelPath: OnnxModelStore.instance.manifestFilePaths(id)?['model'],
      fingerprint: OnnxModelStore.instance.fingerprintOf(id) ?? '',
    );
  }
}

/// [InpaintingInferenceEngine] implementation for Big-LaMa INT8 backed by
/// [OnnxVisionIsolateRunner].
class OnnxVisionBigLamaInpaintingEngine implements InpaintingInferenceEngine {
  OnnxVisionBigLamaInpaintingEngine({required OnnxVisionIsolateRunner runner})
    : _runner = runner;

  final OnnxVisionIsolateRunner _runner;

  @override
  String get displayName => 'ONNX · Big-LaMa INT8 (Worker)';

  @override
  bool get isReady =>
      _runner.isModelReady(OnnxModelStore.bigLamaInt8InpaintManifestId) &&
      _runner.inpaintingProviderResolver().isNotEmpty;

  @override
  Future<void> inpaint({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    InferenceCancellationToken? cancellationToken,
    void Function(double progress)? onProgress,
  }) => _runner.inpaintBigLama(
    inputPath: inputPath,
    outputPath: outputPath,
    polygonMasks: polygonMasks,
    cancellationToken: cancellationToken ?? InferenceCancellationToken(),
    onProgress: onProgress,
  );
}

/// [InpaintingInferenceEngine] implementation backed by [OnnxVisionIsolateRunner].
class OnnxVisionInpaintingEngine implements InpaintingInferenceEngine {
  OnnxVisionInpaintingEngine({required OnnxVisionIsolateRunner runner})
    : _runner = runner;

  final OnnxVisionIsolateRunner _runner;

  @override
  String get displayName => 'ONNX · MI-GAN Pipeline V2 (Worker)';

  @override
  bool get isReady =>
      _runner.isModelReady(OnnxModelStore.miganInpaintManifestId) &&
      _runner.inpaintingProviderResolver().isNotEmpty;

  @override
  Future<void> inpaint({
    required String inputPath,
    required String outputPath,
    required List<PolygonMask> polygonMasks,
    InferenceCancellationToken? cancellationToken,
    void Function(double progress)? onProgress,
  }) => _runner.inpaintMigan(
    inputPath: inputPath,
    outputPath: outputPath,
    polygonMasks: polygonMasks,
    cancellationToken: cancellationToken ?? InferenceCancellationToken(),
    onProgress: onProgress,
  );
}

Future<void> onnxVisionWorkerMain((ui.RootIsolateToken, SendPort) args) async {
  final (ui.RootIsolateToken token, SendPort helloPort) = args;
  BackgroundIsolateBinaryMessenger.ensureInitialized(token);
  final ReceivePort commandPort = ReceivePort();
  helloPort.send(<String, dynamic>{
    'op': 'ready',
    'port': commandPort.sendPort,
  });
  final OnnxRuntime runtime = OnnxRuntime(log: noopOnnxRuntimeLog);
  await runtime.initialize();
  final Map<int, InferenceCancellationToken> tokens =
      <int, InferenceCancellationToken>{};
  await for (final dynamic message in commandPort) {
    if (message is! Map) {
      continue;
    }
    switch (message['op'] as String? ?? '') {
      case 'ctd':
      case 'ppocr_det':
      case 'bubble':
      case 'migan':
      case 'biglama_int8':
        final int id = message['id'] as int;
        final SendPort reply = message['reply'] as SendPort;
        final InferenceCancellationToken cancelToken =
            InferenceCancellationToken();
        tokens[id] = cancelToken;
        unawaited(
          _handleVisionTask(
            runtime,
            message,
            cancelToken,
            reply,
            () => tokens.remove(id),
          ),
        );
      case 'cancel':
        final Object? id = message['id'];
        if (id is int) {
          tokens[id]?.cancel('cancelled');
        }
      case 'closeSessions':
        for (final InferenceCancellationToken cancelToken in tokens.values) {
          cancelToken.cancel('session closed');
        }
        await runtime.closeSessions();
        (message['reply'] as SendPort?)?.send(<String, dynamic>{'done': true});
      case 'dispose':
        for (final InferenceCancellationToken cancelToken in tokens.values) {
          cancelToken.cancel('disposed');
        }
        await runtime.closeSessions();
        (message['reply'] as SendPort?)?.send(<String, dynamic>{'done': true});
        return;
    }
  }
}

List<ort.OrtProvider> _parseProviders(List<dynamic> rawNames) => rawNames
    .map(
      (dynamic name) => ort.OrtProvider.values.firstWhere(
        (ort.OrtProvider provider) => provider.name == name.toString(),
        orElse: () => ort.OrtProvider.CPU,
      ),
    )
    .toList(growable: false);

Future<void> _handleVisionTask(
  OnnxRuntime runtime,
  Map<dynamic, dynamic> message,
  InferenceCancellationToken token,
  SendPort reply,
  void Function() onFinished,
) async {
  try {
    final String op = message['op'] as String;
    final List<ort.OrtProvider> providers = _parseProviders(
      (message['providers'] as List?) ?? const <dynamic>[],
    );
    final InferenceSessionSafetyConfig safetyConfig =
        InferenceSessionSafetyConfig.fromMap(
          (message['safetyConfig'] as Map?) ?? const <String, dynamic>{},
        );
    final String? modelPath = message['modelPath'] as String?;
    final String fingerprint = message['fingerprint'] as String? ?? '';
    void reportProgress(double progress) =>
        reply.send(<String, dynamic>{'progress': progress});

    if (op == 'ctd') {
      final CtdOnnxInferenceEngine engine = CtdOnnxInferenceEngine(
        runtime: runtime,
        providerResolver: () => providers,
        safetyConfig: InferenceSessionSafetyConfig(
          useArena: safetyConfig.useArena,
          providerOptions: safetyConfig.providerOptions,
          sessionConfigEntries: safetyConfig.sessionConfigEntries,
          mlComputeUnits: safetyConfig.mlComputeUnits,
          requireStaticShapes: true,
          inputShape: CtdModelEvidence.inputShape,
          memoryBudgetBytes: safetyConfig.memoryBudgetBytes,
          maxInputPixels: safetyConfig.maxInputPixels,
        ),
        modelResolver:
            () => CtdOnnxModelInfo(
              modelPath: modelPath,
              fingerprint: fingerprint,
            ),
      );
      final CtdDetectionOutput output = await engine.detect(
        message['imagePath'] as String,
        cancellationToken: token,
        onProgress: reportProgress,
      );
      reply.send(<String, dynamic>{
        'done': true,
        'ok': true,
        'result': _encodePolygonMasks(output.polygonMasks),
      });
    } else if (op == 'ppocr_det') {
      final PpocrDetOnnxInferenceEngine engine = PpocrDetOnnxInferenceEngine(
        runtime: runtime,
        providerResolver: () => providers,
        safetyConfig: InferenceSessionSafetyConfig(
          useArena: safetyConfig.useArena,
          providerOptions: safetyConfig.providerOptions,
          sessionConfigEntries: safetyConfig.sessionConfigEntries,
          mlComputeUnits: safetyConfig.mlComputeUnits,
          requireStaticShapes: false,
          memoryBudgetBytes: safetyConfig.memoryBudgetBytes,
          maxInputPixels: safetyConfig.maxInputPixels,
        ),
        modelResolver:
            () => PpocrDetOnnxModelInfo(
              modelPath: modelPath,
              fingerprint: fingerprint,
            ),
      );
      final CtdDetectionOutput output = await engine.detect(
        message['imagePath'] as String,
        cancellationToken: token,
        onProgress: reportProgress,
      );
      reply.send(<String, dynamic>{
        'done': true,
        'ok': true,
        'result': _encodePolygonMasks(output.polygonMasks),
      });
    } else if (op == 'bubble') {
      final BubbleSegmentationInferenceEngine engine =
          BubbleSegmentationInferenceEngine(
            runtime: runtime,
            providerResolver: () => providers,
            safetyConfig: InferenceSessionSafetyConfig(
              useArena: safetyConfig.useArena,
              providerOptions: safetyConfig.providerOptions,
              sessionConfigEntries: safetyConfig.sessionConfigEntries,
              mlComputeUnits: safetyConfig.mlComputeUnits,
              requireStaticShapes: true,
              inputShape: const <int>[
                1,
                3,
                BubbleSegmentationInferenceEngine.inputSize,
                BubbleSegmentationInferenceEngine.inputSize,
              ],
              memoryBudgetBytes: safetyConfig.memoryBudgetBytes,
              maxInputPixels: safetyConfig.maxInputPixels,
            ),
            modelResolver:
                () => BubbleSegmentationModelInfo(
                  modelPath: modelPath,
                  fingerprint: fingerprint,
                ),
          );
      final DetectionResult result = await engine.detect(
        message['imagePath'] as String,
        cancellationToken: token,
        onProgress: reportProgress,
      );
      reply.send(<String, dynamic>{
        'done': true,
        'ok': true,
        'result': <String, dynamic>{
          'regions': result.regions
              .map(
                (DetectedTextRegion r) => <String, dynamic>{
                  'left': r.left,
                  'top': r.top,
                  'width': r.width,
                  'height': r.height,
                  'confidence': r.confidence,
                },
              )
              .toList(growable: false),
        },
      });
    } else if (op == 'migan' || op == 'biglama_int8') {
      final List<PolygonMask> masks =
          ((message['masks'] as List?) ?? const <dynamic>[])
              .cast<Map<dynamic, dynamic>>()
              .map(
                (Map<dynamic, dynamic> item) => PolygonMask(
                  confidence: (item['confidence'] as num).toDouble(),
                  points: (item['points'] as List)
                      .cast<Map<dynamic, dynamic>>()
                      .map(
                        (Map<dynamic, dynamic> pt) => EnginePoint(
                          x: (pt['x'] as num).toDouble(),
                          y: (pt['y'] as num).toDouble(),
                        ),
                      )
                      .toList(growable: false),
                ),
              )
              .toList(growable: false);
      final InpaintingInferenceEngine engine =
          op == 'biglama_int8'
              ? BigLamaInt8OnnxInpaintingInferenceEngine(
                runtime: runtime,
                providerResolver: () => providers,
                safetyConfig: safetyConfig,
                modelResolver:
                    () => MiganOnnxModelInfo(
                      modelPath: modelPath,
                      fingerprint: fingerprint,
                    ),
              )
              : MiganOnnxInpaintingInferenceEngine(
                runtime: runtime,
                providerResolver: () => providers,
                safetyConfig: safetyConfig,
                modelResolver:
                    () => MiganOnnxModelInfo(
                      modelPath: modelPath,
                      fingerprint: fingerprint,
                    ),
              );
      await engine.inpaint(
        inputPath: message['inputPath'] as String,
        outputPath: message['outputPath'] as String,
        polygonMasks: masks,
        cancellationToken: token,
        onProgress: reportProgress,
      );
      reply.send(<String, dynamic>{'done': true, 'ok': true, 'result': null});
    }
  } on InferenceCancelledException catch (e) {
    reply.send(<String, dynamic>{
      'done': true,
      'ok': false,
      'code': 'cancelled',
      'detail': e.toString(),
    });
  } on InferenceNotReadyException catch (e) {
    reply.send(<String, dynamic>{
      'done': true,
      'ok': false,
      'code': 'not_ready',
      'detail': e.toString(),
    });
  } catch (e) {
    reply.send(<String, dynamic>{
      'done': true,
      'ok': false,
      'code': 'state',
      'detail': e.toString(),
    });
  } finally {
    onFinished();
  }
}

Map<String, dynamic> _encodePolygonMasks(List<PolygonMask> masks) =>
    <String, dynamic>{
      'masks': masks
          .map(
            (PolygonMask mask) => <String, dynamic>{
              'confidence': mask.confidence,
              'points': mask.points
                  .map(
                    (EnginePoint pt) => <String, double>{'x': pt.x, 'y': pt.y},
                  )
                  .toList(growable: false),
            },
          )
          .toList(growable: false),
    };
