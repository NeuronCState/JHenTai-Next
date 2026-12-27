import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'dart:async';
import 'dart:io';

import 'package:jhentai/src/bridge/native_bridge_models.dart';
import 'package:jhentai/src/bridge/native_bridge_service.dart';
import 'package:extended_image/extended_image.dart' show clearDiskCachedImages;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/database/dao/dio_cache_dao.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/network/gallery_network_health.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/app_icons.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_expandable_switch_list_tile.dart';
import 'package:jhentai/src/widget/eh_codex_style_dropdown.dart';
import 'package:path/path.dart';
import 'package:path_provider/path_provider.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';

import '../../../routes/routes.dart';
import '../../../utils/byte_util.dart';
import '../../../utils/route_util.dart';
import '../../../utils/text_input_formatter.dart';
import '../../../utils/toast_util.dart';
import 'proxy/image_routes_card.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';
class SettingNetworkPage extends StatelessWidget {
  const SettingNetworkPage({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('networkSetting'.tr)),
      body: Obx(
        () => EHAppleSettingsListView(
          showMaterialSections: true,
          groups: [
            EHAppleSettingsGroup(
              title: 'accountPool'.tr,
              children: [_buildAccountPoolEntry()],
            ),
            EHAppleSettingsGroup(
              title: 'routesTitle'.tr,
              children: const [ImageRoutesCard()],
            ),
            EHAppleSettingsGroup(
              title: 'networkSectionRoutes'.tr,
              children: [
                _buildEnableDomainFronting(),
                _buildProxyAddress(),
                ListTile(
                  title: Text('galleryNetworkDiagnostics'.tr),
                  trailing: Icon(AppIcons.chevronRight),
                  onTap: () => _showNetworkDiagnostics(context),
                ),
              ],
            ),
            EHAppleSettingsGroup(
              title: 'networkSectionCache'.tr,
              children: [
                EHAppleExpandableSwitchListTile(
                  title: Text('enableSmartCache'.tr),
                  subtitle: Text('enableSmartCacheHint'.tr),
                  value: networkSetting.enableSmartCache.value,
                  onChanged: networkSetting.saveEnableSmartCache,
                  children: [
                    _buildSmartCacheRetention(),
                    _buildSmartCacheMaxSize(),
                    _buildSmartCacheEvictPolicy(),
                    const _CacheSizeTile(),
                    _buildMoveCacheToServer(context),
                  ],
                ),
              ],
            ),
            EHAppleSettingsGroup(
              title: 'networkSectionTimeout'.tr,
              children: [
                _buildTimeoutTile(
                    context: context,
                    title: 'connectTimeout'.tr,
                    value: networkSetting.connectTimeout,
                    onSave: networkSetting.saveConnectTimeout),
                _buildTimeoutTile(
                    context: context,
                    title: 'receiveTimeout'.tr,
                    value: networkSetting.receiveTimeout,
                    onSave: networkSetting.saveReceiveTimeout),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAccountPoolEntry() {
    return ListenableBuilder(
      listenable: accountPoolService,
      builder: (BuildContext context, _) {
        final int active = accountPoolService.activeCount;
        final int total = accountPoolService.totalCount;
        return ListTile(
          leading: const Icon(Icons.group_outlined),
          title: Text('accountPool'.tr),
          subtitle: Text(
            '$active/$total ${'accountPoolStatus_active'.tr} · ${'accountPoolSlotCount'.trParams(<String, String>{'current': '$total', 'max': '${AccountPoolService.maxTotalAccounts}'})}',
          ),
          trailing: Icon(AppIcons.chevronRight).marginOnly(right: 4),
          onTap: () => toRoute(Routes.settingAccount),
        );
      },
    );
  }

  Widget _buildEnableDomainFronting() {
    return EHAppleSwitchListTile(
      title: Text('enableDomainFronting'.tr),
      subtitle: Text('bypassSNIBlocking'.tr),
      value: networkSetting.enableDomainFronting.value,
      onChanged: networkSetting.saveEnableDomainFronting,
    );
  }

  Widget _buildProxyAddress() {
    return ListTile(
      title: Text('proxySetting'.tr),
      subtitle: networkSetting.proxyType.value == JProxyType.system
          ? Text('systemProxyAutomaticHint'.tr)
          : null,
      trailing: Icon(AppIcons.chevronRight).marginOnly(right: 4),
      onTap: () => toRoute(Routes.proxy),
    );
  }

  Future<void> _showNetworkDiagnostics(BuildContext context) async {
    final monitor = ehRequest.systemProxyMonitor;
    await monitor.refresh();
    if (!context.mounted) return;

    final settings = monitor.settings;
    final String route = switch (networkSetting.proxyType.value) {
      JProxyType.system when settings == null => 'systemProxyReadFailed'.tr,
      JProxyType.system when settings?.usesAutoConfiguration == true && settings?.hasProxy == false => 'systemProxyPacOnly'.tr,
      JProxyType.system when monitor.readFailed => 'systemProxyUsingLastSnapshot'.tr,
      JProxyType.system when settings?.hasProxy == true => 'systemProxy'.tr,
      JProxyType.system || JProxyType.direct => 'systemNetworkRoute'.tr,
      JProxyType.http => 'httpProxy'.tr,
      JProxyType.socks5 => 'socks5Proxy'.tr,
      JProxyType.socks4 => 'socks4Proxy'.tr,
    };
    final pages = galleryNetworkHealth.pages.take(2);
    final images = galleryNetworkHealth.images.take(4);
    final List<String> lines = [route];
    if (pages.isEmpty && images.isEmpty) {
      lines.add('networkDiagnosticsEmpty'.tr);
    }
    for (final page in pages) {
      final status = page.value.statusCode;
      lines.add('${page.key} · ${status == null ? 'networkDiagnosticsFailed'.tr : 'HTTP $status'} · ${page.value.elapsed.inMilliseconds} ms');
    }
    for (final image in images) {
      final headers = image.headersElapsed;
      final status = image.statusCode;
      lines.add('${Uri.parse(image.origin).host} · ${status == null ? 'networkDiagnosticsFailed'.tr : 'HTTP $status'}');
      lines.add([
        if (headers != null) 'networkDiagnosticsHeaders'.trParams({'ms': '${headers.inMilliseconds}'}),
        if (headers != null && image.bytes > 0)
          'networkDiagnosticsTransfer'.trParams({'ms': '${(image.elapsed - headers).inMilliseconds}', 'size': byte2String(image.bytes.toDouble())}),
        if (!image.succeeded) 'networkDiagnosticsFailed'.tr,
      ].join(' · '));
    }
    await showDialog<void>(
      context: context,
      builder: (_) => EHDialog(
        title: 'galleryNetworkDiagnostics'.tr,
        content: lines.where((line) => line.isNotEmpty).join('\n'),
        showCancelButton: false,
      ),
    );
  }

  Widget _buildSmartCacheRetention() {
    return ListTile(
      title: Text('smartCacheRetention'.tr),
      subtitle: Text('smartCacheRetentionHint'.tr),
      trailing: EHCodexStyleDropdown<Duration>(
        value: networkSetting.smartCacheRetention.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (Duration? newValue) =>
            networkSetting.saveSmartCacheRetention(newValue!),
        items: [
          DropdownMenuItem(child: Text('unlimited'.tr), value: Duration.zero),
          DropdownMenuItem(
            child: Text('1d'.tr),
            value: const Duration(days: 1),
          ),
          DropdownMenuItem(
            child: Text('3d'.tr),
            value: const Duration(days: 3),
          ),
          DropdownMenuItem(
            child: Text('7d'.tr),
            value: const Duration(days: 7),
          ),
          DropdownMenuItem(
            child: Text('30d'.tr),
            value: const Duration(days: 30),
          ),
        ],
      ),
    );
  }

  Widget _buildSmartCacheMaxSize() {
    return ListTile(
      title: Text('smartCacheMaxSize'.tr),
      subtitle: Text('smartCacheMaxSizeHint'.tr),
      trailing: EHCodexStyleDropdown<int>(
        value: networkSetting.smartCacheMaxSizeMB.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (int? newValue) =>
            networkSetting.saveSmartCacheMaxSizeMB(newValue ?? 0),
        items: [
          DropdownMenuItem(child: Text('unlimited'.tr), value: 0),
          const DropdownMenuItem(child: Text('512MB'), value: 512),
          const DropdownMenuItem(child: Text('1GB'), value: 1024),
          const DropdownMenuItem(child: Text('2GB'), value: 2048),
          const DropdownMenuItem(child: Text('5GB'), value: 5120),
          const DropdownMenuItem(child: Text('10GB'), value: 10240),
        ],
      ),
    );
  }

  Widget _buildSmartCacheEvictPolicy() {
    return ListTile(
      title: Text('smartCacheEvictPolicy'.tr),
      subtitle: Text('smartCacheEvictPolicyHint'.tr),
      trailing: EHCodexStyleDropdown<SmartCacheEvictPolicy>(
        value: networkSetting.smartCacheEvictPolicy.value,
        elevation: 4,
        alignment: AlignmentDirectional.centerEnd,
        onChanged: (SmartCacheEvictPolicy? newValue) =>
            networkSetting.saveSmartCacheEvictPolicy(
          newValue ?? SmartCacheEvictPolicy.addedDate,
        ),
        items: [
          DropdownMenuItem(
            child: Text('smartCacheEvictByAddedDate'.tr),
            value: SmartCacheEvictPolicy.addedDate,
          ),
          DropdownMenuItem(
            child: Text('smartCacheEvictByUsageFrequency'.tr),
            value: SmartCacheEvictPolicy.usageFrequency,
          ),
        ],
      ),
    );
  }

  Widget _buildMoveCacheToServer(BuildContext context) {
    return GetBuilder<LanDeviceTrustService>(
      id: LanDeviceTrustService.devicesChangedId,
      builder: (service) {
        final bool connected = service.hasConnectedDevice;
        return ListTile(
          enabled: connected,
          leading: Icon(
            Icons.cloud_upload_outlined,
            color: connected ? null : Theme.of(context).disabledColor,
          ),
          title: Text('moveCacheToServer'.tr),
          subtitle: Text(
            connected
                ? 'moveCacheToServerHint'.tr
                : 'moveCacheToServerDisabledHint'.tr,
          ),
          onTap: connected ? () => unawaited(_moveCacheToServer()) : null,
        );
      },
    );
  }

  Future<void> _moveCacheToServer() async {
    final int uploaded =
        await lanSharingRuntime.pushIndexedImageCacheToServer();
    toast('moveCacheToServerDone'.trParams({'count': '$uploaded'}));
  }

  Widget _buildTimeoutTile({
    required BuildContext context,
    required String title,
    required RxInt value,
    required Future<void> Function(int) onSave,
  }) {
    return Obx(
      () => ListTile(
        title: Text(title),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('${value.value} ms',
                style: UIConfig.settingPageListTileTrailingTextStyle(context)),
            const Icon(Icons.keyboard_arrow_right).marginOnly(left: 4),
          ],
        ),
        onTap: () async {
          int? result = await showDialog<int>(
            context: context,
            builder: (context) =>
                _TimeoutSettingDialog(title: title, initialValue: value.value),
          );
          if (result != null) {
            await onSave(result);
            toast('saveSuccess'.tr);
          }
        },
      ),
    );
  }
}

/// Shows the total size of the page cache (dio_cache) plus the image cache
/// (cacheimage/), with refresh and clear actions.
class _CacheSizeTile extends StatefulWidget {
  const _CacheSizeTile({Key? key}) : super(key: key);

  @override
  State<_CacheSizeTile> createState() => _CacheSizeTileState();
}

class _CacheSizeTileState extends State<_CacheSizeTile> {
  LoadingState loadingState = LoadingState.idle;
  String sizeText = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  Future<void> _load() async {
    if (loadingState == LoadingState.loading) {
      return;
    }

    setState(() => loadingState = LoadingState.loading);

    try {
      final int totalBytes = await _getTotalCacheSize();
      sizeText = byte2String(totalBytes.toDouble());
      if (!mounted) {
        return;
      }
      setState(() => loadingState = LoadingState.success);
    } catch (e) {
      log.error('Get cache size failed', e);
      sizeText = '-1B';
      if (!mounted) {
        return;
      }
      setState(() => loadingState = LoadingState.error);
    }
  }

  Future<void> _clear() async {
    if (loadingState == LoadingState.loading) {
      return;
    }

    await ehRequest.removeAllCache();
    await clearDiskCachedImages();
    // Darwin's temporary directory is the user-domain Caches directory.
    if (Platform.isIOS || Platform.isMacOS) {
      final cache = await getTemporaryDirectory();
      final thumbnails = Directory(join(cache.path, 'JHenTaiNativeThumbnails'));
      try {
        if (await thumbnails.exists()) {
          await thumbnails.delete(recursive: true);
        }
      } on FileSystemException catch (error) {
        if (await thumbnails.exists()) {
          log.warning('Could not clear native thumbnail cache: $error');
        }
      }
    }
    nativeBridgeService.emitEvent(NativeBridgeEvent.settingsChanged, {
      'section': 'cache',
      'key': 'imagesCleared',
    });
    toast('clearSuccess'.tr, isCenter: false);
    _load();
  }

  @override
  Widget build(BuildContext context) {
    return ListTile(
      title: Text('cacheSize'.tr),
      subtitle: Text(
        loadingState == LoadingState.loading || sizeText.isEmpty
            ? 'loading'.tr
            : sizeText,
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          EHAppleIconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
          const SizedBox(width: 8),
          EHAppleIconButton(
              onPressed: _clear, icon: const Icon(Icons.delete_outline)),
        ],
      ),
    );
  }
}

Future<int> _getTotalCacheSize() async {
  final int pageBytes = await DioCacheDao.getTotalSize();
  final int imageBytes = await compute(
    _computeImageCacheSize,
    join(pathService.tempDir.path, PathService.smartCacheFolderName),
  );
  return pageBytes + imageBytes;
}

int _computeImageCacheSize(String dirPath) {
  Directory dir = Directory(dirPath);
  if (!dir.existsSync()) {
    return 0;
  }
  return dir.listSync().fold<int>(
        0,
        (previousValue, element) =>
            previousValue + (element as File).lengthSync(),
      );
}

class _TimeoutSettingDialog extends StatefulWidget {
  final String title;
  final int initialValue;

  const _TimeoutSettingDialog(
      {Key? key, required this.title, required this.initialValue})
      : super(key: key);

  @override
  State<_TimeoutSettingDialog> createState() => _TimeoutSettingDialogState();
}

class _TimeoutSettingDialogState extends State<_TimeoutSettingDialog> {
  static const int min = 0;
  static const int max = 60000;
  static const int step = 500;

  late int value;
  late final TextEditingController controller;

  @override
  void initState() {
    super.initState();
    value = widget.initialValue.clamp(min, max);
    controller = TextEditingController(text: value.toString());
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      contentPadding: const EdgeInsets.fromLTRB(24, 12, 24, 16),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.baseline,
              textBaseline: TextBaseline.alphabetic,
              children: [
                Text('$value',
                    style: const TextStyle(
                        fontSize: 28, fontWeight: FontWeight.bold)),
                const SizedBox(width: 4),
                Text('ms',
                    style: TextStyle(
                        fontSize: 14, color: Theme.of(context).hintColor)),
              ],
            ),
            EHAppleSlider(
              value: value.toDouble(),
              min: min.toDouble(),
              max: max.toDouble(),
              divisions: (max - min) ~/ step,
              label: '$value ms',
              onChanged: (double v) => _setValue(v.round()),
            ),
            EHAppleTextField(
              controller: controller,
              keyboardType: TextInputType.number,
              textAlign: TextAlign.center,
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                IntRangeTextInputFormatter(minValue: min, maxValue: max),
              ],
              decoration: InputDecoration(
                isDense: true,
                suffixText: 'ms',
                errorText: _hasError() ? 'invalid'.tr : null,
              ),
              onSubmitted: (String text) => _confirm(),
              onChanged: (String text) {
                int? parsed = _parse();
                if (parsed != null) {
                  setState(() => value = parsed);
                }
              },
            ),
          ],
        ),
      ),
      actions: [
        EHAppleTextButton(onPressed: backRoute, child: Text('cancel'.tr)),
        EHAppleTextButton(onPressed: _confirm, child: Text('OK'.tr)),
      ],
    );
  }

  int? _parse() {
    int? parsed = int.tryParse(controller.text);
    if (parsed == null || parsed < min || parsed > max) {
      return null;
    }
    return parsed;
  }

  bool _hasError() => controller.text.isNotEmpty && _parse() == null;

  void _setValue(int newValue) {
    setState(() {
      value = newValue;
      controller.text = newValue.toString();
    });
  }

  void _confirm() {
    int? parsed = _parse();
    if (parsed == null) {
      return;
    }
    backRoute(result: parsed);
  }
}
