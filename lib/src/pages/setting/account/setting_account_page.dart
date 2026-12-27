import 'dart:async';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart' show NumberFormat;
import 'package:jhentai/src/config/ui_config.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/routes/routes.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/schedule_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/setting/user_setting.dart';
import 'package:jhentai/src/utils/app_icons.dart';
import 'package:jhentai/src/utils/route_util.dart';
import 'package:jhentai/src/utils/snack_util.dart';
import 'package:jhentai/src/utils/toast_util.dart';
import 'package:jhentai/src/widget/eh_alert_dialog.dart';
import 'package:jhentai/src/widget/eh_app_bar.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:jhentai/src/widget/eh_apple_settings_list_view.dart';

class SettingAccountPage extends StatefulWidget {
  const SettingAccountPage({super.key});

  @override
  State<SettingAccountPage> createState() => _SettingAccountPageState();
}

class _SettingAccountPageState extends State<SettingAccountPage> {
  static final NumberFormat _numberFormat = NumberFormat.decimalPattern();

  final Set<String> _busyAccountIds = <String>{};
  final Set<String> _exchangingAccountIds = <String>{};
  bool _refreshingAll = false;

  Future<void> _refreshSlot(AccountPoolSlot slot) async {
    if (_busyAccountIds.contains(slot.id)) {
      return;
    }
    setState(() => _busyAccountIds.add(slot.id));
    try {
      await accountPoolService.claimDailyBonus(slot.id, force: true);
      toast('accountPoolRefreshed'.tr);
    } on AccountPoolException catch (e) {
      snack('operationFailed'.tr, e.message);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    } finally {
      if (mounted) {
        setState(() => _busyAccountIds.remove(slot.id));
      }
    }
  }

  Future<void> _refreshAllSlots() async {
    if (_refreshingAll) {
      return;
    }
    setState(() => _refreshingAll = true);
    try {
      await accountPoolService.claimDailyBonusAll(force: true);
      toast('accountPoolRefreshed'.tr);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    } finally {
      if (mounted) {
        setState(() => _refreshingAll = false);
      }
    }
  }

  Future<void> _toggleSlotEnabled(AccountPoolSlot slot, bool enabled) async {
    try {
      await accountPoolService.setAccountEnabled(slot.id, enabled);
    } on AccountPoolException catch (e) {
      snack('operationFailed'.tr, e.message);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    }
  }

  Future<void> _toggleAutoExchange(AccountPoolSlot slot, bool enabled) async {
    try {
      await accountPoolService.setAutoExchangeCreditsToGp(slot.id, enabled);
    } on AccountPoolException catch (e) {
      snack('operationFailed'.tr, e.message);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    }
  }

  Future<void> _exchangeCreditsToGp(AccountPoolSlot slot) async {
    if (_exchangingAccountIds.contains(slot.id)) {
      return;
    }
    setState(() => _exchangingAccountIds.add(slot.id));
    try {
      final GpExchangeResult result = await accountPoolService
          .exchangeCreditsToGp(slot.id, force: true);
      if (result.exchanged) {
        toast(
          'accountPoolExchangeGpSuccess'.trParams(<String, String>{
            'kgp': '${result.boughtKgp}',
          }),
        );
      } else {
        toast(result.message ?? 'accountPoolExchangeGpNoOp'.tr);
      }
    } on AccountPoolException catch (e) {
      snack('operationFailed'.tr, e.message);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    } finally {
      if (mounted) {
        setState(() => _exchangingAccountIds.remove(slot.id));
      }
    }
  }

