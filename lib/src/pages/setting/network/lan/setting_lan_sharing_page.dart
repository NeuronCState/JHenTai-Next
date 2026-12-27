import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/model/lan_unified_state.dart';
import 'package:jhentai/src/pages/setting/network/lan/lan_sharing_card_state.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart';
import 'package:jhentai/src/service/lan_sharing_runtime.dart';
import 'package:jhentai/src/service/lan_unified_state_service.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/setting/advanced_setting.dart';
import 'package:jhentai/src/utils/byte_util.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';
import 'package:jhentai/src/widget/eh_glass_dialog.dart';
import 'package:jhentai/src/widget/lan_trust_dialog.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

import 'package:jhentai/src/widget/eh_app_bar.dart';

part 'lan_sharing_phone_view.dart';

Future<bool?> showLanRevokeTrustConfirmationDialog(
  BuildContext context, {
  required String deviceName,
}) {
  if (ThemeConfig.isApple) {
    final NavigatorState navigator = Navigator.of(context, rootNavigator: true);
    final Brightness brightness = Theme.of(context).brightness;
    return showCupertinoDialog<bool>(
      context: context,
      builder: (_) => _AppleLanRevokeTrustDialog(
        brightness: brightness,
        settings: UIConfig.glassDialogSettings(context),
        title: 'lanRevokeTrust'.tr,
        message: 'lanRevokeTrustHint'.trParams({'name': deviceName}),
        cancelLabel: 'cancel'.tr,
        confirmLabel: 'lanRevokeTrust'.tr,
        onCancel: () => navigator.pop(false),
        onConfirm: () => navigator.pop(true),
      ),
    );
  }
  return showDialog<bool>(
    context: context,
    builder:
        (dialogContext) => AlertDialog(
          title: Text('lanRevokeTrust'.tr),
          content: Text('lanRevokeTrustHint'.trParams({'name': deviceName})),
          actions: [
            EHAppleTextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text('cancel'.tr),
            ),
            EHAppleTextButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(
                'lanRevokeTrust'.tr,
                style: TextStyle(
                  color: Theme.of(dialogContext).colorScheme.error,
                ),
              ),
            ),
          ],
        ),
  );
}

class _AppleLanRevokeTrustDialog extends StatelessWidget {
  const _AppleLanRevokeTrustDialog({
    required this.brightness,
    required this.settings,
    required this.title,
    required this.message,
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
  });

  final Brightness brightness;
  final LiquidGlassSettings settings;
  final String title;
  final String message;
  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback onCancel;
  final VoidCallback onConfirm;

