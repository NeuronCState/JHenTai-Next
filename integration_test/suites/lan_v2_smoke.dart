import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/lan_compute_protocol.dart';
import 'package:jhentai/src/service/lan_compute_runtime.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';

import 'smoke_helpers.dart';

Future<
  ({
    LanDeviceTrustService clientTrust,
    LanDeviceTrustService hostTrust,
    LanSharingRuntime clientRuntime,
    LanSharingRuntime hostRuntime,
    LanComputeSession session,
    ControlledFakeExecutor executor,
  })
>
_startLoopbackPair({
  required Set<LanSharePermission> grantPermissions,
  required bool holdUntilCancelled,
}) async {
  advancedSetting.enableLanSharing.value = true;
  advancedSetting.lanActAsServer.value = true;

  final LanDeviceTrustService clientTrust = LanDeviceTrustService(
    repository: MemoryTrustRepository(),
    secureRandom: math.Random(701),
    registerWithGet: false,
    pairingConfirmationPresenter: (_) async => true,
  );
  final LanDeviceTrustService hostTrust = LanDeviceTrustService(
    repository: MemoryTrustRepository(),
    secureRandom: math.Random(702),
    registerWithGet: false,
    pairingConfirmationPresenter: (_) async => true,
  );
  await clientTrust.doInitBean();
  await hostTrust.doInitBean();

  final LanComputeExecutorIdentity hostIdentity = LanComputeExecutorIdentity(
    deviceId: hostTrust.localDeviceId,
    executorId: 'lan-compute-runtime',
    platform: currentComputePlatform(),
  );
  final ControlledFakeExecutor executor = ControlledFakeExecutor(
    descriptor: LanComputeCapabilityDescriptor(
      ready: true,
      capability: LanComputeCapability.translation,
      reason: LanComputeReadinessReason.ready,
      executor: hostIdentity,
      modelHash: smokeHash('m'),
      configHash: smokeHash('c'),
      schemaHash: LanComputeProtocol.schemaHash,
    ),
    expectedInputHash: smokeHash('i'),
    holdUntilCancelled: holdUntilCancelled,
  );
  final LanSharingRuntime clientRuntime = LanSharingRuntime(
    trustService: clientTrust,
    useServiceDiscovery: false,
    bindAddress: InternetAddress.loopbackIPv4,
    secureRandom: math.Random(703),
  );
  final LanSharingRuntime hostRuntime = LanSharingRuntime(
    trustService: hostTrust,
    useServiceDiscovery: false,
    bindAddress: InternetAddress.loopbackIPv4,
    secureRandom: math.Random(704),
    computeExecutors: <LanComputeExecutor>[executor],
  );
  await clientRuntime.doInitBean();
  await hostRuntime.doInitBean();
  await clientTrust.handlePeerDiscovered(
    LanDiscoveredPeer(
      deviceId: hostTrust.localDeviceId,
      displayName: hostTrust.localDisplayName,
      host: InternetAddress.loopbackIPv4.address,
      port: hostRuntime.serverPort!,
      identityPublicKey: hostTrust.localIdentityPublicKey,
      identityFingerprint: hostTrust.localIdentityFingerprint,
    ),
  );
  final Future<LanPairingAcceptance> pairing = clientTrust
      .trustDiscoveredDevice(
        deviceId: hostTrust.localDeviceId,
        permissions: const <LanSharePermission>{},
      );
  await waitUntil(() => hostTrust.incomingPairingRequests.isNotEmpty);
  await hostTrust.acceptIncomingPairing(
    deviceId: clientTrust.localDeviceId,
    permissions: grantPermissions,
  );
  await pairing;
  await waitUntil(
    () =>
        clientTrust.connectionFor(hostTrust.localDeviceId).state ==
        LanPeerConnectionState.connected,
  );
  final LanComputeSession session =
      clientTrust.computeSession(hostTrust.localDeviceId)!;
  return (
    clientTrust: clientTrust,
    hostTrust: hostTrust,
    clientRuntime: clientRuntime,
    hostRuntime: hostRuntime,
    session: session,
    executor: executor,
  );
}

