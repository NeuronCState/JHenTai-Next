import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart' as ort;
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/engine/llama_cpp_ffi_engine.dart';
import 'package:jhentai/src/service/engine/llama_server_translation_engine.dart';
import 'package:jhentai/src/service/inference/inference_accelerator_gate.dart';
import 'package:jhentai/src/service/inference/inference_exception.dart';
import 'package:jhentai/src/service/inference/inference_policy.dart';
import 'package:jhentai/src/service/inference/inference_probe.dart';
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/inference_task.dart';
import 'package:jhentai/src/service/inference/super_resolution_engine_resolver.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:lib_llama_cpp_platform_interface/lib_llama_cpp_platform_interface.dart';

/// Records what would be written to the database.
class _Setting extends InferenceSetting {
  String stored = '{}';

  @override
  Future<int> saveBeanConfig() async {
    final String snapshot = toConfigString();
    await Future<void>.delayed(Duration.zero);
    stored = snapshot;
    return 1;
  }

  /// A fresh process reading what was persisted.
  _Setting restart() =>
      _Setting()
        ..stored = stored
        ..applyBeanConfig(stored);
}

InferenceCanaryKey _key(
  InferenceDomain domain, {
  String model = 'model-a',
  String backend = 'coreml',
}) => InferenceCanaryKey(
  domain: domain.name,
  deviceModel: 'device',
  systemVersion: 'os',
  appVersion: '1+1',
  ortVersion: '1.28.0',
  modelHash: model,
  epConfig: jsonEncode(<String, String>{'backend': backend}),
);

const List<ort.OrtProvider> _coreMl = <ort.OrtProvider>[
  ort.OrtProvider.CORE_ML,
  ort.OrtProvider.CPU,
];

InferenceProbeRecord _probe(
  InferenceCanaryKey key,
  InferenceProbeVerdict verdict,
  InferenceProbeCause cause,
) => InferenceProbeRecord(
  key: key,
  outcome: InferenceProbeOutcome(
    verdict: verdict,
    cause: cause,
    tolerance: 0.01,
  ),
  timestamp: '2026-01-01T00:00:00Z',
);