  @override
  Widget build(BuildContext context) {
    final bool isDark = brightness == Brightness.dark;
    final Color primaryText =
        isDark ? const Color(0xFFF5F5F7) : const Color(0xFF1D1D1F);
    final Color secondaryText =
        isDark ? const Color(0xFFB0B0B5) : const Color(0xFF6E6E73);
    final Color buttonFill =
        isDark
            ? Colors.white.withValues(alpha: 0.12)
            : Colors.black.withValues(alpha: 0.06);
    final Color buttonBorder =
        isDark
            ? Colors.white.withValues(alpha: 0.20)
            : Colors.black.withValues(alpha: 0.10);

    return Center(
      child: Material(
        type: MaterialType.transparency,
        child: SizedBox(
          width: 280,
          child: Stack(
            children: [
              // Keep the refractive surface behind the foreground. GlassDialog
              // nests its text and GlassButtons inside the shader layer, which
              // can recapture glyphs as bright coloured baseline-like ghosts.
              Positioned.fill(
                child: GlassCard(
                  useOwnLayer: true,
                  settings: settings,
                  shape: const LiquidRoundedSuperellipse(borderRadius: 22),
                  padding: EdgeInsets.zero,
                  child: const SizedBox.expand(),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      key: const Key('lanRevokeDialogTitle'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: primaryText,
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                        decoration: TextDecoration.none,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      message,
                      key: const Key('lanRevokeDialogMessage'),
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: secondaryText,
                        fontSize: 14,
                        height: 1.4,
                        decoration: TextDecoration.none,
                      ),
                    ),
                    const SizedBox(height: 20),
                    Row(
                      children: [
                        Expanded(
                          child: _AppleDialogAction(
                            label: cancelLabel,
                            foregroundColor: primaryText,
                            backgroundColor: buttonFill,
                            borderColor: buttonBorder,
                            onPressed: onCancel,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: _AppleDialogAction(
                            label: confirmLabel,
                            foregroundColor: Theme.of(context).colorScheme.error,
                            backgroundColor: buttonFill,
                            borderColor: buttonBorder,
                            onPressed: onConfirm,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _AppleDialogAction extends StatelessWidget {
  const _AppleDialogAction({
    required this.label,
    required this.foregroundColor,
    required this.backgroundColor,
    required this.borderColor,
    required this.onPressed,
  });

  final String label;
  final Color foregroundColor;
  final Color backgroundColor;
  final Color borderColor;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: backgroundColor,
        border: Border.all(color: borderColor, width: 0.8),
        borderRadius: BorderRadius.circular(12),
      ),
      child: CupertinoButton(
        minimumSize: const Size(0, 44),
        padding: EdgeInsets.zero,
        borderRadius: BorderRadius.circular(12),
        onPressed: onPressed,
        child: Text(
          label,
          style: TextStyle(
            color: foregroundColor,
            fontSize: 16,
            fontWeight: FontWeight.w600,
            decoration: TextDecoration.none,
          ),
        ),
      ),
    );
  }
}

class SettingLanSharingPage extends StatelessWidget {
  const SettingLanSharingPage({super.key, this.phoneLayout});

  /// Overrides the platform check, for tests.
  final bool? phoneLayout;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('lanSharing'.tr)),
      body: GetBuilder<LanDeviceTrustService>(
        id: LanDeviceTrustService.identityChangedId,
        builder: (service) {
          final bool phone = phoneLayout ?? GetPlatform.isMobile;
          if (phone) {
            if (service.isEnabled) {
              return const _LanSharingPhoneView();
            }
            return EHAppleSettingsListView(
              groups: [
                EHAppleSettingsGroup(
                  children: [
                    _LanStatusCard(
                      state: LanStatusCardState.resolve(
                        enabled: false,
                        devices: const [],
                        connectionOf: service.connectionFor,
                      ),
                    ),
                  ],
                ),
              ],
            );
          }
          if (!service.isEnabled) {
            return EHAppleSettingsListView(
              groups: [
                EHAppleSettingsGroup(
                  children: [
                    ListTile(
                      title: Text('lanSharingDisabled'.tr),
                      subtitle: Text('lanSharingDisabledHint'.tr),
                      leading: const Icon(Icons.wifi_off),
                    ),
                  ],
                ),
              ],
            );
          }
          return GetBuilder<LanDeviceTrustService>(
            id: LanDeviceTrustService.devicesChangedId,
            builder:
                (service) => EHAppleSettingsListView(
                  groups: [
                    if (GetPlatform.isDesktop)
                      EHAppleSettingsGroup(
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: SizedBox(
                              width: double.infinity,
                              child: FilledButton.icon(
                                key: const ValueKey('lan-standalone-silent-mode-button'),
                                icon: const Icon(Icons.nights_stay),
                                label: Text('lanEnterSilentMode'.tr),
                                onPressed: () => toRoute(Routes.lanSilentMode),
                              ),
                            ),
                          ),
                        ],
                      ),
                    EHAppleSettingsGroup(
                      title: 'lanLocalDevice'.tr,
                      children: _localDeviceTiles(context, service),
                    ),
                    EHAppleSettingsGroup(
                      children: [
                        _localTabSwitch(),
                        if (GetPlatform.isDesktop)
                          Obx(
                            () => EHAppleSwitchListTile(
                              title: Text('lanServerMode'.tr),
                              subtitle: Text('lanServerModeHint'.tr),
                              value: advancedSetting.lanServerMode.value,
                              onChanged: advancedSetting.saveLanServerMode,
                            ),
                          ),
                        _activeBroadcastSwitch(),
                        _preferredServerTile(),
                        if (GetPlatform.isDesktop)
                          Obx(
                            () => EHAppleSwitchListTile(
                              title: Text('lanStayResident'.tr),
                              subtitle: Text('lanStayResidentHint'.tr),
                              value: advancedSetting.lanStayResident.value,
                              onChanged: advancedSetting.saveLanStayResident,
                            ),
                          ),
                      ],
                    ),
                    EHAppleSettingsGroup(
                      title: 'lanTrafficStats'.tr,
                      children: [_trafficTile()],
                    ),
                    EHAppleSettingsGroup(
                      title: 'lanUnifiedState'.tr,
                      children: [_unifiedStateTile()],
                    ),
                    EHAppleSettingsGroup(
                      title: 'lanNearbyDevices'.tr,
                      children: [
                        GetBuilder<LanDeviceTrustService>(
                          id: LanDeviceTrustService.discoveredDevicesChangedId,
                          builder: (service) {
                            final peers =
                                service.discoveredPeers
                                    .where(
                                      (peer) =>
                                          service.deviceById(peer.deviceId) ==
                                          null,
                                    )
                                    .toList();
                            if (peers.isEmpty) {
                              return ListTile(
                                title: Text('lanSearchingDevices'.tr),
                                subtitle: Text('lanSearchingDevicesHint'.tr),
                                leading: const Icon(Icons.radar),
                              );
                            }
                            return Column(
                              children:
                                  peers
                                      .map(
                                        (peer) =>
                                            _DiscoveredDeviceTile(peer: peer),
                                      )
                                      .toList(),
                            );
                          },
                        ),
                      ],
                    ),
                    EHAppleSettingsGroup(
                      title: 'lanIncomingPairingRequests'.tr,
                      children: [
                        GetBuilder<LanDeviceTrustService>(
                          id: LanDeviceTrustService.incomingPairingsChangedId,
                          builder: (service) {
                            if (service.incomingPairingRequests.isEmpty) {
                              return ListTile(
                                title: Text('lanNoIncomingPairingRequests'.tr),
                                leading: const Icon(
                                  Icons.mark_email_read_outlined,
                                ),
                              );
                            }
                            return Column(
                              children:
                                  service.incomingPairingRequests
                                      .map(
                                        (request) => _IncomingPairingTile(
                                          request: request,
                                        ),
                                      )
                                      .toList(),
                            );
                          },
                        ),
                      ],
                    ),
                    EHAppleSettingsGroup(
                      title: 'lanTrustedDevices'.tr,
                      children:
                          service.trustedDevices.isEmpty
                              ? [
                                ListTile(
                                  title: Text('lanNoTrustedDevices'.tr),
                                  subtitle: Text('lanNoTrustedDevicesHint'.tr),
                                  leading: const Icon(Icons.phonelink_off),
                                ),
                              ]
                              : service.trustedDevices
                                  .map(
                                    (device) => _TrustedDeviceTile(
                                      key: ValueKey(device.deviceId),
                                      device: device,
                                    ),
                                  )
                                  .toList(),
                    ),
                  ],
                ),
          );
        },
      ),
    );
  }

  static List<Widget> _localDeviceTiles(
    BuildContext context,
    LanDeviceTrustService service,
  ) => [
    ListTile(
      title: Text(service.localDisplayName),
      subtitle: Text(
        '${'lanDeviceId'.tr}: ${_shortId(service.localDeviceId)}',
      ),
      leading: const Icon(Icons.devices),
      trailing: const Icon(Icons.edit_outlined, size: 18),
      onTap: () => _editLocalDeviceName(context, service),
    ),
    ListTile(
      title: Text('lanTrustReady'.tr),
      subtitle: Text('lanTrustReadyHint'.tr),
      leading: const Icon(Icons.verified_user_outlined),
    ),
  ];

  static Widget _localTabSwitch() => Obx(
    () => EHAppleSwitchListTile(
      title: Text('lanLocalTabAsLan'.tr),
      subtitle: Text('lanLocalTabAsLanHint'.tr),
      value: advancedSetting.lanLocalTabAsLan.value,
      onChanged: advancedSetting.saveLanLocalTabAsLan,
    ),
  );

  static Widget _zeroStorageSwitch() => Obx(
    () => EHAppleSwitchListTile(
      title: Text('lanZeroStorage'.tr),
      subtitle: Text('lanZeroStorageHint'.tr),
      value: advancedSetting.lanZeroStorage.value,
      onChanged: advancedSetting.saveLanZeroStorage,
    ),
  );

  static Widget _activeBroadcastSwitch() => Obx(
    () => EHAppleSwitchListTile(
      title: Text('lanActiveBroadcast'.tr),
      subtitle: Text('lanActiveBroadcastHint'.tr),
      value: advancedSetting.lanActiveBroadcast.value,
      onChanged: advancedSetting.saveLanActiveBroadcast,
    ),
  );

  static Widget _preferredServerTile() => Obx(() {
    if (advancedSetting.lanServerMode.value) {
      return const SizedBox.shrink();
    }
    // Read here so that Obx rebuilds when the selection changes.
    final String preferred = advancedSetting.lanPreferredServerDeviceId.value;
    return GetBuilder<LanDeviceTrustService>(
      key: ValueKey(preferred),
      id: LanDeviceTrustService.devicesChangedId,
      builder:
          (service) => Builder(
            builder:
                (context) => ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text('lanPreferredServer'.tr),
                  subtitle: Text(_preferredServerLabel(service)),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _selectPreferredServer(context, service),
                ),
          ),
    );
  });

  static Widget _trafficTile() => GetBuilder<LanDeviceTrustService>(
    id: LanDeviceTrustService.trafficChangedId,
    builder:
        (service) => ListTile(
          leading: const Icon(Icons.swap_vert_circle_outlined),
          title: Text(
            '${'lanTrafficTotal'.tr}: ${byte2String(service.totalTransferredBytes.toDouble())}',
          ),
          subtitle: Text(
            '${'lanTrafficSent'.tr}: ${byte2String(service.sentBytes.toDouble())}  ·  '
            '${'lanTrafficReceived'.tr}: ${byte2String(service.receivedBytes.toDouble())}\n'
            '${'lanTrafficCurrentRunHint'.tr}',
          ),
        ),
  );

  static Widget _unifiedStateTile() => GetBuilder<LanUnifiedStateService>(
    id: LanUnifiedStateService.statusChangedId,
    builder: (sync) {
      LanUnifiedSyncStatus? login;
      LanUnifiedSyncStatus? history;
      LanUnifiedSyncStatus? settings;
      for (final LanUnifiedSyncStatus status in sync.statuses) {
        if (status.type == 'loginState' && login == null) {
          login = status;
        }
        if (status.type == 'applicationHistory' && history == null) {
          history = status;
        }
        if (status.type == 'applicationSettings' && settings == null) {
          settings = status;
        }
      }
      if (login == null && history == null && settings == null) {
        return ListTile(
          title: Text('lanUnifiedStateEmpty'.tr),
          subtitle: Text('lanUnifiedStateHint'.tr),
        );
      }
      return Builder(
        builder:
            (context) => Column(
              children: [
                _buildUnifiedStateRow(
                  context,
                  login,
                  'lanUnifiedStateLogin'.tr,
                  countIsRecords: false,
                ),
                _buildUnifiedStateRow(
                  context,
                  history,
                  'lanUnifiedStateHistory'.tr,
                  countIsRecords: true,
                ),
                _buildUnifiedStateRow(
                  context,
                  settings,
                  'lanUnifiedStateSettings'.tr,
                  countIsRecords: false,
                ),
              ],
            ),
      );
    },
  );

  static String _shortId(String value) {
    if (value.length <= 14) {
      return value;
    }
    return '${value.substring(0, 7)}…${value.substring(value.length - 6)}';
  }

  static Widget _buildUnifiedStateRow(
    BuildContext context,
    LanUnifiedSyncStatus? status,
    String label, {
    required bool countIsRecords,
  }) {
    if (status == null) {
      return ListTile(
        title: Text(label),
        subtitle: Text('lanUnifiedStateNotSynced'.tr),
      );
    }
    final String result = status.count > 0
        ? (countIsRecords
              ? '${status.count} ${'lanUnifiedStateRecords'.tr}'
              : 'lanUnifiedStateSynced'.tr)
        : 'lanUnifiedStateNotSynced'.tr;
    final String failure = status.failureReason == null
        ? ''
        : ' · ${'lanUnifiedStateFailed'.tr}: ${status.failureReason}';
    return ListTile(
      title: Text(label),
      trailing: Text(
        DateFormat('HH:mm').format(status.at.toLocal()),
        style: Theme.of(context).textTheme.bodySmall,
      ),
      subtitle: Text('$result$failure'),
    );
  }

  static String _preferredServerLabel(LanDeviceTrustService service) {
    final String id = advancedSetting.lanPreferredServerDeviceId.value;
    if (id.isEmpty) {
      return 'lanNoPreferredServer'.tr;
    }
    final TrustedLanDevice? device = service.deviceById(id);
    return device == null
        ? '${'lanUnknownDevice'.tr}: ${_shortId(id)}'
        : device.displayName;
  }

  static Future<void> _selectPreferredServer(
    BuildContext context,
    LanDeviceTrustService service,
  ) async {
    final String? selected = await showDialog<String>(
      context: context,
      builder:
          (dialogContext) => SimpleDialog(
            title: Text('lanPreferredServer'.tr),
            children: [
              SimpleDialogOption(
                onPressed: () => Navigator.of(dialogContext).pop(''),
                child: Text('lanNoPreferredServer'.tr),
              ),
              ...service.trustedDevices.map(
                (TrustedLanDevice device) => SimpleDialogOption(
                  onPressed:
                      () => Navigator.of(dialogContext).pop(device.deviceId),
                  child: Text(device.displayName),
                ),
              ),
            ],
          ),
    );
    if (selected != null) {
      await advancedSetting.saveLanPreferredServerDeviceId(selected);
    }
  }

  /// Lets the user rename this device (persisted via the trust service).
  static Future<void> _editLocalDeviceName(
    BuildContext context,
    LanDeviceTrustService service,
  ) async {
    final TextEditingController controller = TextEditingController(
      text: service.localDisplayName,
    );
    final String? name = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        if (ThemeConfig.isApple) {
          return EHGlassDialog(
            settings: UIConfig.glassDialogSettings(dialogContext),
            title: 'lanEditDeviceName'.tr,
            content: EHAppleTextField(
              controller: controller,
              autofocus: true,
              maxLength: 128,
              onSubmitted:
                  (_) => Navigator.of(dialogContext).pop(controller.text),
            ),
            actions: [
              GlassDialogAction(
                label: 'cancel'.tr,
                onPressed: () => Navigator.of(dialogContext).pop(),
              ),
              GlassDialogAction(
                label: 'OK'.tr,
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
              ),
            ],
          );
        }
        return AlertDialog(
            title: Text('lanEditDeviceName'.tr),
            content: EHAppleTextField(
              controller: controller,
              autofocus: true,
              maxLength: 128,
              decoration: const InputDecoration(isDense: true),
              onSubmitted:
                  (_) => Navigator.of(dialogContext).pop(controller.text),
            ),
            actions: [
              EHAppleTextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text('cancel'.tr),
              ),
              EHAppleTextButton(
                onPressed:
                    () => Navigator.of(dialogContext).pop(controller.text),
                child: Text('OK'.tr),
              ),
            ],
          );
      },
    );
    controller.dispose();
    if (name == null) {
      return;
    }
    final String? error = await service.setLocalDisplayName(name);
    if (error != null) {
      toast(error);
    }
  }
}

class _IncomingPairingTile extends StatelessWidget {
  final LanIncomingPairingRequest request;

