import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:get/get.dart';
import 'package:image/image.dart' as image;
import 'package:path/path.dart' as p;

import '../../setting/super_resolution_setting.dart';
import 'inference_policy.dart';

/// Why ncnn-vulkan cannot be used and ONNX on the CPU takes over.
enum NcnnUnavailableReason {
  binaryMissing,
  noVulkanDevice,
  softwareVulkanOnly,
  timedOut,
  failed,
}

class NcnnProbeResult {
  const NcnnProbeResult.usable({this.device}) : reason = null, detail = null;

  const NcnnProbeResult.unusable(
    NcnnUnavailableReason this.reason, {
    this.detail,
    this.device,
  });

  final NcnnUnavailableReason? reason;
  final String? detail;
  final String? device;

  bool get isUsable => reason == null;
}

/// Latest Linux ncnn-vulkan probe, observed by the settings page.
final Rxn<NcnnProbeResult> ncnnVulkanStatus = Rxn<NcnnProbeResult>();

final RegExp _softwareDevice = RegExp(
  'llvmpipe|lavapipe|swiftshader',
  caseSensitive: false,
);

/// Reads the outcome of running the ncnn binary on a tiny image. The binary
/// lists devices as `[0 NAME]  queueC=...` on stderr.
NcnnProbeResult classifyNcnnProbe({
  required int exitCode,
  required String stderr,
  required bool outputExists,
  required int gpuId,
}) {
  final String? device = RegExp(
    '^\\[$gpuId (.+?)\\]\\s+queue',
    multiLine: true,
  ).firstMatch(stderr)?.group(1);
  if (device != null && _softwareDevice.hasMatch(device)) {
    return NcnnProbeResult.unusable(
      NcnnUnavailableReason.softwareVulkanOnly,
      device: device,
    );
  }
  if (exitCode == 0 && outputExists) {
    return NcnnProbeResult.usable(device: device);
  }
  final bool noDevice = RegExp(
    'invalid gpu device|vkCreateInstance failed|no vulkan device|'
    'libvulkan\\.so',
    caseSensitive: false,
  ).hasMatch(stderr);
  final List<String> lines = const LineSplitter()
      .convert(stderr)
      .where((String line) => line.trim().isNotEmpty)
      .toList();
  return NcnnProbeResult.unusable(
    noDevice
        ? NcnnUnavailableReason.noVulkanDevice
        : NcnnUnavailableReason.failed,
    detail: lines.isEmpty ? 'exit code $exitCode' : lines.last,
    device: device,
  );
}

/// Verifies the binary and a usable Vulkan device by upscaling a tiny image,
/// killing the process after [timeout]. A crash or hang in a broken driver
/// stays in the child process.
Future<NcnnProbeResult> probeNcnnVulkan({
  required String? modelDirectory,
  required ModelType model,
  required int gpuId,
  Duration timeout = const Duration(seconds: 30),
  Future<Process> Function(String executable, List<String> arguments)? start,
}) async {
  final String executable = p.join(
    modelDirectory ?? '',
    model.linuxExecutableName,
  );
  if (modelDirectory == null ||
      modelDirectory.trim().isEmpty ||
      !File(executable).existsSync()) {
    return const NcnnProbeResult.unusable(NcnnUnavailableReason.binaryMissing);
  }
  Directory? work;
  try {
    work = await Directory.systemTemp.createTemp('jh_ncnn_probe_');
    final String input = p.join(work.path, 'in.png');
    final String output = p.join(work.path, 'out.png');
    await File(
      input,
    ).writeAsBytes(image.encodePng(image.Image(width: 32, height: 32)));
    final Process process = await (start ?? Process.start)(
      executable,
      <String>[
        '-i', input,
        '-o', output,
        '-n', model.subType,
        '-f', 'png',
        '-s', '4',
        '-g', '$gpuId',
        '-m', p.join(modelDirectory, model.modelRelativePath),
      ],
    );
    final StringBuffer errors = StringBuffer();
    final Future<void> stderrDone = process.stderr
        .transform(const Utf8Decoder(allowMalformed: true))
        .forEach(errors.write);
    unawaited(process.stdout.drain<void>());
    final int exitCode;
    try {
      exitCode = await process.exitCode.timeout(timeout);
    } on TimeoutException {
      process.kill(ProcessSignal.sigkill);
      return const NcnnProbeResult.unusable(NcnnUnavailableReason.timedOut);
    }
    await stderrDone.timeout(const Duration(seconds: 2), onTimeout: () {});
    return classifyNcnnProbe(
      exitCode: exitCode,
      stderr: errors.toString(),
      outputExists: File(output).existsSync(),
      gpuId: gpuId,
    );
  } on Exception catch (e) {
    return NcnnProbeResult.unusable(
      NcnnUnavailableReason.failed,
      detail: '$e',
    );
  } finally {
    try {
      await work?.delete(recursive: true);
    } on FileSystemException {
      // Temporary directory; the OS reclaims it.
    }
  }
}

/// The engine a task should use. Only Linux overrides the stored preference,
/// and only away from an ncnn-vulkan that cannot run.
Future<SuperResolutionEngine> resolveSuperResolutionEngine({
  required InferencePlatform platform,
  required SuperResolutionEngine preference,
  required Future<NcnnProbeResult> Function() probe,
}) async {
  if (platform != InferencePlatform.linux ||
      preference != SuperResolutionEngine.ncnnVulkan) {
    return preference;
  }
  final NcnnProbeResult result = await probe();
  ncnnVulkanStatus.value = result;
  return result.isUsable
      ? SuperResolutionEngine.ncnnVulkan
      : SuperResolutionEngine.onnx;
}