void main() {
  group('platform policy matrix', () {
    final Set<InferenceBackend> everything =
        InferenceBackend.values.toSet()..remove(InferenceBackend.auto);
    const Map<InferencePlatform, List<InferenceBackend>> offered =
        <InferencePlatform, List<InferenceBackend>>{
          InferencePlatform.ios: <InferenceBackend>[
            InferenceBackend.coreml,
            InferenceBackend.xnnpack,
            InferenceBackend.cpu,
          ],
          InferencePlatform.macos: <InferenceBackend>[
            InferenceBackend.coreml,
            InferenceBackend.xnnpack,
            InferenceBackend.cpu,
          ],
          InferencePlatform.windows: <InferenceBackend>[
            InferenceBackend.directml,
            InferenceBackend.cpu,
          ],
          InferencePlatform.linux: <InferenceBackend>[InferenceBackend.cpu],
          InferencePlatform.android: <InferenceBackend>[
            InferenceBackend.xnnpack,
            InferenceBackend.cpu,
            InferenceBackend.nnapi,
            InferenceBackend.qnn,
          ],
        };
    const Map<InferencePlatform, List<InferenceBackend>> automatic =
        <InferencePlatform, List<InferenceBackend>>{
          InferencePlatform.ios: <InferenceBackend>[
            InferenceBackend.coreml,
            InferenceBackend.cpu,
          ],
          InferencePlatform.macos: <InferenceBackend>[
            InferenceBackend.coreml,
            InferenceBackend.cpu,
          ],
          InferencePlatform.windows: <InferenceBackend>[
            InferenceBackend.directml,
            InferenceBackend.cpu,
          ],
          InferencePlatform.linux: <InferenceBackend>[InferenceBackend.cpu],
          InferencePlatform.android: <InferenceBackend>[
            InferenceBackend.xnnpack,
            InferenceBackend.cpu,
          ],
        };

    for (final InferencePlatform platform in offered.keys) {
      test(platform.name, () {
        final List<InferenceBackend> choices = offeredInferenceBackends(
          platform,
          everything,
        );
        expect(choices, offered[platform]);
        expect(
          automaticInferenceBackends(platform, choices),
          automatic[platform],
        );
      });
    }

    test('only reported providers are offered', () {
      expect(
        offeredInferenceBackends(
          InferencePlatform.windows,
          <InferenceBackend>{InferenceBackend.cpu},
        ),
        <InferenceBackend>[InferenceBackend.cpu],
      );
    });

    test('NNAPI leads only once proven, and is probed only when enabled', () {
      final List<InferenceBackend> android = offeredInferenceBackends(
        InferencePlatform.android,
        everything,
      );
      expect(
        automaticInferenceBackends(
          InferencePlatform.android,
          android,
          nnapiProven: true,
        ).first,
        InferenceBackend.nnapi,
      );
      expect(
        probeCandidateBackend(
          InferencePlatform.android,
          android,
          enableNnapi: false,
        ),
        isNull,
      );
      expect(
        probeCandidateBackend(
          InferencePlatform.android,
          android,
          enableNnapi: true,
        ),
        InferenceBackend.nnapi,
      );
      expect(
        probeCandidateBackend(
          InferencePlatform.linux,
          offeredInferenceBackends(InferencePlatform.linux, everything),
          enableNnapi: true,
        ),
        isNull,
      );
    });

    test('CUDA is neither a backend nor a provider', () {
      expect(
        InferenceBackend.values.map((InferenceBackend b) => b.name),
        isNot(contains('cuda')),
      );
      expect(
        InferenceProviderPolicy.providers(
          backend: 'cuda',
          available: <ort.OrtProvider>[
            ort.OrtProvider.CUDA,
            ort.OrtProvider.CPU,
          ],
          enableNnapi: false,
          enableCpuFallback: true,
          canaryBlocked: false,
        ),
        <ort.OrtProvider>[ort.OrtProvider.CPU],
      );
    });
  });

  group('setting migration', () {
    test('a stored CUDA preference becomes auto', () {
      final InferenceSetting setting =
          InferenceSetting()..applyBeanConfig(
            jsonEncode(<String, dynamic>{
              'mode': 'manual',
              'preferredBackend': 'cuda',
              'enableCpuFallback': false,
            }),
          );
      expect(setting.preferredBackend.value, InferenceBackend.auto);
      expect(setting.mode.value, InferenceBackendMode.manual);
      expect(setting.enableCpuFallback.value, isFalse);
      expect(setting.toConfigString(), isNot(contains('cuda')));
    });

    test('the single legacy canary is kept and still blocks', () {
      final InferenceCanaryKey key = _key(InferenceDomain.ocr);
      final InferenceSetting setting =
          InferenceSetting()..applyBeanConfig(
            jsonEncode(<String, dynamic>{
              'canary':
                  InferenceCanaryRecord(
                    status: InferenceCanaryStatus.running,
                    key: key.withoutDomain,
                  ).toJson(),
            }),
          );
      expect(setting.canaryRecords, hasLength(1));
      expect(setting.canaryFor(key)?.status, InferenceCanaryStatus.running);
      expect(
        InferenceAcceleratorGate(setting).blockReason(key, autoMode: true),
        InferenceFallbackReason.crashed,
      );
      expect(setting.toConfigString(), contains('"canaries"'));
    });

    test('records are bounded and crash markers are evicted last', () async {
      final _Setting setting = _Setting();
      final InferenceCanaryKey crashed = _key(
        InferenceDomain.ocr,
        model: 'crashed',
      );
      await setting.saveCanaryStarted(crashed);
      for (int i = 0; i < InferenceSetting.maxRecords + 10; i++) {
        await setting.saveCanarySucceeded(
          _key(InferenceDomain.ocr, model: 'm$i'),
        );
      }
      expect(setting.canaryRecords, hasLength(InferenceSetting.maxRecords));
      expect(setting.canaryFor(crashed), isNotNull);
    });
  });

  group('multi-key canary', () {
    test('a simulated crash blocks only the key that was running', () async {
      final _Setting setting = _Setting();
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      final InferenceCanaryKey ocr = _key(InferenceDomain.ocr);
      final InferenceCanaryKey sr = _key(
        InferenceDomain.superResolution,
        model: 'model-sr',
      );
      await gate.start(sr, providers: _coreMl, autoMode: true);
      await gate.succeeded('superResolution', 'model-sr', _coreMl);
      await gate.start(ocr, providers: _coreMl, autoMode: true);
      // The process dies here.

      final _Setting next = setting.restart();
      final InferenceAcceleratorGate after = InferenceAcceleratorGate(next);
      await expectLater(
        after.start(ocr, providers: _coreMl, autoMode: true),
        throwsA(isA<InferenceAcceleratorBlockedException>()),
      );
      await after.start(sr, providers: _coreMl, autoMode: true);
      // Another model of the crashed domain is unaffected.
      await after.start(
        _key(InferenceDomain.ocr, model: 'model-b'),
        providers: _coreMl,
        autoMode: true,
      );
      expect(next.canaryFor(ocr)?.status, InferenceCanaryStatus.running);

      await after.reset(domain: InferenceDomain.ocr);
      await after.start(ocr, providers: _coreMl, autoMode: true);
    });

    test('overlapping domains do not clobber one another', () async {
      final _Setting setting = _Setting();
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      final InferenceCanaryKey ocr = _key(InferenceDomain.ocr);
      // Same model hash and providers, different domain.
      final InferenceCanaryKey detection = _key(InferenceDomain.detection);
      await Future.wait(<Future<void>>[
        gate.start(ocr, providers: _coreMl, autoMode: true),
        gate.start(detection, providers: _coreMl, autoMode: true),
      ]);
      await gate.failed('ocr', 'model-a', _coreMl, StateError('boom'));
      final _Setting mid = setting.restart();
      expect(mid.canaryFor(ocr)?.status, InferenceCanaryStatus.failed);
      expect(mid.canaryFor(detection)?.status, InferenceCanaryStatus.running);
      await gate.succeeded('detection', 'model-a', _coreMl);
      final _Setting end = setting.restart();
      expect(end.canaryFor(ocr)?.status, InferenceCanaryStatus.failed);
      expect(end.canaryFor(detection)?.status, InferenceCanaryStatus.succeeded);
    });

    test('a failed key is retried once per process', () async {
      final _Setting setting = _Setting();
      final InferenceCanaryKey key = _key(InferenceDomain.ocr);
      await setting.saveCanaryFailed(key, 'earlier');
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      await gate.start(key, providers: _coreMl, autoMode: true);
      await gate.failed('ocr', 'model-a', _coreMl, 'again');
      await expectLater(
        gate.start(key, providers: _coreMl, autoMode: true),
        throwsA(isA<InferenceAcceleratorBlockedException>()),
      );
    });

    test('a cancelled run leaves no crash marker', () async {
      final _Setting setting = _Setting();
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      final InferenceCanaryKey key = _key(InferenceDomain.ocr);
      InferenceProviderPolicy.onAcceleratorCancelled = gate.cancelled;
      addTearDown(
        () => InferenceProviderPolicy.onAcceleratorCancelled = null,
      );
      await expectLater(
        runOnnxWithCpuFallback<void>(
          primaryProviders: _coreMl,
          primarySafetyConfig: InferenceProviderPolicy.sessionConfig(
            backend: 'coreml',
            maxInputPixels: 1,
            memoryBudgetBytes: 1,
          ),
          modelHash: 'model-a',
          onAcceleratorStarted:
              (_, providers) =>
                  gate.start(key, providers: providers, autoMode: true),
          attempt:
              ({required providers, required safetyConfig}) async =>
                  throw const InferenceCancelledException('page closed'),
          resetAcceleratedSessions: () async {},
          isCancelledError: (Object e) => e is InferenceCancelledException,
          throwIfCancelled: () {},
        ),
        throwsA(isA<InferenceCancelledException>()),
      );
      expect(setting.restart().canaryRecords, isEmpty);
    });

    test('a CPU probe verdict blocks in auto mode only', () async {
      final _Setting setting = _Setting();
      final InferenceCanaryKey key = _key(InferenceDomain.ocr);
      await setting.saveProbe(
        _probe(key, InferenceProbeVerdict.cpu, InferenceProbeCause.slower),
      );
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(
        setting.restart(),
      );
      expect(
        gate.blockReason(key, autoMode: true),
        InferenceFallbackReason.probeSlower,
      );
      await expectLater(
        gate.start(key, providers: _coreMl, autoMode: true),
        throwsA(isA<InferenceAcceleratorBlockedException>()),
      );
      await gate.start(key, providers: _coreMl, autoMode: false);
    });

    test('NNAPI needs a winning probe in auto mode', () async {
      final _Setting setting = _Setting();
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      final InferenceCanaryKey key = _key(
        InferenceDomain.ocr,
        backend: 'nnapi',
      );
      expect(
        gate.blockReason(key, autoMode: true, requiresProof: true),
        InferenceFallbackReason.probeUnproven,
      );
      await setting.saveProbe(
        _probe(
          key,
          InferenceProbeVerdict.accelerator,
          InferenceProbeCause.faster,
        ),
      );
      expect(
        gate.blockReason(key, autoMode: true, requiresProof: true),
        isNull,
      );
    });

    test('the probe marker survives a crash and is removed otherwise', () async {
      final _Setting setting = _Setting();
      final InferenceAcceleratorGate gate = InferenceAcceleratorGate(setting);
      final InferenceCanaryKey key = _key(InferenceDomain.detection);
      await setting.saveCanarySucceeded(key);
      final Future<void> Function({required bool completed})? remove =
          await gate.beginProbe(key);
      // The marker outlives the process and the probe is retried once, but
      // probe markers never block real runs.
      final _Setting crashed = setting.restart();
      expect(
        crashed.probeMarkers[key.stableId]?.status,
        InferenceCanaryStatus.running,
      );
      expect(
        InferenceAcceleratorGate(crashed).blockReason(key, autoMode: true),
        isNull,
      );
      expect(InferenceAcceleratorGate(crashed).probeExhausted(key), isFalse);
      // A probe whose process dies again without a success in between is
      // exhausted: it must not run a third time.
      await InferenceAcceleratorGate(crashed).beginProbe(key);
      final _Setting crashedAgain = crashed.restart();
      expect(
        InferenceAcceleratorGate(crashedAgain).probeExhausted(key),
        isTrue,
      );
      expect(
        await InferenceAcceleratorGate(crashedAgain).beginProbe(key),
        isNull,
      );
      expect(gate.blockReason(key, autoMode: true), isNull);
      // A phase that ends without killing the process removes the marker and
      // leaves the canary record of real runs alone.
      await remove?.call(completed: true);
      expect(setting.restart().probeMarkers[key.stableId], isNull);
      expect(
        setting.restart().canaryFor(key)?.status,
        InferenceCanaryStatus.succeeded,
      );
    });
  });

  group('session creation failure', () {
    test('InferenceNotReadyException retries on the CPU', () async {
      final List<List<ort.OrtProvider>> attempts = <List<ort.OrtProvider>>[];
      final List<InferenceSessionSafetyConfig> configs =
          <InferenceSessionSafetyConfig>[];
      final String result = await runOnnxWithCpuFallback<String>(
        primaryProviders: _coreMl,
        primarySafetyConfig: InferenceProviderPolicy.sessionConfig(
          backend: 'coreml',
          maxInputPixels: 64,
          memoryBudgetBytes: 1024,
          freeDimensionOverrides: <String, int>{'height': 8},
          requireStaticShapes: true,
        ),
        modelHash: 'model-a',
        attempt: ({required providers, required safetyConfig}) async {
          attempts.add(providers);
          configs.add(safetyConfig);
          if (providers.first != ort.OrtProvider.CPU) {
            throw const InferenceNotReadyException(
              'onnx-super-resolution',
              reason: 'CoreML compile error',
            );
          }
          return 'cpu';
        },
        resetAcceleratedSessions: () async {},
        isCancelledError: (Object e) => e is InferenceCancelledException,
        throwIfCancelled: () {},
      );
      expect(result, 'cpu');
      expect(attempts.last, <ort.OrtProvider>[ort.OrtProvider.CPU]);
      // The retry is a minimal configuration by design.
      expect(configs.last.freeDimensionOverrides, isNull);
      expect(configs.last.requireStaticShapes, isNull);
      expect(configs.last.providerOptions, isEmpty);
      expect(configs.last.maxInputPixels, 64);
    });

    test('a blocked accelerator runs once on the CPU', () async {
      final List<List<ort.OrtProvider>> attempts = <List<ort.OrtProvider>>[];
      int failures = 0;
      await runOnnxWithCpuFallback<void>(
        primaryProviders: _coreMl,
        primarySafetyConfig: InferenceProviderPolicy.sessionConfig(
          backend: 'coreml',
          maxInputPixels: 1,
          memoryBudgetBytes: 1,
        ),
        modelHash: 'model-a',
        onAcceleratorStarted:
            (_, __) async => throw const InferenceAcceleratorBlockedException(),
        onAcceleratorFailed: (_, __, ___) async => failures++,
        attempt: ({required providers, required safetyConfig}) async {
          attempts.add(providers);
        },
        resetAcceleratedSessions: () async {},
        isCancelledError: (_) => false,
        throwIfCancelled: () {},
      );
      expect(attempts, <List<ort.OrtProvider>>[
        <ort.OrtProvider>[ort.OrtProvider.CPU],
      ]);
      expect(failures, 0);
    });
  });

  group('probe', () {
    InferenceProbeOutcome decide(
      double cpu,
      double accelerator, {
      double error = 0,
      double? baseline,
    }) => decideInferenceProbe(
      cpuMs: cpu,
      acceleratorMs: accelerator,
      outputError: error,
      tolerance: 0.01,
      baselineMs: baseline,
    );

    test('decisions', () {
      expect(decide(100, 50).verdict, InferenceProbeVerdict.accelerator);
      expect(decide(50, 100).verdict, InferenceProbeVerdict.cpu);
      expect(decide(100, 95).verdict, InferenceProbeVerdict.inconclusive);
      expect(decide(100, 10, error: 0.5).cause, InferenceProbeCause.incorrect);
      expect(
        decide(100, 10, error: double.nan).cause,
        InferenceProbeCause.incorrect,
      );
      // Faster than plain CPU but not than the current XNNPACK default.
      expect(decide(100, 60, baseline: 40).verdict, InferenceProbeVerdict.cpu);
    });

    test('output error', () {
      expect(inferenceOutputError(<num>[0, 1], <num>[0, 1]), 0);
      expect(inferenceOutputError(<num>[1000], <num>[1001]), 0.001);
      expect(inferenceOutputError(<num>[0], <num>[double.nan]), double.infinity);
      expect(inferenceOutputError(<num>[0], <num>[0, 0]), double.infinity);
    });

    Future<InferenceProbeOutcome> measure(
      List<String> events, {
      InferenceCancellationToken? token,
      int cpuMs = 40,
      int acceleratorMs = 10,
    }) {
      Duration now = Duration.zero;
      final InferenceSessionSafetyConfig config =
          InferenceProviderPolicy.sessionConfig(
            backend: 'cpu',
            maxInputPixels: 1,
            memoryBudgetBytes: 1,
          );
      return measureInferenceProbe(
        createSession: (providers, _) async {
          final String name = providers.first.name;
          events.add('create $name');
          // Session creation must not count.
          now += const Duration(seconds: 30);
          int runs = 0;
          return _FakeSession(() {
            // Neither must the warm-up run.
            final int ms =
                runs++ == 0
                    ? 5000
                    : providers.first == ort.OrtProvider.CPU
                    ? cpuMs
                    : acceleratorMs;
            now += Duration(milliseconds: ms);
            events.add('run $name');
            token?.cancel('new request');
          });
        },
        cpu: (
          providers: const <ort.OrtProvider>[ort.OrtProvider.CPU],
          config: config,
        ),
        accelerator: (providers: _coreMl, config: config),
        tolerance: 0.01,
        token: token ?? InferenceCancellationToken(),
        beforeAccelerator: () async => events.add('marker'),
        clock: () => now,
      );
    }

    test('times only warmed runs and marks before the accelerator', () async {
      final List<String> events = <String>[];
      final InferenceProbeOutcome outcome = await measure(events);
      expect(outcome.cpuMs, 40);
      expect(outcome.acceleratorMs, 10);
      expect(outcome.verdict, InferenceProbeVerdict.accelerator);
      expect(events.indexOf('marker'), events.indexOf('create CORE_ML') - 1);
      expect(events.indexOf('create CPU'), 0);
    });

    test('is cancellable between runs', () async {
      final List<String> events = <String>[];
      await expectLater(
        measure(events, token: InferenceCancellationToken()),
        throwsA(isA<InferenceCancelledException>()),
      );
      expect(events, <String>['create CPU', 'run CPU']);
    });

    test('scheduler waits for idle and retries after an interruption', () {
      fakeAsync((FakeAsync async) {
        final InferenceProbeScheduler scheduler = InferenceProbeScheduler();
        final List<InferenceCancellationToken> tokens =
            <InferenceCancellationToken>[];
        final Completer<void> first = Completer<void>();
        scheduler.activityStarted();
        scheduler.request('k', (InferenceCancellationToken token) {
          tokens.add(token);
          return tokens.length == 1 ? first.future : Future<void>.value();
        });
        async.elapse(const Duration(minutes: 1));
        expect(tokens, isEmpty);
        scheduler.activityFinished();
        async.elapse(const Duration(seconds: 4));
        expect(tokens, isEmpty);
        async.elapse(const Duration(seconds: 1));
        expect(tokens, hasLength(1));
        scheduler.activityStarted();
        expect(tokens.single.isCancelled, isTrue);
        first.complete();
        scheduler.activityFinished();
        async.elapse(const Duration(seconds: 5));
        expect(tokens, hasLength(2));
        expect(scheduler.hasPending, isFalse);
      });
    });

    test('a deferred probe stays queued without spinning', () {
      fakeAsync((FakeAsync async) {
        final InferenceProbeScheduler scheduler = InferenceProbeScheduler();
        int calls = 0;
        scheduler.request('k', (_) async {
          calls++;
          throw const InferenceProbeDeferred();
        });
        async.elapse(const Duration(minutes: 10));
        expect(calls, 1);
        expect(scheduler.hasPending, isTrue);
      });
    });
  });

  group('Linux super resolution', () {
    test('keeps the preference off Linux and for explicit ONNX', () async {
      int probes = 0;
      Future<NcnnProbeResult> probe() async {
        probes++;
        return const NcnnProbeResult.unusable(
          NcnnUnavailableReason.noVulkanDevice,
        );
      }

      for (final InferencePlatform platform in InferencePlatform.values) {
        expect(
          await resolveSuperResolutionEngine(
            platform: platform,
            preference: SuperResolutionEngine.onnx,
            probe: probe,
          ),
          SuperResolutionEngine.onnx,
        );
        if (platform == InferencePlatform.linux) continue;
        expect(
          await resolveSuperResolutionEngine(
            platform: platform,
            preference: SuperResolutionEngine.ncnnVulkan,
            probe: probe,
          ),
          SuperResolutionEngine.ncnnVulkan,
        );
      }
      expect(probes, 0);
    });

    test('falls back to ONNX with a visible reason', () async {
      expect(
        await resolveSuperResolutionEngine(
          platform: InferencePlatform.linux,
          preference: SuperResolutionEngine.ncnnVulkan,
          probe:
              () async => const NcnnProbeResult.unusable(
                NcnnUnavailableReason.noVulkanDevice,
              ),
        ),
        SuperResolutionEngine.onnx,
      );
      expect(
        ncnnVulkanStatus.value?.reason,
        NcnnUnavailableReason.noVulkanDevice,
      );
    });

    test('classifies the binary output', () {
      NcnnProbeResult classify(int code, String stderr, {bool output = false}) =>
          classifyNcnnProbe(
            exitCode: code,
            stderr: stderr,
            outputExists: output,
            gpuId: 0,
          );
      expect(
        classify(0, '[0 NVIDIA RTX]  queueC=2[8]', output: true).isUsable,
        isTrue,
      );
      expect(
        classify(
          0,
          '[0 llvmpipe (LLVM 17)]  queueC=0[1]',
          output: true,
        ).reason,
        NcnnUnavailableReason.softwareVulkanOnly,
      );
      expect(
        classify(255, 'invalid gpu device').reason,
        NcnnUnavailableReason.noVulkanDevice,
      );
      expect(
        classify(0, 'decode image failed').reason,
        NcnnUnavailableReason.failed,
      );
    });

    test('reports a missing binary and kills a hung one', () async {
      expect(
        (await probeNcnnVulkan(
          modelDirectory: null,
          model: ModelType.CUGAN,
          gpuId: 0,
        )).reason,
        NcnnUnavailableReason.binaryMissing,
      );
      if (Platform.isWindows) return;
      final Directory directory = Directory.systemTemp.createTempSync('ncnn_');
      addTearDown(() => directory.deleteSync(recursive: true));
      File(
        '${directory.path}/${ModelType.CUGAN.linuxExecutableName}',
      ).writeAsStringSync('');
      final NcnnProbeResult result = await probeNcnnVulkan(
        modelDirectory: directory.path,
        model: ModelType.CUGAN,
        gpuId: 0,
        timeout: const Duration(milliseconds: 200),
        start: (_, __) => Process.start('sleep', <String>['30']),
      );
      expect(result.reason, NcnnUnavailableReason.timedOut);
    });

    test('new Linux installs default to ncnn and stored choices stay', () {
      expect(
        SuperResolutionSetting(operatingSystem: 'linux').engine.value,
        SuperResolutionEngine.ncnnVulkan,
      );
      for (final String os in <String>['windows', 'macos', 'android', 'ios']) {
        expect(
          SuperResolutionSetting(operatingSystem: os).engine.value,
          SuperResolutionEngine.onnx,
        );
      }
      for (final SuperResolutionEngine stored in SuperResolutionEngine.values) {
        final SuperResolutionSetting setting = SuperResolutionSetting(
          operatingSystem: 'linux',
        )..applyBeanConfig(jsonEncode(<String, String>{'engine': stored.name}));
        expect(setting.engine.value, stored);
      }
    });
  });

  group('llama.cpp', () {
    test('accelerator selection prefers native GPU backend and never uses NNAPI', () {
      const Set<LlamaCppLibraryCapability> cudaOnly =
          <LlamaCppLibraryCapability>{
            LlamaCppLibraryCapability.cpu,
            LlamaCppLibraryCapability.cuda,
            LlamaCppLibraryCapability.nnapi,
          };
      for (final String os in <String>['windows', 'linux', 'android']) {
        expect(
          selectLlamaAccelerator(operatingSystem: os, capabilities: cudaOnly),
          LlamaAccelerator.cuda,
        );
        expect(
          selectLlamaAccelerator(
            operatingSystem: os,
            capabilities: <LlamaCppLibraryCapability>{
              ...cudaOnly,
              LlamaCppLibraryCapability.vulkan,
            },
          ),
          LlamaAccelerator.cuda,
        );
        expect(
          selectLlamaAccelerator(
            operatingSystem: os,
            capabilities: <LlamaCppLibraryCapability>{
              ...cudaOnly,
              LlamaCppLibraryCapability.vulkan,
            },
            preferredBackend: 'vulkan',
          ),
          LlamaAccelerator.vulkan,
        );
        expect(
          selectLlamaAccelerator(
            operatingSystem: os,
            capabilities: const <LlamaCppLibraryCapability>{
              LlamaCppLibraryCapability.cpu,
              LlamaCppLibraryCapability.nnapi,
            },
          ),
          LlamaAccelerator.cpu,
        );
      }
      expect(
        selectLlamaAccelerator(operatingSystem: 'ios', capabilities: cudaOnly),
        LlamaAccelerator.metal,
      );
    });

    test('llama-server devices', () {
      final List<String> devices = parseLlamaDevices(
        'Available devices:\n'
        '  CUDA0: NVIDIA (1 MiB, 1 MiB free)\n'
        '  ROCm0: AMD (1 MiB, 1 MiB free)\n'
        '  SYCL0: Intel Arc (1 MiB, 1 MiB free)\n'
        '  Vulkan0: NVIDIA (1 MiB, 1 MiB free)\n',
      );
      expect(devices, <String>['CUDA0', 'ROCm0', 'SYCL0', 'Vulkan0']);
      final args = llamaServerDeviceArguments(
        operatingSystem: 'linux',
        devices: devices,
      );
      expect(args.primary, <String>['--device', 'CUDA0']);
      expect(args.cpuRetry, <String>['--device', 'none']);
      expect(
        llamaServerDeviceArguments(
          operatingSystem: 'windows',
          devices: devices,
          preferredBackend: 'rocm',
        ).primary,
        <String>['--device', 'ROCm0'],
      );
      expect(
        llamaServerDeviceArguments(
          operatingSystem: 'windows',
          devices: devices,
          preferredBackend: 'openvino',
        ).primary,
        <String>['--device', 'SYCL0'],
      );
      expect(
        llamaServerDeviceArguments(
          operatingSystem: 'windows',
          devices: <String>['Vulkan0'],
          preferredBackend: 'cuda',
        ).primary,
        <String>['--device', 'Vulkan0'],
      );
      expect(
        llamaServerDeviceArguments(
          operatingSystem: 'macos',
          devices: parseLlamaDevices('  MTL0: Apple M4 (1 MiB, 1 MiB free)'),
        ).primary,
        isEmpty,
      );
    });

    test('llama-server retries once on the CPU unless cancelled', () async {
      const ({List<String> primary, List<String>? cpuRetry}) arguments = (
        primary: <String>['gpu'],
        cpuRetry: <String>['cpu'],
      );
      final List<String> attempts = <String>[];
      expect(
        await runLlamaServerWithCpuRetry<String>(
          arguments: arguments,
          isCancelled: () => false,
          attempt: (List<String> args) async {
            attempts.add(args.single);
            if (args.single == 'gpu') throw StateError('device lost');
            return 'ok';
          },
        ),
        'ok',
      );
      expect(attempts, <String>['gpu', 'cpu']);
      await expectLater(
        runLlamaServerWithCpuRetry<void>(
          arguments: arguments,
          isCancelled: () => true,
          attempt: (_) async => throw StateError('cancelled'),
        ),
        throwsStateError,
      );
    });
  });

  test('no source enables ONNX Runtime profiling', () {
    final RegExp enables = RegExp(
      r'EnableProfiling\(|enableProfiling|session\.enable_profiling',
    );
    final List<String> offenders = <String>[];
    for (final String root in <String>[
      'lib',
      'test',
      'third_party/flutter_onnxruntime',
    ]) {
      for (final FileSystemEntity entity in Directory(
        root,
      ).listSync(recursive: true, followLinks: false)) {
        if (entity is File &&
            !entity.path.contains('/example/') &&
            !entity.path.endsWith('inference_backend_policy_test.dart') &&
            RegExp(r'\.(dart|swift|mm|kt|cc|cpp)$').hasMatch(entity.path) &&
            enables.hasMatch(entity.readAsStringSync())) {
          offenders.add(entity.path);
        }
      }
    }
    expect(offenders, isEmpty);
  });
}

class _FakeSession implements InferenceProbeSession {
  _FakeSession(this._onRun);

  final void Function() _onRun;

  @override
  Future<void> run() async => _onRun();

  @override
  Future<List<num>> readOutput() async => <num>[1, 2, 3];

  @override
  Future<void> close() async {}
}