  Future<void> _deleteSlot(AccountPoolSlot slot) async {
    final bool? confirmed = await Get.dialog(
      EHDialog(
        title: 'accountPoolDeleteConfirmTitle'.tr,
        content: 'accountPoolDeleteConfirmHint'.trParams(<String, String>{
          'account': slot.displayLabel,
        }),
      ),
    );
    if (confirmed != true) {
      return;
    }
    try {
      await accountPoolService.removeAccount(slot.id);
      toast('accountPoolDeleted'.tr);
    } on AccountPoolException catch (e) {
      snack('operationFailed'.tr, e.message);
    } catch (e) {
      snack('operationFailed'.tr, e.toString());
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: EHAppBar(centerTitle: true, title: Text('accountSetting'.tr)),
      body: ListenableBuilder(
        listenable: accountPoolService,
        builder: (BuildContext context, _) {
          return Obx(() {
            final List<AccountPoolSlot> slots = accountPoolService.slots;
            final int totalCount = accountPoolService.totalCount;
            final bool isFull =
                totalCount >= AccountPoolService.maxTotalAccounts;

            return EHAppleSettingsListView(
              padding: const EdgeInsets.only(top: 12),
              showMaterialSections: true,
              groups: [
                EHAppleSettingsGroup(
                  title: 'account'.tr,
                  children: [
                    if (!userSetting.hasLoggedIn()) _buildLogin(),
                    if (userSetting.hasLoggedIn()) ...[
                      _buildLogout(context),
                      _buildCookiePage(),
                    ],
                  ],
                ),
                if (userSetting.hasLoggedIn())
                  EHAppleSettingsGroup(
                    title: 'settingSecPoints'.tr,
                    children: [_buildDailyClaim()],
                  ),
                EHAppleSettingsGroup(
                  title:
                      '${'accountPool'.tr} ($totalCount/${AccountPoolService.maxTotalAccounts})',
                  children: [
                    _buildPoolHeaderRow(context, slots.isNotEmpty),
                    if (slots.isEmpty)
                      ListTile(
                        dense: true,
                        title: Text(
                          'accountPoolEmptyHint'.tr,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(
                                color:
                                    Theme.of(
                                      context,
                                    ).colorScheme.onSurfaceVariant,
                              ),
                        ),
                      )
                    else
                      for (final AccountPoolSlot slot in slots)
                        _buildPoolSlotTile(context, slot),
                    _buildAddAccountTile(context, isFull),
                  ],
                ),
              ],
            );
          });
        },
      ),
    );
  }

  Widget _buildLogin() {
    return ListTile(
      title: Text('login'.tr),
      trailing: EHAppleIconButton(
        onPressed: () => toRoute(Routes.login),
        icon: Icon(AppIcons.chevronRight),
      ),
      onTap: () => toRoute(Routes.login),
    );
  }

  Widget _buildLogout(BuildContext context) {
    return ListTile(
      title: Text(
        '${'youHaveLoggedInAs'.tr}${userSetting.nickName.value ?? userSetting.userName.value!}',
      ),
      onTap: () async {
        final bool? result = await Get.dialog(
          EHDialog(title: '${'logout'.tr} ?'),
        );
        if (result == true) {
          await ehRequest.requestLogout();
        }
      },
      trailing: EHAppleIconButton(
        icon: const Icon(Icons.logout),
        color: UIConfig.alertColor(context),
        onPressed: () async {
          final bool? result = await Get.dialog(
            EHDialog(title: '${'logout'.tr} ?'),
          );
          if (result == true) {
            await ehRequest.requestLogout();
          }
        },
      ),
    );
  }

  Widget _buildDailyClaim() {
    final String? reward = preferenceSetting.lastDawnReward.value;
    return EHAppleSwitchListTile(
      title: Text('showDawnInfo'.tr),
      subtitle: Text(reward ?? 'dailyClaimHint'.tr),
      value: preferenceSetting.showDawnInfo.value,
      onChanged: (bool value) async {
        await preferenceSetting.saveShowDawnInfo(value);
        if (value) {
          await scheduleService.checkEHEvent();
        }
      },
    );
  }

  Widget _buildCookiePage() {
    return ListTile(
      title: Text('showCookie'.tr),
      trailing: Icon(AppIcons.chevronRight),
      onTap: () => toRoute(Routes.cookie),
    );
  }

