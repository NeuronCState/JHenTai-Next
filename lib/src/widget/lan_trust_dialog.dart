import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/config/edition_config.dart';
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_device_trust_service.dart'
    show LanIncomingPairingRequest, LanOutgoingPairingConfirmation;
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_glass_dialog.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Result of a LAN trust decision.
class LanTrustDecision {
  final bool trust;
  final Set<LanSharePermission> permissions;
  final bool autoConnect;

  /// The user accepted the legacy plaintext pairing warning.
  final bool acceptInsecureLegacy;

  const LanTrustDecision({
    required this.trust,
    this.permissions = const {},
    this.autoConnect = true,
    this.acceptInsecureLegacy = false,
  });
}

/// Shows the trust/pair dialog for a discovered LAN peer on the global GetX
/// navigator, so a newly broadcast device can be reviewed from anywhere in the
/// app (not just the LAN sharing page). Returns null when dismissed.
Future<LanTrustDecision?> showLanTrustDialog(
  LanDiscoveredPeer peer, {
  LanIncomingPairingRequest? request,
}) async {
  try {
    // Get.context resolves the navigator; it can throw before the widgets
    // binding is ready (e.g. during early startup or in headless tests).
    final BuildContext? context = Get.context;
    if (context == null) {
      return null;
    }
    return await Get.dialog<LanTrustDecision>(
      LanTrustDialog(peer: peer, request: request),
      barrierDismissible: true,
    );
  } on Object {
    return null;
  }
}

/// Review-a-peer dialog: grants the selected capabilities and starts pairing,
/// or declines the device.
class LanTrustDialog extends StatefulWidget {
  final LanDiscoveredPeer peer;

  /// Set when reviewing the peer's pairing request.
  final LanIncomingPairingRequest? request;

  const LanTrustDialog({super.key, required this.peer, this.request});

  @override
  State<LanTrustDialog> createState() => _LanTrustDialogState();
}

class _LanTrustDialogState extends State<LanTrustDialog> {
  final Set<LanSharePermission> _permissions = {
    LanSharePermission.downloads,
    LanSharePermission.imageCache,
    LanSharePermission.translationResults,
    LanSharePermission.applicationHistory,
    LanSharePermission.superResolutionCompute,
    LanSharePermission.syncAccountPool,
  };
  bool _autoConnect = true;
  bool _acceptLegacy = false;

  bool get _aiDisabled => isLiteEdition || widget.peer.isLiteEdition;

  @override
  void initState() {
    super.initState();
    if (_aiDisabled) {
      _permissions.removeWhere((permission) => permission.isAiFeature);
    }
  }

