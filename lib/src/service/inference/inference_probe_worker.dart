import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;

import 'inference_probe.dart';
import 'inference_safety.dart';
import 'inference_task.dart';
import 'onnx_runtime.dart';

/// One model input filled with a fixed, image-like pattern.
class InferenceProbeTensor {
  const InferenceProbeTensor(this.shape, {this.name, this.uint8 = false});

  /// Falls back to the session's input order when null.
  final String? name;
  final List<int> shape;
  final bool uint8;

  int get length => shape.fold<int>(1, (int a, int b) => a * b);

  TypedData data() {
    final int width = shape.last;
    int value(int index) => (index % width * 7 + index ~/ width * 13) % 97;
    if (uint8) {
      return Uint8List.fromList(
        List<int>.generate(length, (int i) => value(i) * 2),
      );
    }
    final Float32List result = Float32List(length);
    for (int i = 0; i < length; i++) {
      result[i] = value(i) / 96;
    }
    return result;
  }
}

class InferenceProbeRequest {
  const InferenceProbeRequest({
    required this.modelPath,
    required this.fingerprint,
    required this.inputs,
    required this.cpu,
    required this.accelerator,
    required this.tolerance,
    this.baseline,
  });

  final String modelPath;
  final String fingerprint;
  final List<InferenceProbeTensor> inputs;
  final InferenceProbeConfiguration cpu;
  final InferenceProbeConfiguration accelerator;
  final InferenceProbeConfiguration? baseline;
  final double tolerance;

  Map<String, dynamic> _toMap() {
    Map<String, dynamic> configuration(InferenceProbeConfiguration value) =>
        <String, dynamic>{
          'providers':
              value.providers.map((ort.OrtProvider p) => p.name).toList(),
          'config': value.config.toMap(),
        };
    return <String, dynamic>{
      'modelPath': modelPath,
      'fingerprint': fingerprint,
      'tolerance': tolerance,
      'cpu': configuration(cpu),
      'accelerator': configuration(accelerator),
      if (baseline != null) 'baseline': configuration(baseline!),
      'inputs': <Map<String, dynamic>>[
        for (final InferenceProbeTensor input in inputs)
          <String, dynamic>{
            'name': input.name,
            'shape': input.shape,
            'uint8': input.uint8,
          },
      ],
    };
  }
}

/// Runs [request] on a dedicated background isolate. [beforeAccelerator] runs
/// on this isolate (to persist the crash marker) and is awaited by the worker.
Future<InferenceProbeOutcome> runInferenceProbeInIsolate(
  InferenceProbeRequest request, {
  required InferenceCancellationToken token,
  required Future<void> Function() beforeAccelerator,
  Duration timeout = const Duration(minutes: 5),
}) async {
  final ui.RootIsolateToken? rootToken = ServicesBinding.rootIsolateToken;
  if (rootToken == null) {
    throw StateError('inference probe requires a root isolate token');
  }
  token.throwIfCancelled();
  final ReceivePort port = ReceivePort();
  final Completer<InferenceProbeOutcome> completer =
      Completer<InferenceProbeOutcome>();
  SendPort? worker;
  void cancelWorker() => worker?.send('cancel');

  final StreamSubscription<dynamic> subscription = port.listen((
    dynamic message,
  ) async {
    if (message is! Map) {
      if (!completer.isCompleted) {
        completer.completeError(StateError('inference probe isolate exited'));
      }
      return;
    }
    switch (message['op']) {
      case 'ready':
        worker = message['port'] as SendPort;
        if (token.isCancelled) {
          cancelWorker();
        }
      case 'accelerating':
        try {
          await beforeAccelerator();
          worker?.send('ack');
        } catch (_) {
          cancelWorker();
        }
      case 'done':
        if (!completer.isCompleted) {
          completer.complete(
            InferenceProbeOutcome.fromJson(message['outcome'] as Map),
          );
        }
      case 'cancelled':
        if (!completer.isCompleted) {
          completer.completeError(
            const InferenceCancelledException('probe cancelled'),
          );
        }
      case 'error':
        if (!completer.isCompleted) {
          completer.completeError(StateError('${message['detail']}'));
        }
    }
  });
  final Timer poll = Timer.periodic(const Duration(milliseconds: 100), (_) {
    if (token.isCancelled) {
      cancelWorker();
    }
  });
  try {
    await Isolate.spawn(_inferenceProbeMain, (
      rootToken,
      port.sendPort,
      request._toMap(),
    ), onExit: port.sendPort);
    return await completer.future.timeout(
      timeout,
      onTimeout: () {
        cancelWorker();
        throw StateError('inference probe timed out');
      },
    );
  } finally {
    poll.cancel();
    await subscription.cancel();
    port.close();
  }
}