  const _IncomingPairingTile({required this.request});

  @override
  Widget build(BuildContext context) {
    final LanDiscoveredPeer peer = request.peer;
    return ListTile(
      leading: const Icon(Icons.phonelink_ring),
      title: Text(
        peer.displayName.trim().isEmpty ? peer.deviceId : peer.displayName,
      ),
      subtitle: Text('lanIncomingPairingRequestHint'.tr),
      trailing: EHAppleFilledButton(
        onPressed: () => _review(context),
        child: Text('lanReviewDevice'.tr),
      ),
    );
  }

  Future<void> _review(BuildContext context) async {
    final LanTrustDecision? decision = await showLanTrustDialog(
      request.peer,
      request: request,
    );
    if (decision == null) {
      return;
    }
    if (!decision.trust) {
      lanDeviceTrustService.declineIncomingPairing(
        request.peer.deviceId,
        requestId: request.requestId,
      );
      return;
    }
    try {
      await lanDeviceTrustService.acceptIncomingPairing(
        deviceId: request.peer.deviceId,
        permissions: decision.permissions,
        autoConnect: decision.autoConnect,
        requestId: request.requestId,
        acceptInsecureLegacy: decision.acceptInsecureLegacy,
      );
      toast('lanTrustGranted'.tr);
    } on Object {
      toast('lanPairingFailed'.tr);
    }
  }
}

class _DiscoveredDeviceTile extends StatelessWidget {
  final LanDiscoveredPeer peer;