  @override
  Widget build(BuildContext context) {
    final String? code = widget.request?.verificationCode;
    final bool legacy = widget.request?.legacy ?? false;
    final String title = 'lanTrustDeviceQuestion'.trParams({
      'name': widget.peer.displayName,
    });
    final bool canTrust =
        _permissions.isNotEmpty && !(legacy && !_acceptLegacy);
    void decline() =>
        Navigator.pop(context, const LanTrustDecision(trust: false));
    void trust() => Navigator.pop(
      context,
      LanTrustDecision(
        trust: true,
        permissions: Set.unmodifiable(_permissions),
        autoConnect: _autoConnect,
        acceptInsecureLegacy: legacy && _acceptLegacy,
      ),
    );
    final Widget body = SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('lanTrustDeviceWarning'.tr),
            const SizedBox(height: 12),
            if (code != null) LanVerificationCode(code: code),
            if (legacy)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(
                  'lanLegacyPairingWarning'.tr,
                  style: TextStyle(
                    color: Theme.of(context).colorScheme.error,
                  ),
                ),
                value: _acceptLegacy,
                onChanged:
                    (value) => setState(() => _acceptLegacy = value == true),
              ),
            SelectableText(
              formatLanFingerprint(widget.peer.identityFingerprint),
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 12),
            ...LanSharePermission.values.map((permission) {
              final bool disabled = _aiDisabled && permission.isAiFeature;
              return CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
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
                value: disabled ? false : _permissions.contains(permission),
                onChanged:
                    disabled
                        ? null
                        : (selected) {
                          setState(() {
                            if (selected == true) {
                              _permissions.add(permission);
                            } else {
                              _permissions.remove(permission);
                            }
                          });
                        },
              );
            }),
            EHAppleSwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text('lanAutoConnect'.tr),
              value: _autoConnect,
              onChanged: (value) {
                if (ThemeConfig.isApple) {
                  HapticFeedback.mediumImpact();
                }
                setState(() => _autoConnect = value);
              },
            ),
          ],
        ),
      );
    if (ThemeConfig.isApple) {
      return EHGlassDialog(
        settings: UIConfig.glassDialogSettings(context),
        maxWidth: 340,
        title: title,
        content: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * 0.5,
          ),
          child: Material(type: MaterialType.transparency, child: body),
        ),
        actions: [
          GlassDialogAction(label: 'lanDoNotTrust'.tr, onPressed: decline),
          // Glass actions have no disabled state, so it is only offered once
          // trusting is allowed.
          if (canTrust)
            GlassDialogAction(label: 'lanTrustAndPair'.tr, onPressed: trust),
        ],
      );
    }
    return AlertDialog(
      title: Text(title),
      content: body,
      actions: [
        EHAppleTextButton(
          onPressed: decline,
          child: Text('lanDoNotTrust'.tr),
        ),
        EHAppleFilledButton(
          onPressed: canTrust ? trust : null,
          child: Text('lanTrustAndPair'.tr),
        ),
      ],
    );
  }
}

/// The 6-digit code both devices show while pairing.
class LanVerificationCode extends StatelessWidget {
  final String code;

  const LanVerificationCode({super.key, required this.code});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('lanPairingCodeHint'.tr),
        const SizedBox(height: 8),
        Text(
          '${code.substring(0, 3)} ${code.substring(3)}',
          key: const Key('lanPairingCode'),
          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
            fontFeatures: const [FontFeature.tabularFigures()],
            letterSpacing: 2,
          ),
        ),
        const SizedBox(height: 12),
      ],
    );
  }
}

/// Asks the initiating user to compare the code, or to accept the legacy
/// warning, before the access token is sent. Null when no dialog was answered.
Future<bool?> showLanPairingCodeDialog(
  LanOutgoingPairingConfirmation confirmation,
) async {
  try {
    final BuildContext? context = Get.context;
    if (context == null) {
      return null;
    }
    final String? code = confirmation.verificationCode;
    return await Get.dialog<bool>(
      Builder(
        builder: (BuildContext context) {
          final Widget body = SingleChildScrollView(
            child:
                code != null
                    ? LanVerificationCode(code: code)
                    : Text(
                      'lanLegacyPairingWarning'.tr,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
          );
          final String confirmLabel =
              code != null
                  ? 'lanPairingCodeMatches'.tr
                  : 'lanLegacyPairingContinue'.tr;
          if (ThemeConfig.isApple) {
            return EHGlassDialog(
              settings: UIConfig.glassDialogSettings(context),
              title: confirmation.peer.displayName,
              content: body,
              actions: [
                GlassDialogAction(
                  label: 'cancel'.tr,
                  onPressed: () => Navigator.pop(context, false),
                ),
                GlassDialogAction(
                  label: confirmLabel,
                  onPressed: () => Navigator.pop(context, true),
                ),
              ],
            );
          }
          return AlertDialog(
              title: Text(confirmation.peer.displayName),
              content: body,
              actions: [
                EHAppleTextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text('cancel'.tr),
                ),
                EHAppleFilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(confirmLabel),
                ),
              ],
            );
        },
      ),
      barrierDismissible: false,
    );
  } on Object {
    return null;
  }
}

/// Formats an identity fingerprint in readable 8-char groups.
String formatLanFingerprint(String fingerprint) {
  final List<String> chunks = [];
  for (int index = 0; index < fingerprint.length; index += 8) {
    chunks.add(fingerprint.substring(index, index + 8));
  }
  return chunks.join(' ');
}