void registerLanV2SmokeTests() {
  test(
    'Loopback LAN v2 pairing, permission-denied rejection & task completion',
    () async {
      // 1. Unauthorized / missing translationCompute permission is rejected.
      final deniedPair = await _startLoopbackPair(
        grantPermissions: const <LanSharePermission>{},
        holdUntilCancelled: false,
      );
      try {
        final EngineTask<LanComputeDataRef> deniedTask = deniedPair.session
            .requestCompute(
              taskId: 'task-denied',
              capability: LanComputeCapability.translation,
              modelHash: smokeHash('m'),
              configHash: smokeHash('c'),
              input: LanComputeDataRef(
                kind: LanComputeArtifactKind.image,
                hash: smokeHash('i'),
                sizeBytes: 16,
              ),
              deadlineEpochMs: DateTime.now().millisecondsSinceEpoch + 5000,
              commitGate: LanComputeCommitGate(
                targetId: 'page-denied',
                generation: 1,
                gateId: 'gate-denied',
              ),
            );
        await expectLater(deniedTask.future, throwsA(anything));
        expect(deniedPair.executor.executionCount, 0);
      } finally {
        await deniedPair.clientRuntime.stop();
        await deniedPair.hostRuntime.stop();
        deniedPair.clientTrust.onClose();
        deniedPair.hostTrust.onClose();
        advancedSetting.enableLanSharing.value = false;
        advancedSetting.lanActAsServer.value = false;
      }

      // 2. Authorized peer completes compute task cleanly over encrypted v2 wire.
      final okPair = await _startLoopbackPair(
        grantPermissions: const <LanSharePermission>{
          LanSharePermission.translationCompute,
        },
        holdUntilCancelled: false,
      );
      try {
        await waitUntil(
          () =>
              okPair.session
                  .computeDescriptor(LanComputeCapability.translation)
                  ?.ready ==
              true,
        );
        final Stopwatch sw = Stopwatch()..start();
        final EngineTask<LanComputeDataRef> task = okPair.session
            .requestCompute(
              taskId: 'task-complete-ok',
              capability: LanComputeCapability.translation,
              modelHash: smokeHash('m'),
              configHash: smokeHash('c'),
              input: LanComputeDataRef(
                kind: LanComputeArtifactKind.image,
                hash: smokeHash('i'),
                sizeBytes: 16,
              ),
              deadlineEpochMs: DateTime.now().millisecondsSinceEpoch + 10000,
              commitGate: LanComputeCommitGate(
                targetId: 'page-ok',
                generation: 1,
                gateId: 'gate-ok',
              ),
            );
        final LanComputeDataRef result = await task.future;
        sw.stop();
        expect(result.hash, smokeHash('o'));
        expect(okPair.executor.executionCount, 1);
        // ignore: avoid_print
        print(
          '[SMOKE] LAN loopback v2 auth+complete: '
          'elapsed=${sw.elapsedMilliseconds}ms deniedExec=0',
        );
      } finally {
        await okPair.clientRuntime.stop();
        await okPair.hostRuntime.stop();
        okPair.clientTrust.onClose();
        okPair.hostTrust.onClose();
        advancedSetting.enableLanSharing.value = false;
        advancedSetting.lanActAsServer.value = false;
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );

  test(
    'Loopback LAN v2 manual cancel, double-cancel idempotency & disconnect cancel',
    () async {
      final pair = await _startLoopbackPair(
        grantPermissions: const <LanSharePermission>{
          LanSharePermission.translationCompute,
        },
        holdUntilCancelled: true,
      );
      try {
        await waitUntil(
          () =>
              pair.session
                  .computeDescriptor(LanComputeCapability.translation)
                  ?.ready ==
              true,
        );

        // Manual cancellation by taskId + double-cancel idempotency.
        final EngineTask<LanComputeDataRef> manualTask = pair.session
            .requestCompute(
              taskId: 'task-cancel-manual',
              capability: LanComputeCapability.translation,
              modelHash: smokeHash('m'),
              configHash: smokeHash('c'),
              input: LanComputeDataRef(
                kind: LanComputeArtifactKind.image,
                hash: smokeHash('i'),
                sizeBytes: 16,
              ),
              deadlineEpochMs: DateTime.now().millisecondsSinceEpoch + 15000,
              commitGate: LanComputeCommitGate(
                targetId: 'page-1',
                generation: 1,
                gateId: 'gate-1',
              ),
            );
        await waitUntil(() => pair.executor.executionCount >= 1);
        final Stopwatch manualSw = Stopwatch()..start();
        final bool firstCancel =
            pair.hostRuntime.cancelComputeTask('task-cancel-manual');
        final bool secondCancel =
            pair.hostRuntime.cancelComputeTask('task-cancel-manual');
        expect(firstCancel, isTrue);
        expect(secondCancel, isFalse);
        await expectLater(manualTask.future, throwsA(anything));
        manualSw.stop();
        expect(manualTask.lifecycle, EngineTaskLifecycle.cancelled);
        expect(
          manualSw.elapsedMilliseconds,
          lessThan(3000),
          reason:
              'Manual cancel took too long (likely hit deadline instead of wire cancel)',
        );

        // Peer-disconnect cancellation by deviceId.
        final EngineTask<LanComputeDataRef> disconnectTask = pair.session
            .requestCompute(
              taskId: 'task-cancel-disconnect',
              capability: LanComputeCapability.translation,
              modelHash: smokeHash('m'),
              configHash: smokeHash('c'),
              input: LanComputeDataRef(
                kind: LanComputeArtifactKind.image,
                hash: smokeHash('i'),
                sizeBytes: 16,
              ),
              deadlineEpochMs: DateTime.now().millisecondsSinceEpoch + 15000,
              commitGate: LanComputeCommitGate(
                targetId: 'page-2',
                generation: 1,
                gateId: 'gate-2',
              ),
            );
        await waitUntil(() => pair.executor.executionCount >= 2);
        final Stopwatch disconnectSw = Stopwatch()..start();
        final int disconnectCancelled =
            pair.hostRuntime.cancelComputeTasksForDevice(
              pair.clientTrust.localDeviceId,
            );
        final int disconnectSecond =
            pair.hostRuntime.cancelComputeTasksForDevice(
              pair.clientTrust.localDeviceId,
            );
        expect(disconnectCancelled, greaterThanOrEqualTo(1));
        expect(disconnectSecond, 0);
        await expectLater(disconnectTask.future, throwsA(anything));
        disconnectSw.stop();
        expect(disconnectTask.lifecycle, EngineTaskLifecycle.cancelled);
        expect(
          disconnectSw.elapsedMilliseconds,
          lessThan(3000),
          reason:
              'Disconnect cancel took too long (likely hit deadline instead of wire cancel)',
        );
        // ignore: avoid_print
        print(
          '[SMOKE] LAN loopback v2 cancel: manual=$firstCancel '
          '(${manualSw.elapsedMilliseconds}ms) second=$secondCancel '
          'disconnect=$disconnectCancelled (${disconnectSw.elapsedMilliseconds}ms)',
        );
      } finally {
        await pair.clientRuntime.stop();
        await pair.hostRuntime.stop();
        pair.clientTrust.onClose();
        pair.hostTrust.onClose();
        advancedSetting.enableLanSharing.value = false;
        advancedSetting.lanActAsServer.value = false;
      }
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
