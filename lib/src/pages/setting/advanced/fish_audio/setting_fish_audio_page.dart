import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/engine/fish_audio_host_probe.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_catalog.dart';
import 'package:jhentai/src/service/engine/fish_audio_model_store.dart';
import 'package:jhentai/src/service/engine/model_catalog.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/setting/fish_audio_setting.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:jhentai/src/widget/gguf_model_manager.dart'
    show formatDownloadSpeed;
import 'package:jhentai/src/widget/lite_edition_placeholder.dart';

import 'fish_audio_controller.dart';

/// Dedicated settings & model manager page for Fish Audio 3 (Drama 3) and
/// Fish Audio 2 (S2-Pro) voice inference.
class SettingFishAudioPage extends StatefulWidget {
  const SettingFishAudioPage({
    super.key,
    this.isMobileOverride,
    this.controllerOverride,
  });

  final bool? isMobileOverride;
  final FishAudioController? controllerOverride;

  @override
  State<SettingFishAudioPage> createState() => _SettingFishAudioPageState();
}

class _SettingFishAudioPageState extends State<SettingFishAudioPage> {
  static const List<int> _threadOptions = <int>[2, 4, 6, 8, 12, 16];

  late final FishAudioController _controller;
  late final bool _isMobile;

  @override
  void initState() {
    super.initState();
    _isMobile =
        widget.isMobileOverride ?? (GetPlatform.isAndroid || GetPlatform.isIOS);
    _controller = widget.controllerOverride ?? FishAudioController.instance;
    if (!_isMobile && !isLiteEdition) {
      unawaited(_controller.initialize());
    }
  }

  @override
  Widget build(BuildContext context) {
    if (isLiteEdition) {
      return LiteEditionPage(title: 'fishAudioSetting'.tr);
    }
    return Scaffold(
      appBar: EHAppBar(
        centerTitle: true,
        title: Text('fishAudioSetting'.tr),
        actions:
            _isMobile
                ? null
                : <Widget>[
                  EHAppleIconButton(
                    icon: const Icon(Icons.refresh),
                    tooltip: 'inferenceRefresh'.tr,
                    onPressed: _controller.refreshEnvironmentAndStates,
                  ),
                ],
      ),
      body:
          _isMobile ? _buildMobileBody(context) : _buildHostBody(context),
    );
  }