Future<void> _inferenceProbeMain(
  (ui.RootIsolateToken, SendPort, Map<String, dynamic>) args,
) async {
  final (
    ui.RootIsolateToken rootToken,
    SendPort reply,
    Map<String, dynamic> request,
  ) = args;
  BackgroundIsolateBinaryMessenger.ensureInitialized(rootToken);
  final ReceivePort commands = ReceivePort();
  final InferenceCancellationToken token = InferenceCancellationToken();
  final Completer<void> ack = Completer<void>();
  commands.listen((dynamic message) {
    if (message == 'cancel') {
      token.cancel('probe cancelled');
    }
    if ((message == 'ack' || message == 'cancel') && !ack.isCompleted) {
      ack.complete();
    }
  });
  reply.send(<String, dynamic>{'op': 'ready', 'port': commands.sendPort});

  final OnnxRuntime runtime = OnnxRuntime(log: noopOnnxRuntimeLog);
  try {
    InferenceProbeConfiguration configuration(Map<dynamic, dynamic> map) => (
      providers: <ort.OrtProvider>[
        for (final dynamic name in map['providers'] as List)
          ort.OrtProvider.values.byName(name as String),
      ],
      config: InferenceSessionSafetyConfig.fromMap(map['config'] as Map),
    );

    final InferenceProbeOutcome outcome = await measureInferenceProbe(
      cpu: configuration(request['cpu'] as Map),
      accelerator: configuration(request['accelerator'] as Map),
      baseline:
          request['baseline'] == null
              ? null
              : configuration(request['baseline'] as Map),
      tolerance: request['tolerance'] as double,
      token: token,
      beforeAccelerator: () async {
        reply.send(<String, dynamic>{'op': 'accelerating'});
        await ack.future;
        token.throwIfCancelled();
      },
      createSession: (
        List<ort.OrtProvider> providers,
        InferenceSessionSafetyConfig config,
      ) async {
        final ort.OrtSession? session = await runtime.session(
          request['modelPath'] as String,
          modelFingerprint: request['fingerprint'] as String,
          providers: providers,
          safetyConfig: config,
        );
        if (session == null) {
          throw StateError(
            runtime.sessionErrorFor(<String>[
                  request['modelPath'] as String,
                ]) ??
                'session unavailable',
          );
        }
        return _OrtProbeSession.create(
          runtime,
          session,
          <InferenceProbeTensor>[
            for (final dynamic input in request['inputs'] as List)
              InferenceProbeTensor(
                List<int>.from((input as Map)['shape'] as List),
                name: input['name'] as String?,
                uint8: input['uint8'] as bool,
              ),
          ],
        );
      },
    );
    reply.send(<String, dynamic>{'op': 'done', 'outcome': outcome.toJson()});
  } on InferenceCancelledException {
    reply.send(<String, dynamic>{'op': 'cancelled'});
  } catch (e) {
    reply.send(<String, dynamic>{'op': 'error', 'detail': '$e'});
  } finally {
    await runtime.dispose();
    commands.close();
  }
}

class _OrtProbeSession implements InferenceProbeSession {
  _OrtProbeSession(this._runtime, this._session, this._inputs);

  final OnnxRuntime _runtime;
  final ort.OrtSession _session;
  final Map<String, ort.OrtValue> _inputs;

  static Future<_OrtProbeSession> create(
    OnnxRuntime runtime,
    ort.OrtSession session,
    List<InferenceProbeTensor> tensors,
  ) async {
    final Map<String, ort.OrtValue> inputs = <String, ort.OrtValue>{};
    for (int i = 0; i < tensors.length; i++) {
      final InferenceProbeTensor tensor = tensors[i];
      inputs[tensor.name ?? session.inputNames[i]] = await ort.OrtValue.fromList(
        tensor.data(),
        tensor.shape,
      );
    }
    return _OrtProbeSession(runtime, session, inputs);
  }

  Map<String, ort.OrtValue> _outputs = <String, ort.OrtValue>{};

  Future<void> _releaseOutputs() async {
    for (final ort.OrtValue value in _outputs.values) {
      await value.dispose();
    }
    _outputs = <String, ort.OrtValue>{};
  }

  @override
  Future<void> run() async {
    await _releaseOutputs();
    _outputs = await _runtime.run(_session, _inputs);
  }

  @override
  Future<List<num>> readOutput() async {
    final List<num> flattened = <num>[];
    for (final String name in _session.outputNames) {
      final List<dynamic> values = await _outputs[name]!.asFlattenedList();
      flattened.addAll(values.cast<num>());
    }
    return flattened;
  }

  @override
  Future<void> close() async {
    await _releaseOutputs();
    for (final ort.OrtValue value in _inputs.values) {
      await value.dispose();
    }
  }
}