  const _DiscoveredDeviceTile({required this.peer});

  @override
  Widget build(BuildContext context) {
    final bool isPairing = lanDeviceTrustService.isPairingWith(peer.deviceId);
    return ListTile(
      leading: const Icon(Icons.devices_other),
      title: Text(
        peer.displayName.trim().isEmpty ? peer.deviceId : peer.displayName,
      ),
      subtitle: Text('${peer.host}:${peer.port}'),
      trailing: EHAppleFilledButton.tonal(
        onPressed: isPairing ? null : () => _chooseTrust(context),
        child: Text(isPairing ? 'lanPairingWaiting'.tr : 'lanReviewDevice'.tr),
      ),
    );
  }

  Future<void> _chooseTrust(BuildContext context) async {
    final LanTrustDecision? decision = await showLanTrustDialog(peer);
    if (decision == null) {
      return;
    }
    if (!decision.trust) {
      lanDeviceTrustService.ignoreDiscoveredDevice(peer.deviceId);
      return;
    }
    try {
      await lanDeviceTrustService.trustDiscoveredDevice(
        deviceId: peer.deviceId,
        permissions: decision.permissions,
        autoConnect: decision.autoConnect,
      );
      toast('lanTrustGranted'.tr);
    } on Object catch (error) {
      toast(lanPairingErrorKey(error).tr);
    }
  }
}

class _TrustedDeviceTile extends StatelessWidget {
  final TrustedLanDevice device;