  Widget _buildPoolHeaderRow(BuildContext context, bool hasAccounts) {
    final ThemeData theme = Theme.of(context);
    return ListTile(
      dense: true,
      title: Text(
        'accountPoolDesc'.tr,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
      trailing:
          hasAccounts
              ? EHAppleTextButton(
                onPressed:
                    _refreshingAll ? null : () => unawaited(_refreshAllSlots()),
                child:
                    _refreshingAll
                        ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : Text('accountPoolRefreshAll'.tr),
              )
              : null,
    );
  }

  Widget _buildPoolSlotTile(BuildContext context, AccountPoolSlot slot) {
    final ThemeData theme = Theme.of(context);
    final bool busy = _busyAccountIds.contains(slot.id);
    final bool exchanging = _exchangingAccountIds.contains(slot.id);
    final String titleName =
        (slot.userName != null && slot.userName!.trim().isNotEmpty)
            ? slot.userName!.trim()
            : (slot.isPrimary
                ? 'accountPoolPrimaryBadge'.tr
                : 'UID ${slot.ipbMemberId ?? slot.slotNumber}');

    final String creditsText =
        slot.credits == null ? '—' : _numberFormat.format(slot.credits);
    final String gpText =
        slot.gp == null ? '—' : _numberFormat.format(slot.gp);
    final String? limitText =
        (slot.imageLimitUsed != null && slot.imageLimitMax != null)
            ? '${_numberFormat.format(slot.imageLimitUsed)} / ${_numberFormat.format(slot.imageLimitMax)}'
            : null;

    final String routeText = _formatBoundRoute(slot);
    final (String statusLabel, Color statusColor) = _statusPresentation(
      context,
      slot,
    );
    final String todayUtc = AccountPoolParsers.utcDayString(DateTime.now());
    final bool claimedToday = slot.lastClaimUtcDay == todayUtc;

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _Badge(
                label: '#${slot.slotNumber}',
                backgroundColor:
                    slot.isPrimary
                        ? theme.colorScheme.primaryContainer
                        : theme.colorScheme.secondaryContainer,
                foregroundColor:
                    slot.isPrimary
                        ? theme.colorScheme.onPrimaryContainer
                        : theme.colorScheme.onSecondaryContainer,
                bold: true,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  titleName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.titleSmall,
                ),
              ),
              if (slot.isPrimary) ...[
                const SizedBox(width: 6),
                _Badge(
                  label: 'accountPoolPrimaryBadge'.tr,
                  backgroundColor: theme.colorScheme.primary.withValues(
                    alpha: 0.14,
                  ),
                  foregroundColor: theme.colorScheme.primary,
                ),
              ],
              const SizedBox(width: 6),
              _Badge(
                label: slot.hasIgneous ? 'EX' : 'EH',
                backgroundColor:
                    slot.hasIgneous
                        ? Colors.deepPurple.withValues(alpha: 0.14)
                        : theme.colorScheme.surfaceContainerHighest,
                foregroundColor:
                    slot.hasIgneous
                        ? Colors.deepPurple
                        : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              _Badge(
                label: statusLabel,
                backgroundColor: statusColor.withValues(alpha: 0.14),
                foregroundColor: statusColor,
              ),
            ],
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 12,
            runSpacing: 4,
            children: [
              if (slot.ipbMemberId != null)
                Text(
                  'UID: ${slot.ipbMemberId}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              Text(
                '${'accountPoolCredits'.tr}: $creditsText · GP: $gpText',
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurface,
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                ),
              ),
              if (limitText != null)
                Text(
                  '${'accountPoolImageLimit'.tr}: $limitText',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontFeatures: const <FontFeature>[
                      FontFeature.tabularFigures(),
                    ],
                  ),
                ),
              if (claimedToday)
                Text(
                  'accountPoolClaimedToday'.tr,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: Colors.green.shade700,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Icon(
                Icons.route_outlined,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  routeText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              EHAppleIconButton(
                icon:
                    busy
                        ? const SizedBox.square(
                          dimension: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : const Icon(Icons.refresh, size: 18),
                tooltip: 'accountPoolRefreshAndClaim'.tr,
                onPressed: busy ? null : () => unawaited(_refreshSlot(slot)),
              ),
              if (!slot.isPrimary)
                EHAppleIconButton(
                  icon: const Icon(Icons.delete_outline, size: 18),
                  color: UIConfig.alertColor(context),
                  tooltip: 'delete'.tr,
                  onPressed: () => unawaited(_deleteSlot(slot)),
                ),
              Switch.adaptive(
                value: slot.enabled,
                onChanged: (bool value) =>
                    unawaited(_toggleSlotEnabled(slot, value)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              Expanded(
                child: Text(
                  'accountPoolAutoExchangeGp'.tr,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
              EHAppleTextButton(
                onPressed:
                    exchanging
                        ? null
                        : () => unawaited(_exchangeCreditsToGp(slot)),
                child:
                    exchanging
                        ? const SizedBox.square(
                          dimension: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                        : Text('accountPoolExchangeGpNow'.tr),
              ),
              const SizedBox(width: 4),
              Switch.adaptive(
                value: slot.autoExchangeCreditsToGp,
                onChanged: (bool value) =>
                    unawaited(_toggleAutoExchange(slot, value)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildAddAccountTile(BuildContext context, bool isFull) {
    final ThemeData theme = Theme.of(context);
    return ListTile(
      enabled: !isFull,
      leading: Icon(
        Icons.person_add_alt_1_outlined,
        color: isFull ? theme.disabledColor : theme.colorScheme.primary,
      ),
      title: Text(
        'accountPoolAddByWebView'.tr,
        style: TextStyle(
          color: isFull ? theme.disabledColor : theme.colorScheme.primary,
        ),
      ),
      subtitle:
          isFull
              ? Text(
                'accountPoolFullHint'.tr,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.error,
                ),
              )
              : null,
      trailing:
          isFull ? null : Icon(AppIcons.chevronRight),
      onTap: isFull ? null : () => toRoute(Routes.accountPoolWebviewLogin),
    );
  }

  String _formatBoundRoute(AccountPoolSlot slot) {
    final String? name = slot.boundNodeName ?? slot.boundRouteId;
    if (name == null || name.isEmpty) {
      return 'accountPoolUnboundRoute'.tr;
    }
    if (slot.boundExitIp != null && slot.boundExitIp!.isNotEmpty) {
      return '$name (${slot.boundExitIp})';
    }
    return name;
  }

  (String, Color) _statusPresentation(
    BuildContext context,
    AccountPoolSlot slot,
  ) {
    final ThemeData theme = Theme.of(context);
    switch (slot.status) {
      case AccountPoolStatus.active:
        return ('accountPoolStatus_active'.tr, Colors.green.shade700);
      case AccountPoolStatus.disabled:
        return (
          'accountPoolStatus_disabled'.tr,
          theme.colorScheme.onSurfaceVariant,
        );
      case AccountPoolStatus.cooldown:
        final int? untilMs = slot.cooldownUntilMs;
        if (untilMs != null) {
          final int remainMin =
              ((untilMs - DateTime.now().millisecondsSinceEpoch) / 60000)
                  .ceil();
          if (remainMin > 0) {
            return (
              '${'accountPoolStatus_cooldown'.tr} (${remainMin}m)',
              Colors.orange.shade800,
            );
          }
        }
        return ('accountPoolStatus_cooldown'.tr, Colors.orange.shade800);
      case AccountPoolStatus.banned:
        return ('accountPoolStatus_banned'.tr, theme.colorScheme.error);
      case AccountPoolStatus.authExpired:
        return ('accountPoolStatus_authExpired'.tr, theme.colorScheme.error);
      case AccountPoolStatus.noRoute:
        return ('accountPoolStatus_noRoute'.tr, Colors.amber.shade800);
    }
  }
}

class _Badge extends StatelessWidget {
  const _Badge({
    required this.label,
    required this.backgroundColor,
    required this.foregroundColor,
    this.bold = false,
  });

  final String label;
  final Color backgroundColor;
  final Color foregroundColor;
  final bool bold;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: backgroundColor,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: foregroundColor,
          fontWeight: bold ? FontWeight.w700 : FontWeight.w600,
        ),
      ),
    );
  }
}