  Widget _buildMobileBody(BuildContext context) {
    return GetBuilder<LanDeviceTrustService>(
      id: LanDeviceTrustService.devicesChangedId,
      builder: (LanDeviceTrustService service) {
        final bool connected = service.hasConnectedDevice;
        if (!connected) {
          return EHAppleSettingsListView(
            groups: <EHAppleSettingsGroup>[
              EHAppleSettingsGroup(
                title: 'fishAudioMobileGateTitle'.tr,
                children: <Widget>[
                  Padding(
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Row(
                          children: <Widget>[
                            Icon(
                              Icons.phonelink_off,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'fishAudioMobileHostRequired'.tr,
                                style: Theme.of(context).textTheme.titleMedium,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Text(
                          'fishAudioMobileHostRequiredHint'.tr,
                          style: Theme.of(context).textTheme.bodyMedium,
                        ),
                        const SizedBox(height: 16),
                        FilledButton.icon(
                          key: const ValueKey('fish-audio-connect-host-button'),
                          onPressed: () => toRoute(Routes.lanSharing),
                          icon: const Icon(Icons.lan_outlined),
                          label: Text('fishAudioConnectHost'.tr),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ],
          );
        }

        final TrustedLanDevice? host = _firstConnectedDevice(service);
        return Obx(
          () => EHAppleSettingsListView(
            groups: <EHAppleSettingsGroup>[
              EHAppleSettingsGroup(
                title: 'fishAudioConnectedHost'.tr,
                children: <Widget>[
                  ListTile(
                    leading: const Icon(Icons.check_circle, color: Colors.green),
                    title: Text(host?.displayName ?? 'fishAudioConnectedHost'.tr),
                    subtitle: Text('fishAudioMobileConnectedHint'.tr),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => toRoute(Routes.lanSharing),
                  ),
                  EHAppleSwitchListTile(
                    title: Text('fishAudioEnable'.tr),
                    subtitle: Text('fishAudioEnableHint'.tr),
                    value: fishAudioSetting.enabled.value,
                    onChanged: fishAudioSetting.saveEnabled,
                  ),
                ],
              ),
              EHAppleSettingsGroup(
                title: 'fishAudioConfigSection'.tr,
                children: <Widget>[
                  ListTile(
                    title: Text('fishAudioEndpoint'.tr),
                    subtitle: Text(fishAudioSetting.endpointUrl.value),
                    trailing: const Icon(Icons.edit_outlined, size: 18),
                    onTap: () => _editEndpoint(context),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  TrustedLanDevice? _firstConnectedDevice(LanDeviceTrustService service) {
    for (final TrustedLanDevice device in service.trustedDevices) {
      if (service.connectionFor(device.deviceId).state ==
          LanPeerConnectionState.connected) {
        return device;
      }
    }
    return null;
  }

  Widget _buildHostBody(BuildContext context) {
    return GetBuilder<FishAudioController>(
      init: _controller,
      global: false,
      builder: (FishAudioController ctrl) {
        return Obx(() {
          final String? selectedId = fishAudioSetting.selectedModelId.value;
          final FishAudioModelDescriptor? selectedModel =
              selectedId == null ? null : FishAudioModelCatalog.find(selectedId);
          return EHAppleSettingsListView(
            groups: <EHAppleSettingsGroup>[
              EHAppleSettingsGroup(
                title: 'fishAudioHostEnvSection'.tr,
                children: <Widget>[_buildHostEnvSummary(context, ctrl)],
              ),
              EHAppleSettingsGroup(
                title: 'fishAudioConfigSection'.tr,
                children: <Widget>[
                  EHAppleSwitchListTile(
                    title: Text('fishAudioEnable'.tr),
                    subtitle: Text('fishAudioEnableHint'.tr),
                    value: fishAudioSetting.enabled.value,
                    onChanged: fishAudioSetting.saveEnabled,
                  ),
                  ListTile(
                    title: Text('fishAudioActiveModel'.tr),
                    subtitle: Text(
                      selectedModel?.displayName ?? 'fishAudioNoActiveModel'.tr,
                    ),
                    trailing:
                        selectedModel != null
                            ? IconButton(
                              tooltip: 'fishAudioCopyCommand'.tr,
                              icon: const Icon(Icons.copy, size: 18),
                              onPressed:
                                  () => _copyLaunchCommand(selectedModel, ctrl),
                            )
                            : null,
                  ),
                  ListTile(
                    title: Text('fishAudioEndpoint'.tr),
                    subtitle: Text(fishAudioSetting.endpointUrl.value),
                    trailing: const Icon(Icons.edit_outlined, size: 18),
                    onTap: () => _editEndpoint(context),
                  ),
                  ListTile(
                    title: Text('fishAudioDownloadThreads'.tr),
                    subtitle: Text('fishAudioDownloadThreadsHint'.tr),
                    trailing: EHCodexStyleDropdown<int>(
                      value:
                          _threadOptions.contains(
                                fishAudioSetting.downloadThreads.value,
                              )
                              ? fishAudioSetting.downloadThreads.value
                              : 6,
                      elevation: 4,
                      alignment: AlignmentDirectional.centerEnd,
                      onChanged: (int? value) {
                        if (value != null) {
                          fishAudioSetting.saveDownloadThreads(value);
                        }
                      },
                      items:
                          _threadOptions
                              .map(
                                (int n) => DropdownMenuItem<int>(
                                  value: n,
                                  child: Text('$n'),
                                ),
                              )
                              .toList(),
                    ),
                  ),
                  EHAppleSwitchListTile(
                    title: Text('fishAudioAutoConfigure'.tr),
                    subtitle: Text('fishAudioAutoConfigureHint'.tr),
                    value: fishAudioSetting.autoConfigureOnDownload.value,
                    onChanged: fishAudioSetting.saveAutoConfigureOnDownload,
                  ),
                ],
              ),
              EHAppleSettingsGroup(
                children: <Widget>[
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: const ValueKey('fish-audio-recommended-section'),
                      initiallyExpanded: true,
                      leading: const Icon(Icons.auto_awesome),
                      title: Text(
                        '${'fishAudioRecommendedSection'.tr} (${ctrl.recommended.length})',
                      ),
                      subtitle: Text('fishAudioRecommendedHint'.tr),
                      children:
                          ctrl.recommended
                              .map(
                                (FishAudioModelRecommendation rec) =>
                                    _buildModelTile(
                                      context,
                                      ctrl,
                                      rec,
                                      selectedId: selectedId,
                                    ),
                              )
                              .toList(),
                    ),
                  ),
                ],
              ),
              EHAppleSettingsGroup(
                children: <Widget>[
                  Theme(
                    data: Theme.of(
                      context,
                    ).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      key: const ValueKey('fish-audio-all-section'),
                      initiallyExpanded: false,
                      leading: const Icon(Icons.list_alt),
                      title: Text(
                        '${'fishAudioAllSection'.tr} (${ctrl.all.length})',
                      ),
                      subtitle: Text('fishAudioAllHint'.tr),
                      children:
                          ctrl.all
                              .map(
                                (FishAudioModelRecommendation rec) =>
                                    _buildModelTile(
                                      context,
                                      ctrl,
                                      rec,
                                      selectedId: selectedId,
                                    ),
                              )
                              .toList(),
                    ),
                  ),
                ],
              ),
            ],
          );
        });
      },
    );
  }

  Widget _buildHostEnvSummary(
    BuildContext context,
    FishAudioController ctrl,
  ) {
    final FishAudioHostEnvironment? env = ctrl.hostEnv;
    if (ctrl.probing && env == null) {
      return ListTile(
        leading: const SizedBox(
          width: 20,
          height: 20,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
        title: Text('fishAudioProbingHost'.tr),
      );
    }
    if (env == null) {
      return ListTile(
        leading: const Icon(Icons.computer),
        title: Text('fishAudioHostUnknown'.tr),
        trailing: TextButton(
          onPressed: ctrl.refreshEnvironmentAndStates,
          child: Text('inferenceRefresh'.tr),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.computer, size: 20),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  env.osLabel,
                  style: Theme.of(context).textTheme.titleSmall,
                ),
              ),
              Chip(
                label: Text(
                  env.recommendedBackendLabel,
                  style: const TextStyle(fontSize: 11),
                ),
                visualDensity: VisualDensity.compact,
                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: <Widget>[
              Text(
                '${'fishAudioRam'.tr}: ${env.totalRamGb != null ? '${env.totalRamGb!.toStringAsFixed(0)} GB' : '--'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (env.vramGb != null && !env.isAppleSilicon)
                Text(
                  '${'fishAudioVram'.tr}: ${env.vramGb!.toStringAsFixed(0)} GB',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              Text(
                '${'fishAudioFreeDisk'.tr}: ${env.freeDiskGb != null ? '${env.freeDiskGb!.toStringAsFixed(1)} GB' : '--'}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
          if (env.gpuName != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              env.gpuName!,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (env.storagePath.isNotEmpty) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              env.storagePath,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildModelTile(
    BuildContext context,
    FishAudioController ctrl,
    FishAudioModelRecommendation rec, {
    required String? selectedId,
  }) {
    final FishAudioModelDescriptor model = rec.model;
    final ModelInstallState state =
        ctrl.states[model.id] ?? ModelInstallState.notInstalled;
    final bool isDownloading = ctrl.isDownloading(model.id);
    final bool isReady = state == ModelInstallState.ready;
    final bool isSelected = selectedId == model.id;
    final FishAudioDownloadProgress? dl = ctrl.progress[model.id];
    final String? error = ctrl.errors[model.id];

    return Padding(
      key: ValueKey('fish-audio-model-${model.id}'),
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  model.displayName,
                  style: Theme.of(context).textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (isSelected)
                Chip(
                  label: Text(
                    'fishAudioActiveBadge'.tr,
                    style: const TextStyle(fontSize: 10),
                  ),
                  visualDensity: VisualDensity.compact,
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
            ],
          ),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            children: <Widget>[
              _metaChip(context, model.generationBadge),
              _metaChip(context, model.runtimeLabel),
              _metaChip(context, model.sizeLabel),
              _metaChip(
                context,
                rec.reasonText,
                highlight: rec.isRecommended,
                warning: !rec.hasEnoughDisk || !rec.hasEnoughMemory,
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            model.description,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          if (isDownloading && dl != null) ...<Widget>[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: dl.totalBytes > 0 ? dl.fraction : null),
            const SizedBox(height: 4),
            Text(
              '${(dl.fraction * 100).toStringAsFixed(1)}% · ${formatDownloadSpeed(dl.speedBytesPerSecond)} · ${dl.usingMirror ? 'fishAudioMirrorTag'.tr : dl.activeHost} · ${dl.threads}T · ${dl.completedFiles}/${dl.totalFiles}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (ctrl.runtimeInstalls.containsKey(model.id)) ...<Widget>[
            const SizedBox(height: 8),
            LinearProgressIndicator(value: ctrl.runtimeInstalls[model.id]),
            const SizedBox(height: 4),
            Text(
              'fishAudioRuntimeInstalling'.tr,
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
          if (error != null) ...<Widget>[
            const SizedBox(height: 4),
            Text(
              error,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                color: Theme.of(context).colorScheme.error,
              ),
            ),
          ],
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: <Widget>[
              if (isDownloading)
                OutlinedButton.icon(
                  onPressed: () => ctrl.cancelDownload(model.id),
                  icon: const Icon(Icons.close, size: 16),
                  label: Text('cancel'.tr),
                )
              else if (!isReady)
                FilledButton.icon(
                  onPressed: () => ctrl.downloadModel(model.id),
                  icon: const Icon(Icons.download, size: 16),
                  label: Text('fishAudioDownloadAndConfig'.tr),
                )
              else ...<Widget>[
                if (ctrl.needsRuntimeInstall(model))
                  FilledButton.icon(
                    onPressed: () => ctrl.installRuntime(model.id),
                    icon: const Icon(Icons.build_outlined, size: 16),
                    label: Text('fishAudioRuntimeInstall'.tr),
                  ),
                if (!isSelected)
                  FilledButton.icon(
                    onPressed: () => ctrl.configureModel(model.id),
                    icon: const Icon(Icons.check, size: 16),
                    label: Text('fishAudioUseModel'.tr),
                  ),
                // Only for runtimes the app neither installs nor starts.
                if (!ctrl.store.runtime.canInstall(model.runtimeKind))
                  OutlinedButton.icon(
                    onPressed: () => _copyLaunchCommand(model, ctrl),
                    icon: const Icon(Icons.copy, size: 16),
                    label: Text('fishAudioCopyCommand'.tr),
                  ),
                TextButton.icon(
                  onPressed: () async {
                    final bool? confirmed = await Get.dialog<bool>(
                      EHDialog(
                        title: '${'delete'.tr}?',
                        content: 'deleteModelHint'.trParams({
                          'name': model.displayName,
                        }),
                      ),
                    );
                    if (confirmed == true) {
                      await ctrl.deleteModel(model.id);
                    }
                  },
                  icon: const Icon(Icons.delete_outline, size: 16),
                  label: Text('delete'.tr),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  Widget _metaChip(
    BuildContext context,
    String text, {
    bool highlight = false,
    bool warning = false,
  }) {
    final ColorScheme scheme = Theme.of(context).colorScheme;
    final Color bg =
        highlight
            ? scheme.primaryContainer
            : warning
            ? scheme.errorContainer
            : scheme.surfaceContainerHighest;
    final Color fg =
        highlight
            ? scheme.onPrimaryContainer
            : warning
            ? scheme.onErrorContainer
            : scheme.onSurfaceVariant;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(text, style: TextStyle(fontSize: 10, color: fg)),
    );
  }

  Future<void> _copyLaunchCommand(
    FishAudioModelDescriptor model,
    FishAudioController ctrl,
  ) async {
    final Uri? parsed = Uri.tryParse(fishAudioSetting.endpointUrl.value);
    final int port = parsed != null && parsed.hasPort ? parsed.port : 8080;
    final String modelDir = '${ctrl.resolvedStoragePath}/${model.id}';
    final String command = model.buildLaunchCommand(
      modelDir: modelDir,
      port: port,
    );
    await Clipboard.setData(ClipboardData(text: command));
    toast('fishAudioCommandCopied'.tr);
  }

  Future<void> _editEndpoint(BuildContext context) async {
    final TextEditingController textController = TextEditingController(
      text: fishAudioSetting.endpointUrl.value,
    );
    final String? updated = await showDialog<String>(
      context: context,
      builder:
          (BuildContext dialogContext) => AlertDialog(
            title: Text('fishAudioEndpoint'.tr),
            content: TextField(
              controller: textController,
              decoration: const InputDecoration(
                hintText: FishAudioSetting.defaultEndpointUrl,
              ),
              autofocus: true,
            ),
            actions: <Widget>[
              EHAppleTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('cancel'.tr),
              ),
              EHAppleFilledButton(
                onPressed:
                    () => Navigator.of(
                      dialogContext,
                    ).pop(textController.text.trim()),
                child: Text('OK'.tr),
              ),
            ],
          ),
    );
    textController.dispose();
    if (updated != null && updated.isNotEmpty) {
      await fishAudioSetting.saveEndpointUrl(updated);
    }
  }
}
