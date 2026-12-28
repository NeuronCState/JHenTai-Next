import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:jhentai/src/mixin/window_widget_mixin.dart';
import 'package:jhentai/src/pages/lock_page.dart';
import 'package:jhentai/src/service/windows_service.dart';
import 'package:jhentai/src/setting/security_setting.dart';
import 'package:jhentai/src/utils/byte_util.dart';
import 'package:jhentai/src/utils/system_resource_sampler.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:window_manager/window_manager.dart';

class LanSilentModePage extends StatefulWidget {
  const LanSilentModePage({super.key});

  @override
  State<LanSilentModePage> createState() => _LanSilentModePageState();
}

class _LanSilentModePageState extends State<LanSilentModePage>
    with WindowListener, WindowWidgetMixin {
  final SystemResourceSampler _resourceSampler = SystemResourceSampler();
  SystemResourceSnapshot? _resources;
  Map<String, dynamic>? _stats;
  List<Map<String, dynamic>> _models = const <Map<String, dynamic>>[];
  bool _loading = true;
  bool _authenticatingExit = false;
  Timer? _refreshTimer;

  bool get _requiresAuthToExit =>
      securitySetting.enablePasswordAuth.isTrue ||
      securitySetting.enableBiometricAuth.isTrue;

  @override
  void initState() {
    super.initState();
    _resources = _resourceSampler.sample();
    unawaited(windowService.setSilentModeActive(true));
    unawaited(_refreshAll(initial: true));
    _refreshTimer = Timer.periodic(
      const Duration(seconds: 2),
      (_) => unawaited(_refreshAll()),
    );
  }

  @override
  void dispose() {
    _refreshTimer?.cancel();
    unawaited(windowService.setSilentModeActive(false));
    super.dispose();
  }

  Future<void> _refreshAll({bool initial = false}) async {
    if (initial && mounted) {
      setState(() => _loading = true);
    }
    try {
      final results = await Future.wait<dynamic>(<Future<dynamic>>[
        nativeBridgeService.v3Handlers.handleLanGetHostDashboardStats(),
        nativeBridgeService.v3Handlers.handleAIListModels(),
      ]);
      if (!mounted) {
        return;
      }
      final Map<String, dynamic> stats =
          results[0] as Map<String, dynamic>;
      final Map<String, dynamic> modelsPayload =
          results[1] as Map<String, dynamic>;
      final List<dynamic> rawModels =
          modelsPayload['models'] as List<dynamic>? ?? const <dynamic>[];
      setState(() {
        _resources = _resourceSampler.sample();
        _stats = stats;
        _models = rawModels
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _loading = false);
      }
    }
  }

  Future<void> _downloadModel(String id, String area) async {
    try {
      await nativeBridgeService.v3Handlers.handleAIDownloadModel(
        <String, dynamic>{'id': id, 'area': area},
      );
      await _refreshAll();
    } catch (e) {
      toast(e.toString());
    }
  }

  Future<void> _selectModel(String id, String area) async {
    try {
      await nativeBridgeService.v3Handlers.handleAISelectModel(
        <String, dynamic>{'id': id, 'area': area},
      );
      await _refreshAll();
    } catch (e) {
      toast(e.toString());
    }
  }

  Future<void> _deleteModel(String id, String area, String name) async {
    final bool? confirmed = await Get.dialog<bool>(
      EHDialog(
        title: '${'delete'.tr}?',
        content: 'deleteModelHint'.trParams({'name': name}),
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await nativeBridgeService.v3Handlers.handleAIDeleteModel(
        <String, dynamic>{'id': id, 'area': area},
      );
      await _refreshAll();
    } catch (e) {
      toast(e.toString());
    }
  }

  List<EHAppleSettingsGroup> _buildCategorizedModelGroups() {
    const List<({String area, String titleKey})> modules =
        <({String area, String titleKey})>[
          (area: 'ocr', titleKey: 'lanSilentModuleOcr'),
          (area: 'detection', titleKey: 'lanSilentModuleDetection'),
          (area: 'inpaint', titleKey: 'lanSilentModuleInpaint'),
          (area: 'translation', titleKey: 'lanSilentModuleTranslation'),
          (area: 'superResolution', titleKey: 'lanSilentModuleSuperRes'),
          (area: 'voice', titleKey: 'lanSilentModuleVoice'),
          (area: 'asr', titleKey: 'lanSilentModuleAsr'),
        ];

    final List<EHAppleSettingsGroup> groups = <EHAppleSettingsGroup>[];
    for (final module in modules) {
      final List<Map<String, dynamic>> items =
          _models.where((m) => m['area']?.toString() == module.area).toList();
      if (items.isEmpty) {
        continue;
      }
      groups.add(
        EHAppleSettingsGroup(
          title: module.titleKey.tr,
          children: items.map((Map<String, dynamic> model) {
            final String id = model['id']?.toString() ?? '';
            final String area = model['area']?.toString() ?? '';
            final String name = model['name']?.toString() ?? id;
            final String? sizeLabel = model['sizeLabel']?.toString();
            final String? recReason = model['recommendationReason']?.toString();
            final bool installed = model['isInstalled'] == true;
            final bool isSelected = model['isSelected'] == true && installed;
            final bool downloading = model['isDownloading'] == true;
            final double progress =
                (model['progress'] as num?)?.toDouble() ?? 0.0;
            final List<String> subParts = <String>[
              if (sizeLabel != null && sizeLabel.isNotEmpty) sizeLabel,
              if (recReason != null && recReason.isNotEmpty) recReason,
            ];
            return ListTile(
              leading: Icon(
                installed
                    ? (isSelected
                        ? Icons.radio_button_checked
                        : Icons.radio_button_unchecked)
                    : Icons.download_for_offline_outlined,
                color: isSelected ? Theme.of(context).colorScheme.primary : null,
              ),
              title: Text(name),
              subtitle: subParts.isNotEmpty ? Text(subParts.join(' · ')) : null,
              onTap: installed && !isSelected && area != 'asr'
                  ? () => _selectModel(id, area)
                  : null,
              trailing: installed && area == 'asr'
                  // Speech recognition models cannot be selected.
                  ? IconButton(
                      tooltip: 'delete'.tr,
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () => _deleteModel(id, area, name),
                    )
                  : installed
                  ? (isSelected
                      ? Text(
                          'lanModelActiveBadge'.tr,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        )
                      : OutlinedButton(
                          onPressed: () => _selectModel(id, area),
                          child: Text('lanModelUse'.tr),
                        ))
                  : (downloading
                      ? SizedBox(
                          width: 64,
                          child: LinearProgressIndicator(
                            value: progress > 0 && progress <= 1
                                ? progress
                                : null,
                          ),
                        )
                      : FilledButton.tonal(
                          onPressed: () => _downloadModel(id, area),
                          child: Text('download'.tr),
                        )),
            );
          }).toList(),
        ),
      );
    }
    return groups;
  }

  Future<void> _exitSilentMode() async {
    if (_authenticatingExit) {
      return;
    }
    if (_requiresAuthToExit) {
      _authenticatingExit = true;
      try {
        final bool? verified = await Get.to<bool>(
          () => const LockPage(verifyOnly: true),
        );
        if (verified != true) {
          return;
        }
      } finally {
        _authenticatingExit = false;
      }
    }
    await windowService.setSilentModeActive(false);
    if (mounted) {
      Get.back();
    }
  }

  @override
  Widget build(BuildContext context) {
    final Map<String, dynamic> stats = _stats ?? const <String, dynamic>{};
    final int downloadedCount =
        (stats['downloadedGalleryCount'] as num?)?.toInt() ?? 0;
    final int localCount = (stats['localGalleryCount'] as num?)?.toInt() ?? 0;
    final int totalCount = (stats['totalGalleryCount'] as num?)?.toInt() ?? 0;
    final int localDownloadBytes =
        (stats['localDownloadBytes'] as num?)?.toInt() ?? 0;
    final int localCacheBytes =
        (stats['localCacheBytes'] as num?)?.toInt() ?? 0;
    final int sentBytes = (stats['sentBytes'] as num?)?.toInt() ?? 0;
    final int receivedBytes = (stats['receivedBytes'] as num?)?.toInt() ?? 0;
    final int totalTransferredBytes =
        (stats['totalTransferredBytes'] as num?)?.toInt() ?? 0;
    final List<Map<String, dynamic>> connectedDevices =
        (stats['connectedDevices'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();

    final int activeTaskCount =
        (stats['activeTaskCount'] as num?)?.toInt() ?? 0;
    final int queuedTaskCount =
        (stats['queuedTaskCount'] as num?)?.toInt() ?? 0;
    final List<Map<String, dynamic>> tasks =
        (stats['tasks'] as List<dynamic>? ?? const <dynamic>[])
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
    final SystemResourceSnapshot? resources = _resources;

    return PopScope(
      canPop: !_requiresAuthToExit,
      onPopInvokedWithResult: (bool didPop, Object? _) {
        if (!didPop) {
          unawaited(_exitSilentMode());
        }
      },
      child: buildWindow(
        child: Scaffold(
          appBar: EHAppBar(
            automaticallyImplyLeading: false,
            centerTitle: true,
            title: Text('lanSilentMode'.tr),
            actions: [
              IconButton(
                tooltip: 'refresh'.tr,
                onPressed: () => _refreshAll(),
                icon: const Icon(Icons.refresh),
              ),
              TextButton.icon(
                onPressed: _exitSilentMode,
                icon: const Icon(Icons.exit_to_app),
                label: Text('lanExitSilentMode'.tr),
              ),
            ],
          ),
          body: _loading && _stats == null
              ? const Center(child: CircularProgressIndicator())
              : EHAppleSettingsListView(
                  groups: [
                    EHAppleSettingsGroup(
                      title: 'lanSilentModeStatus'.tr,
                      children: [
                        ListTile(
                          leading: const Icon(
                            Icons.nights_stay_outlined,
                            color: Colors.green,
                          ),
                          title: Text('lanSilentModeActiveTitle'.tr),
                          subtitle: Text('lanSilentModeActiveHint'.tr),
                          trailing: OutlinedButton(
                            onPressed: _exitSilentMode,
                            child: Text('lanExitSilentMode'.tr),
                          ),
                        ),
                      ],
                    ),
                    if (resources != null &&
                        (resources.cpuUsage != null ||
                            resources.memoryUsage != null))
                      EHAppleSettingsGroup(
                        title: '硬件监控',
                        children: [
                          if (resources.cpuUsage != null)
                            ListTile(
                              leading: const Icon(Icons.memory),
                              title: Text('CPU (${resources.cpuCores} 核)'),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: LinearProgressIndicator(
                                  value: resources.cpuUsage,
                                ),
                              ),
                              trailing: Text(
                                '${(resources.cpuUsage! * 100).round()}%',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                            ),
                          if (resources.memoryUsage != null)
                            ListTile(
                              leading: const Icon(Icons.storage_outlined),
                              title: Text(
                                '内存 (${byte2String(resources.memoryUsedBytes.toDouble())} / ${byte2String(resources.memoryTotalBytes.toDouble())})',
                              ),
                              subtitle: Padding(
                                padding: const EdgeInsets.only(top: 6),
                                child: LinearProgressIndicator(
                                  value: resources.memoryUsage,
                                ),
                              ),
                              trailing: Text(
                                '${(resources.memoryUsage! * 100).round()}%',
                                style: Theme.of(context).textTheme.titleSmall,
                              ),
                            ),
                        ],
                      ),
                    EHAppleSettingsGroup(
                      title:
                          '任务队列（运行中 $activeTaskCount · 排队中 $queuedTaskCount）',
                      children: tasks.isEmpty
                          ? [
                              const ListTile(
                                leading: Icon(Icons.inbox_outlined),
                                title: Text('当前没有活动任务'),
                              ),
                            ]
                          : tasks.map((Map<String, dynamic> task) {
                              final String title =
                                  task['title']?.toString() ?? 'Task';
                              final String subtitle =
                                  task['subtitle']?.toString() ?? '';
                              final String status =
                                  task['status']?.toString() ?? 'running';
                              final double progress =
                                  (task['progress'] as num?)?.toDouble() ?? 0;
                              final String kind =
                                  task['kind']?.toString() ?? '';
                              final IconData icon = switch (kind) {
                                'compute' => Icons.auto_awesome_outlined,
                                'modelDownload' => Icons.cloud_download_outlined,
                                _ => Icons.downloading_outlined,
                              };
                              return ListTile(
                                leading: Icon(icon),
                                title: Text(
                                  title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                subtitle: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    if (subtitle.isNotEmpty) Text(subtitle),
                                    const SizedBox(height: 4),
                                    LinearProgressIndicator(
                                      value: progress > 0 && progress <= 1
                                          ? progress
                                          : null,
                                    ),
                                  ],
                                ),
                                trailing: Text(
                                  status == 'queued'
                                      ? '排队中'
                                      : '${(progress * 100).round()}%',
                                  style: Theme.of(context).textTheme.bodySmall,
                                ),
                              );
                            }).toList(),
                    ),
                EHAppleSettingsGroup(
                  title: 'lanHostStorageOverview'.tr,
                  children: [
                    ListTile(
                      leading: const Icon(Icons.collections_bookmark_outlined),
                      title: Text('lanLocalGalleryCount'.tr),
                      subtitle: Text(
                        '${'download'.tr}: $downloadedCount  ·  ${'local'.tr}: $localCount',
                      ),
                      trailing: Text(
                        '$totalCount',
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text('lanLocalFileSize'.tr),
                      trailing: Text(
                        byte2String(localDownloadBytes.toDouble()),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.cached),
                      title: Text('cacheSize'.tr),
                      trailing: Text(
                        byte2String(localCacheBytes.toDouble()),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                    ListTile(
                      leading: const Icon(Icons.swap_vert_circle_outlined),
                      title: Text('lanTrafficTotal'.tr),
                      subtitle: Text(
                        '${'lanTrafficSent'.tr}: ${byte2String(sentBytes.toDouble())}  ·  '
                        '${'lanTrafficReceived'.tr}: ${byte2String(receivedBytes.toDouble())}',
                      ),
                      trailing: Text(
                        byte2String(totalTransferredBytes.toDouble()),
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ],
                ),
                EHAppleSettingsGroup(
                  title:
                      '${'lanConnectedDevices'.tr} (${connectedDevices.length})',
                  children: connectedDevices.isEmpty
                      ? [
                          ListTile(
                            leading: const Icon(
                              Icons.devices_other_outlined,
                            ),
                            title: Text('lanNoConnectedDevices'.tr),
                            subtitle: Text('lanWaitingConnection'.tr),
                          ),
                        ]
                      : connectedDevices.map((Map<String, dynamic> device) {
                          final String name =
                              device['name']?.toString() ?? 'Device';
                          final int sendRate =
                              (device['sendBytesPerSecond'] as num?)?.toInt() ??
                              0;
                          final int receiveRate =
                              (device['receiveBytesPerSecond'] as num?)
                                  ?.toInt() ??
                              0;
                          final int devSent =
                              (device['sentBytes'] as num?)?.toInt() ?? 0;
                          final int devRecv =
                              (device['receivedBytes'] as num?)?.toInt() ?? 0;
                          return ListTile(
                            leading: Container(
                              width: 10,
                              height: 10,
                              decoration: const BoxDecoration(
                                color: Colors.green,
                                shape: BoxShape.circle,
                              ),
                            ),
                            title: Text(name),
                            subtitle: Text(
                              '${'lanSendRate'.tr}: ${byte2String(sendRate.toDouble())}/s  ·  '
                              '${'lanReceiveRate'.tr}: ${byte2String(receiveRate.toDouble())}/s\n'
                              '${'lanTrafficSent'.tr}: ${byte2String(devSent.toDouble())}  ·  '
                              '${'lanTrafficReceived'.tr}: ${byte2String(devRecv.toDouble())}',
                            ),
                            isThreeLine: true,
                          );
                        }).toList(),
                ),
                ..._buildCategorizedModelGroups(),
              ],
            ),
        ),
      ),
    );
  }
}