  /// Phone rows use the status card's three status words.
  final bool phone;

  const _TrustedDeviceTile({
    super.key,
    required this.device,
    this.phone = false,
  });

  @override
  Widget build(BuildContext context) {
    return GetBuilder<LanDeviceTrustService>(
      id: lanDeviceTrustService.connectionId(device.deviceId),
      builder: (service) {
        final LanConnectionSnapshot connection = service.connectionFor(
          device.deviceId,
        );
        final String? errorMessage = connection.errorMessage;
        return ExpansionTile(
          leading: Icon(_statusIcon(connection.state)),
          title: Text(device.displayName),
          subtitle:
              phone
                  ? _phoneStatus(context, connection.state)
                  : Text(_statusLabel(connection.state)),
          childrenPadding: const EdgeInsets.only(left: 16, right: 8, bottom: 8),
          children: [
            if (errorMessage != null && errorMessage.isNotEmpty)
              ListTile(
                title: Text('lanConnectionDetails'.tr),
                subtitle: SelectableText(errorMessage),
              ),
            EHAppleSwitchListTile(
              title: Text('lanAutoConnect'.tr),
              subtitle: Text('lanAutoConnectHint'.tr),
              value: device.autoConnect,
              onChanged:
                  (value) => lanDeviceTrustService.setAutoConnect(
                    device.deviceId,
                    value,
                  ),
            ),
            ListTile(
              title: Text('lanFingerprint'.tr),
              subtitle: SelectableText(
                formatLanFingerprint(device.identityFingerprint),
              ),
            ),
            ListTile(
              title: Text('lanLastSeen'.tr),
              trailing: Text(
                DateFormat(
                  'yyyy-MM-dd HH:mm',
                ).format(device.lastSeenAt.toLocal()),
              ),
            ),
            ListTile(
              title: Text('lanPermissions'.tr),
              subtitle: Wrap(
                spacing: 6,
                runSpacing: 4,
                children:
                    device.permissions
                        .map(
                          (permission) => Chip(
                            visualDensity: VisualDensity.compact,
                            label: Text(_permissionLabel(permission)),
                          ),
                        )
                        .toList(),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(
                'lanPermissionRevokeHint'.tr,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            ...LanSharePermission.values.map((permission) {
              final bool aiDisabled = lanDeviceTrustService
                  .isAiFeatureDisabledForPeer(device.deviceId);
              final bool disabled = aiDisabled && permission.isAiFeature;
              return EHAppleSwitchListTile(
                title: Text(
                  'lanPermission_${permission.name}'.tr,
                  style:
                      disabled
                          ? TextStyle(color: Theme.of(context).disabledColor)
                          : null,
                ),
                subtitle:
                    disabled
                        ? Text(
                          'lanAiDisabledLiteHint'.tr,
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Theme.of(context).disabledColor,
                          ),
                        )
                        : null,
                value: disabled ? false : device.permissions.contains(permission),
                onChanged:
                    disabled
                        ? null
                        : (value) {
                          final Set<LanSharePermission> updated =
                              Set<LanSharePermission>.from(device.permissions);
                          if (value) {
                            updated.add(permission);
                          } else {
                            updated.remove(permission);
                          }
                          lanDeviceTrustService.setPermissions(
                            device.deviceId,
                            updated,
                          );
                        },
              );
            }),
            ListTile(
              title: Text(
                'lanRevokeTrust'.tr,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
              leading: Icon(
                Icons.link_off,
                color: Theme.of(context).colorScheme.error,
              ),
              onTap: () => _confirmRevoke(context),
            ),
          ],
        );
      },
    );
  }

  Future<void> _confirmRevoke(BuildContext context) async {
    final bool? confirmed = await showLanRevokeTrustConfirmationDialog(
      context,
      deviceName: device.displayName,
    );
    if (confirmed == true) {
      await lanDeviceTrustService.revokeTrust(device.deviceId);
    }
  }

  Widget _phoneStatus(BuildContext context, LanPeerConnectionState state) {
    final (String key, Color color) = switch (state) {
      LanPeerConnectionState.connected => ('lanStatusConnected', Colors.green),
      LanPeerConnectionState.connecting => (
        'lanStatusConnecting',
        Colors.orange,
      ),
      _ => ('lanStatusNotConnected', Theme.of(context).colorScheme.error),
    };
    return Row(
      children: [
        Icon(Icons.circle, size: 10, color: color),
        const SizedBox(width: 6),
        Flexible(child: Text(key.tr)),
      ],
    );
  }

  IconData _statusIcon(LanPeerConnectionState state) {
    switch (state) {
      case LanPeerConnectionState.connected:
        return Icons.link;
      case LanPeerConnectionState.connecting:
        return Icons.sync;
      case LanPeerConnectionState.discovered:
        return Icons.wifi;
      case LanPeerConnectionState.failed:
        return Icons.error_outline;
      case LanPeerConnectionState.identityMismatch:
        return Icons.gpp_bad_outlined;
      case LanPeerConnectionState.offline:
        return Icons.devices_other;
    }
  }

  String _statusLabel(LanPeerConnectionState state) =>
      'lanConnection_${state.name}'.tr;

  String _permissionLabel(LanSharePermission permission) =>
      'lanPermission_${permission.name}'.tr;
}
