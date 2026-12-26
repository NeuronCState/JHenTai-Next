import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/engine/engine_contract.dart';
import 'package:jhentai/src/service/lan_compute_protocol.dart';
import 'package:jhentai/src/service/lan_compute_runtime.dart';
import 'package:jhentai/src/service/lan_compute_scheduler.dart';
import 'package:jhentai/src/service/lan_trust_repository.dart';

/// Checks whether [bytes] begins with a valid RIFF/WEBP container header.
bool isValidWebp(Uint8List bytes) =>
    bytes.length >= 12 &&
    bytes[0] == 0x52 && // R
    bytes[1] == 0x49 && // I
    bytes[2] == 0x46 && // F
    bytes[3] == 0x46 && // F
    bytes[8] == 0x57 && // W
    bytes[9] == 0x45 && // E
    bytes[10] == 0x42 && // B
    bytes[11] == 0x50; // P

/// Builds a deterministic 16 kHz mono 16-bit PCM RIFF/WAVE buffer.
Uint8List buildTestWav16kMono({required double seconds}) {
  const int sampleRate = 16000;
  final int numSamples = (sampleRate * seconds).round();
  final int dataBytes = numSamples * 2;
  final ByteData buf = ByteData(44 + dataBytes);

  void writeAscii(int offset, String value) {
    for (int i = 0; i < value.length; i++) {
      buf.setUint8(offset + i, value.codeUnitAt(i));
    }
  }

  writeAscii(0, 'RIFF');
  buf.setUint32(4, 36 + dataBytes, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  buf.setUint32(16, 16, Endian.little);
  buf.setUint16(20, 1, Endian.little); // PCM
  buf.setUint16(22, 1, Endian.little); // mono
  buf.setUint32(24, sampleRate, Endian.little);
  buf.setUint32(28, sampleRate * 2, Endian.little);
  buf.setUint16(32, 2, Endian.little);
  buf.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  buf.setUint32(40, dataBytes, Endian.little);

  for (int i = 0; i < numSamples; i++) {
    final double t = i / sampleRate;
    final double env = math.sin(math.pi * (i / math.max(1, numSamples)));
    final double sample = 0.25 * env * math.sin(2 * math.pi * 220 * t);
    buf.setInt16(
      44 + i * 2,
      (sample * 32767).round().clamp(-32768, 32767),
      Endian.little,
    );
  }
  return buf.buffer.asUint8List();
}

/// Polls [predicate] every 5 ms until it returns true or [timeout] elapses.
Future<void> waitUntil(
  bool Function() predicate, {
  Duration timeout = const Duration(seconds: 5),
}) async {
  final DateTime deadline = DateTime.now().add(timeout);
  while (!predicate()) {
    if (DateTime.now().isAfter(deadline)) {
      throw TimeoutException('condition was not met within $timeout');
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

LanComputePlatform currentComputePlatform() => switch (Platform
    .operatingSystem) {
  'ios' => LanComputePlatform.ios,
  'android' => LanComputePlatform.android,
  'macos' => LanComputePlatform.macos,
  'windows' => LanComputePlatform.windows,
  'linux' => LanComputePlatform.linux,
  _ => LanComputePlatform.unknown,
};

String smokeHash(String value) {
  final String ch =
      <String, String>{'m': 'a', 'c': 'b', 'p': 'c', 'i': 'd', 'o': 'e'}[value] ??
          'f';
  return List<String>.filled(64, ch).join();
}

/// Fake LAN compute executor that either completes immediately or holds until
/// cancelled depending on [holdUntilCancelled].
class ControlledFakeExecutor implements LanComputeExecutor {
  ControlledFakeExecutor({
    required this.descriptor,
    required this.expectedInputHash,
    this.holdUntilCancelled = true,
  });

  @override
  final LanComputeCapabilityDescriptor descriptor;
  @override
  String? get expectedPromptHash => null;
  final String expectedInputHash;
  bool holdUntilCancelled;
  int executionCount = 0;

  @override
  bool acceptsInput(LanComputeDataRef input) => input.hash == expectedInputHash;

  @override
  LanComputeResourceEstimate resourceEstimateFor(
    LanComputeTaskRequest request,
  ) =>
      LanComputeResourceEstimate(
        inputBytes: request.input.sizeBytes,
        outputBytes: 4,
        modelMemoryBytes: 64,
      );

  @override
  EngineTask<LanComputeDataRef> execute(LanComputeTaskRequest request) {
    executionCount++;
    return EngineTask<LanComputeDataRef>.start(
      id: request.taskId,
      operation: (EngineTaskContext context) async {
        context.report(EngineTaskStage.processing, 0.4);
        if (holdUntilCancelled) {
          await context.cancellation.onCancel.first;
          context.cancellation.throwIfCancelled();
        }
        return LanComputeDataRef(
          kind: LanComputeArtifactKind.text,
          hash: smokeHash('o'),
          sizeBytes: 4,
        );
      },
    );
  }
}

class MemoryTrustRepository implements LanTrustRepository {
  String? localDeviceId;
  String? localIdentitySeed;
  String? localDeviceName;
  final Map<String, TrustedLanDevice> devices = <String, TrustedLanDevice>{};
  final Map<String, LanDeviceCredentials> credentials =
      <String, LanDeviceCredentials>{};

  @override
  Future<LanDeviceCredentials?> credentialsFor(String deviceId) async =>
      credentials[deviceId];

  @override
  Future<String> ensureLocalDeviceId(String Function() generator) async =>
      localDeviceId ??= generator();

  @override
  Future<String?> readLocalDeviceName() async => localDeviceName;

  @override
  Future<void> saveLocalDeviceName(String name) async {
    localDeviceName = name;
  }

  @override
  Future<void> init() async {}

  @override
  Future<List<TrustedLanDevice>> loadDevices() async => devices.values.toList();

  @override
  Future<String?> readLocalIdentitySeed() async => localIdentitySeed;

  @override
  Future<void> revokeDevice(String deviceId) async {
    devices.remove(deviceId);
    credentials.remove(deviceId);
  }

  @override
  Future<void> saveDevice(
    TrustedLanDevice device, {
    required String remoteAccessToken,
    required String inboundAccessToken,
  }) async {
    devices[device.deviceId] = device;
    credentials[device.deviceId] = LanDeviceCredentials(
      remoteAccessToken: remoteAccessToken,
      inboundAccessToken: inboundAccessToken,
    );
  }

  @override
  Future<void> saveLocalIdentitySeed(String seed) async {
    localIdentitySeed = seed;
  }

  @override
  Future<void> updateDevice(TrustedLanDevice device) async {
    devices[device.deviceId] = device;
  }
}
