import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/inference/inference_policy.dart';
import 'package:jhentai/src/service/inference/inference_probe.dart';
import 'package:jhentai/src/service/inference/inference_safety.dart';
import 'package:jhentai/src/service/inference/onnx_model_store.dart';
import 'package:jhentai/src/service/inference/super_resolution_engine_resolver.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/inference_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/super_resolution_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/setting/image_translation_setting.dart';
import 'package:jhentai/src/setting/inference_setting.dart';
import 'package:jhentai/src/setting/super_resolution_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:jhentai/src/widget/lite_edition_placeholder.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
/// OCR 与图像超分共用的 AI Core 运行后端入口。
class SettingInferencePage extends StatelessWidget {
  const SettingInferencePage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    if (isLiteEdition) {
      return imageTranslationSetting.isLiteLiveTextOnly
          ? _buildLiteEntries()
          : LiteEditionPage(title: 'inferenceSetting'.tr);
    }
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        title: Text('inferenceSetting'.tr),
        actions: [
          EHAppleIconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'inferenceRefresh'.tr,
            onPressed: inferenceService.refreshDetection,
          ),
        ],
      ),
      body: Obx(() {
        inferenceService.runtimeReady.value;
        inferenceService.availableBackends.length;
        inferenceService.onnxModels.installStates.length;
        return EHAppleSettingsListView(
          groups: [
            EHAppleSettingsGroup(
              title: 'inferenceModeSection'.tr,
              children: [_buildMode()],
            ),
            if (inferenceSetting.mode.value == InferenceBackendMode.manual)
              EHAppleSettingsGroup(
                title: 'inferenceManualSection'.tr,
                children: [_buildPreferredBackend()],
              ),
            EHAppleSettingsGroup(
              title: 'inferenceDetectionSection'.tr,
              children: [
                _buildDetectedDevice(),
                for (final InferenceDomain domain in InferenceDomain.values)
                  _buildResolvedBackend(domain),
                if (GetPlatform.isLinux &&
                    superResolutionSetting.engine.value ==
                        SuperResolutionEngine.ncnnVulkan)
                  _buildNcnnStatus(),
                if (GetPlatform.isAndroid) _buildEnableNnapi(),
                _buildEnableCpuFallback(),
              ],
            ),
            EHAppleSettingsGroup(
              title: 'inferenceModelSection'.tr,
              children: [
                _buildModelStatus(
                  'inferenceEngineOcr'.tr,
                  imageTranslationSetting.onnxModelId.value,
                  InferenceDomain.ocr,
                  () => toRoute(Routes.imageTranslation),
                ),
                _buildModelStatus(
                  'inferenceEngineSuperResolution'.tr,
                  superResolutionSetting.onnxModelId.value,
                  InferenceDomain.superResolution,
                  () => toRoute(Routes.superResolution),
                ),
                _buildFishAudioEntry(),
                if (inferenceSetting.benchmarkSummary.value != null)
                  _buildBenchmark(),
              ],
            ),
          ],
        );
      }),
    );
  }

  /// Lite on Apple OS 26+: only the image translation entry remains, the
  /// backend options have no runtime to act on.
  Widget _buildLiteEntries() {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('inferenceSetting'.tr)),
      body: EHAppleSettingsListView(
        groups: [
          EHAppleSettingsGroup(
            children: [
              ListTile(
                title: Text('imageTextTranslation'.tr),
                trailing: const Icon(Icons.chevron_right, size: 18),
                onTap: () => toRoute(Routes.imageTranslation),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildMode() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: SegmentedButton<InferenceBackendMode>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(
            value: InferenceBackendMode.auto,
            icon: const Icon(Icons.auto_awesome, size: 18),
            label: Text('inferenceModeAuto'.tr),
          ),
          ButtonSegment(
            value: InferenceBackendMode.manual,
            icon: const Icon(Icons.tune, size: 18),
            label: Text('inferenceModeManual'.tr),
          ),
          ButtonSegment(
            value: InferenceBackendMode.cpu,
            icon: const Icon(Icons.memory, size: 18),
            label: Text('inferenceModeCpu'.tr),
          ),
        ],
        selected: {inferenceSetting.mode.value},
        onSelectionChanged:
            (selection) => inferenceSetting.saveMode(selection.first),
      ),
    );
  }

  Widget _buildPreferredBackend() {
    final List<InferenceBackend> candidates =
        inferenceService.detectAvailableBackends();
    if (candidates.isEmpty) {
      return ListTile(
        title: Text('inferencePreferredBackend'.tr),
        subtitle: Text('inferenceDeviceNotDetected'.tr),
      );
    }
    final InferenceBackend selected =
        candidates.contains(inferenceSetting.preferredBackend.value)
            ? inferenceSetting.preferredBackend.value
            : candidates.first;
    return ListTile(
      title: Text('inferencePreferredBackend'.tr),
      trailing: EHCodexStyleDropdown<InferenceBackend>(
        value: selected,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (value) {
          if (value != null) {
            inferenceSetting.savePreferredBackend(value);
          }
        },
        items:
            candidates
                .map(
                  (backend) => DropdownMenuItem(
                    value: backend,
                    child: Text(backend.label),
                  ),
                )
                .toList(),
      ),
    );
  }

  Widget _buildDetectedDevice() {
    return ListTile(
      title: Text('inferenceDetectedDevice'.tr),
      subtitle: Text(
        inferenceSetting.detectedDeviceLabel.value ??
            'inferenceDeviceNotDetected'.tr,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }

  Widget _buildResolvedBackend(InferenceDomain domain) {
    return Obx(() {
      // Rebuild when a run or a probe records a result.
      inferenceSetting.canaryRecords.length;
      inferenceSetting.probeRecords.length;
      final InferenceDomainStatus status = inferenceService.statusFor(domain);
      final List<String> lines = <String>[
        status.effective?.label ?? 'inferenceDeviceNotDetected'.tr,
      ];
      if (status.reason case final InferenceFallbackReason reason) {
        lines.add(
          status.detail == null
              ? _reasonText(reason)
              : '${_reasonText(reason)}: ${status.detail}',
        );
      }
      if (status.probe case final InferenceProbeRecord probe) {
        lines.add(_probeText(probe));
      }
      return ListTile(
        title: Text(_domainLabel(domain)),
        subtitle: Text(
          lines.join('\n'),
          style: const TextStyle(fontSize: 12),
          maxLines: 5,
          overflow: TextOverflow.ellipsis,
        ),
        trailing:
            status.hasRecords
                ? TextButton(
                  onPressed: () => inferenceService.resetCanary(domain),
                  child: Text('inferenceCanaryReset'.tr),
                )
                : const Icon(Icons.memory, size: 18),
      );
    });
  }

  Widget _buildNcnnStatus() {
    if (ncnnVulkanStatus.value == null) {
      superResolutionService.probeNcnn().then(
        (NcnnProbeResult result) => ncnnVulkanStatus.value = result,
      );
    }
    return Obx(() {
      final NcnnProbeResult? result = ncnnVulkanStatus.value;
      final String text = switch (result?.reason) {
        null => result?.device ?? '…',
        NcnnUnavailableReason.binaryMissing => _trOr(
          'superResolutionNcnnBinaryMissing',
          'ncnn-vulkan is not installed, using ONNX on the CPU',
        ),
        NcnnUnavailableReason.noVulkanDevice => _trOr(
          'superResolutionNcnnNoVulkan',
          'No usable Vulkan device, using ONNX on the CPU',
        ),
        NcnnUnavailableReason.softwareVulkanOnly => _trOr(
          'superResolutionNcnnSoftwareVulkan',
          'Only software Vulkan found, using ONNX on the CPU',
        ),
        NcnnUnavailableReason.timedOut => _trOr(
          'superResolutionNcnnTimedOut',
          'ncnn-vulkan did not respond, using ONNX on the CPU',
        ),
        NcnnUnavailableReason.failed =>
          '${_trOr('superResolutionNcnnFailed', 'ncnn-vulkan failed, using ONNX on the CPU')}\n${result!.detail}',
      };
      return ListTile(
        title: Text('superResolutionEngineNcnnVulkan'.tr),
        subtitle: Text(text, style: const TextStyle(fontSize: 12)),
      );
    });
  }

  /// Translation when present; l10n entries for new texts are added apart.
  static String _trOr(String key, String fallback) =>
      key.tr == key ? fallback : key.tr;

  static String _domainLabel(InferenceDomain domain) => switch (domain) {
    InferenceDomain.ocr => 'inferenceDomainOcr'.tr,
    InferenceDomain.superResolution => 'inferenceDomainSuperResolution'.tr,
    InferenceDomain.detection => _trOr(
      'inferenceDomainDetection',
      'Text and bubble detection',
    ),
    InferenceDomain.inpainting => _trOr(
      'inferenceDomainInpainting',
      'Text erasing (inpainting)',
    ),
  };

  static String _reasonText(InferenceFallbackReason reason) => switch (reason) {
    InferenceFallbackReason.crashed => 'inferenceCanaryInterrupted'.tr,
    InferenceFallbackReason.failed => 'inferenceCanaryFailed'.tr,
    InferenceFallbackReason.probeSlower => _trOr(
      'inferenceReasonProbeSlower',
      'The CPU measured faster',
    ),
    InferenceFallbackReason.probeIncorrect => _trOr(
      'inferenceReasonProbeIncorrect',
      'Accelerator output was inaccurate',
    ),
    InferenceFallbackReason.probeUnproven => _trOr(
      'inferenceReasonProbeUnproven',
      'Waiting for a speed test of the accelerator',
    ),
    InferenceFallbackReason.preferenceUnavailable => _trOr(
      'inferenceReasonPreferenceUnavailable',
      'The chosen backend is not available on this device',
    ),
  };

  static String _probeText(InferenceProbeRecord record) {
    final InferenceProbeOutcome outcome = record.outcome;
    final String label = _trOr('inferenceProbeResult', 'Speed test');
    if (outcome.cpuMs == null || outcome.acceleratorMs == null) {
      return '$label: ${_trOr('inferenceProbeInconclusive', 'inconclusive')}';
    }
    final String backend =
        InferenceBackend.values
            .where((InferenceBackend b) => b.name == record.key.backendName)
            .map((InferenceBackend b) => b.label)
            .firstOrNull ??
        record.key.backendName ??
        '';
    return <String>[
      '$label: $backend ${outcome.acceleratorMs!.toStringAsFixed(1)} ms',
      'CPU ${outcome.cpuMs!.toStringAsFixed(1)} ms',
      if (outcome.baselineMs != null)
        'XNNPACK ${outcome.baselineMs!.toStringAsFixed(1)} ms',
      if (outcome.outputError != null)
        '${_trOr('inferenceProbeError', 'error')} ${outcome.outputError!.toStringAsExponential(1)}',
      if (outcome.verdict == InferenceProbeVerdict.inconclusive)
        _trOr('inferenceProbeInconclusive', 'inconclusive'),
    ].join(' · ');
  }

  Widget _buildEnableNnapi() {
    return EHAppleSwitchListTile(
      title: Text('inferenceEnableNnapi'.tr),
      subtitle: Text(
        'inferenceEnableNnapiHint'.tr,
        style: const TextStyle(fontSize: 12),
      ),
      value: inferenceSetting.enableNnapi.value,
      onChanged: inferenceSetting.saveEnableNnapi,
    );
  }

  Widget _buildEnableCpuFallback() {
    return EHAppleSwitchListTile(
      title: Text('inferenceEnableCpuFallback'.tr),
      subtitle: Text(
        'inferenceEnableCpuFallbackHint'.tr,
        style: const TextStyle(fontSize: 12),
      ),
      value: inferenceSetting.enableCpuFallback.value,
      onChanged: inferenceSetting.saveEnableCpuFallback,
    );
  }

  Widget _buildModelStatus(
    String title,
    String manifestId,
    InferenceDomain domain,
    VoidCallback onTap,
  ) {
    final OnnxModelInstallState state =
        inferenceService.onnxModels.installStates[manifestId] ??
        OnnxModelInstallState.notInstalled;
    final bool modelReady = state == OnnxModelInstallState.ready;
    final InferenceSessionState sessionState = inferenceService.sessionStateFor(
      domain,
    );
    final bool sessionReady = sessionState == InferenceSessionState.ready;
    final String modelStatus = switch (state) {
      OnnxModelInstallState.notInstalled => 'inferenceModelNotDownloaded'.tr,
      OnnxModelInstallState.validating => 'inferenceModelValidating'.tr,
      OnnxModelInstallState.ready => 'inferenceModelVerified'.tr,
      OnnxModelInstallState.invalid => 'inferenceModelInvalid'.tr,
    };
    final String sessionStatus = switch (sessionState) {
      InferenceSessionState.backendUnavailable =>
        'inferenceSessionBackendUnavailable'.tr,
      InferenceSessionState.modelNotInstalled =>
        'inferenceSessionWaitingForModel'.tr,
      InferenceSessionState.notTested => 'inferenceSessionNotTested'.tr,
      InferenceSessionState.ready => 'inferenceSessionReady'.tr,
      InferenceSessionState.failed => 'inferenceSessionFailed'.tr,
    };
    return ListTile(
      title: Text(title),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(modelStatus, style: const TextStyle(fontSize: 12)),
          Text(
            '${'inferenceSessionStatus'.tr}: $sessionStatus',
            style: const TextStyle(fontSize: 12),
          ),
        ],
      ),
      trailing: Icon(
        sessionState == InferenceSessionState.failed
            ? Icons.error_outline
            : modelReady && sessionReady
            ? Icons.check_circle_outline
            : Icons.circle_outlined,
        color:
            sessionState == InferenceSessionState.failed
                ? Colors.red
                : modelReady && sessionReady
                ? Colors.green
                : Colors.grey,
        size: 18,
      ),
      onTap: onTap,
    );
  }

  Widget _buildFishAudioEntry() {
    final bool isMobile = GetPlatform.isAndroid || GetPlatform.isIOS;
    final String? selectedId = fishAudioSetting.selectedModelId.value;
    final String subtitle =
        isMobile
            ? (lanDeviceTrustService.hasConnectedDevice
                ? 'fishAudioMobileConnectedHint'.tr
                : 'fishAudioMobileHostRequired'.tr)
            : (selectedId != null
                ? (FishAudioModelCatalog.find(selectedId)?.displayName ??
                    selectedId)
                : 'fishAudioNoActiveModel'.tr);
    final bool ready =
        isMobile
            ? lanDeviceTrustService.hasConnectedDevice &&
                fishAudioSetting.enabled.value
            : selectedId != null && fishAudioSetting.enabled.value;
    return ListTile(
      key: const ValueKey('inference-fish-audio-entry'),
      title: Text('fishAudioSetting'.tr),
      subtitle: Text(subtitle, style: const TextStyle(fontSize: 12)),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            ready ? Icons.check_circle_outline : Icons.record_voice_over,
            color: ready ? Colors.green : Colors.grey,
            size: 18,
          ),
          const SizedBox(width: 4),
          const Icon(Icons.chevron_right, size: 18),
        ],
      ),
      onTap: () => toRoute(Routes.fishAudio),
    );
  }

  Widget _buildBenchmark() {
    return ListTile(
      leading: const Icon(Icons.speed, size: 20),
      title: Text(
        inferenceSetting.benchmarkSummary.value!,
        style: const TextStyle(fontSize: 12),
      ),
    );
  }
}
