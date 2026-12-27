import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:jhentai/src/config/theme_config.dart';
import 'package:jhentai/src/network/network_route.dart';
import 'package:jhentai/src/service/account_pool/account_pool_service.dart';
import 'package:jhentai/src/service/image_route_service.dart';
import 'package:jhentai/src/service/proxy_core/mihomo_core.dart' show ProxyNode;
import 'package:jhentai/src/service/proxy_core/proxy_exit_checker.dart';
import 'package:jhentai/src/service/proxy_core/proxy_subscription_service.dart';
import 'package:jhentai/src/setting/network_setting.dart';
import 'package:jhentai/src/utils/byte_util.dart';
import 'package:jhentai/src/widget/eh_apple_button.dart';
import 'package:jhentai/src/widget/eh_apple_controls.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';

/// Everything about parallel routes in one block: how many to use, this
/// device's own routes and the nodes of a proxy subscription.
class ImageRoutesCard extends StatefulWidget {
  const ImageRoutesCard({super.key});

  @override
  State<ImageRoutesCard> createState() => _ImageRoutesCardState();
}

class _ImageRoutesCardState extends State<ImageRoutesCard> {
  static const int _collapsedRows = 8;

  final ProxySubscriptionService service = proxySubscriptionService;
  final TextEditingController urlController = TextEditingController();
  String? _syncedUrl;
  bool showProxy = false;
  bool showAll = false;

  @override
  void initState() {
    super.initState();
    if (ProxySubscriptionService.isSupported) {
      unawaited(service.load());
    }
  }

  @override
  void dispose() {
    urlController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Widget content = ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        service,
        imageRouteService,
        accountPoolService,
      ]),
      builder:
          (BuildContext context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildConcurrency(context),
              const Divider(height: 1),
              if (ProxySubscriptionService.isSupported)
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                  child: _Segments(
                    labels: <String>['routesLocal'.tr, 'routesProxy'.tr],
                    selected: showProxy ? 1 : 0,
                    onSelected:
                        (int index) => setState(() => showProxy = index == 1),
                  ),
                ),
              if (showProxy) ..._buildProxy(context) else ..._buildLocal(),
            ],
          ),
    );
    return ThemeConfig.isApple
        // The settings group already draws the card.
        ? content
        : Card.outlined(
          margin: const EdgeInsets.symmetric(horizontal: 16),
          clipBehavior: Clip.antiAlias,
          child: content,
        );
  }

  Widget _buildConcurrency(BuildContext context) {
    final int count = networkSetting.routeConcurrency.value.clamp(
      1,
      NetworkSetting.maxRouteConcurrency,
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'routesConcurrency'.tr,
            style: Theme.of(context).textTheme.titleMedium,
          ),
          const SizedBox(height: 2),
          _Note(
            count == 1
                ? 'routesOff'.tr
                : 'routesOn'.trParams(<String, String>{'count': '$count'}),
          ),
          const SizedBox(height: 12),
          _Segments(
            labels: <String>[
              for (int i = 1; i <= NetworkSetting.maxRouteConcurrency; i++)
                '$i',
            ],
            selected: count - 1,
            onSelected:
                (int index) => unawaited(service.setConcurrency(index + 1)),
          ),
        ],
      ),
    );
  }

  List<Widget> _buildLocal() {
    final List<NetworkRoute> routes = imageRouteService.localRoutes;
    return <Widget>[
      for (final NetworkRoute route in routes)
        _RouteRow(
          icon:
              imageRouteService.isDirect(route)
                  ? Icons.trending_flat
                  : Icons.shield_outlined,
          name:
              imageRouteService.isDirect(route)
                  ? 'imageRouteDirect'.tr
                  : networkSetting.proxyType.value == JProxyType.system ||
                      networkSetting.proxyType.value == JProxyType.direct
                  ? 'routeSystemProxy'.tr
                  : '${networkSetting.proxyType.value.name}Proxy'.tr,
          result: imageRouteService.results[route],
          pending:
              imageRouteService.isMeasuring &&
              imageRouteService.results[route] == null,
          active: imageRouteService.isActive(route),
          assignedAccount: accountPoolService.assignedAccountLabelForRouteId(
            route.id,
          ),
        ),
      _buildFooter(
        testing: imageRouteService.isMeasuring,
        testedAt: imageRouteService.testedAt,
        onTest: imageRouteService.measure,
      ),
      if (routes.length > 1)
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: _Note('routesDirectNote'.tr),
        ),
    ];
  }

  List<Widget> _buildProxy(BuildContext context) {
    final String? remoteUrl = service.subscriptionUrl;
    if (remoteUrl != _syncedUrl) {
      _syncedUrl = remoteUrl;
      urlController.text = remoteUrl ?? '';
    }
    final List<(ProxyNode, ProxyNodeResult?)> rows = service.rows;
    // Never hide a node that is in use.
    final int collapsed = max(_collapsedRows, service.activeLanes);
    return <Widget>[
      _buildImport(),
      if (service.isBusy) _buildProgress(),
      if (!service.isBusy && service.error != null)
        ListTile(
          dense: true,
          leading: Icon(
            Icons.error_outline,
            color: Theme.of(context).colorScheme.error,
          ),
          title: Text('proxySubError_${service.error!.name}'.tr),
        ),
      for (final (ProxyNode node, ProxyNodeResult? result)
          in rows.take(showAll ? rows.length : collapsed))
        _RouteRow(
          icon: Icons.public,
          name: node.name,
          result: result,
          pending: service.isBusy && result == null,
          active: result != null && service.isActive(result),
          sameExit: result != null && service.isSameExit(result),
          assignedAccount: accountPoolService.assignedAccountLabelForNodeName(
            node.name,
          ),
        ),
      if (rows.length > collapsed)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: EHAppleTextButton(
              onPressed: () => setState(() => showAll = !showAll),
              child: Text(
                showAll
                    ? 'proxyShowLess'.tr
                    : '${'proxyShowAll'.tr} (${rows.length})',
              ),
            ),
          ),
        ),
      if (service.hasSubscription && !service.isBusy)
        _buildFooter(
          source: service.host,
          testing: service.isRetesting,
          testedAt: service.testedAt,
          onTest: service.check,
          onDelete: service.remove,
        ),
    ];
  }

  Widget _buildImport() {
    final bool hasSub = service.hasSubscription;
    void submit() => unawaited(service.importAndCheck(urlController.text));
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: EHAppleTextField(
                  controller: urlController,
                  enabled: !service.isBusy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    isDense: true,
                    border: const OutlineInputBorder(),
                    hintText: 'proxySubscriptionUrl'.tr,
                  ),
                  onSubmitted: (_) => submit(),
                ),
              ),
              const SizedBox(width: 12),
              EHAppleFilledButton(
                onPressed: service.isBusy ? null : submit,
                child: Text(hasSub ? 'reload'.tr : 'proxySubscriptionImport'.tr),
              ),
            ],
          ),
          if (!hasSub) ...[
            const SizedBox(height: 10),
            _Note('proxyEntryCost'.tr),
          ],
        ],
      ),
    );
  }

  Widget _buildProgress() {
    final (double? value, String detail) = switch (service.phase) {
      ProxySubscriptionPhase.downloadingCore => (
        service.coreProgress,
        '${(service.coreProgress * 100).toStringAsFixed(0)}%',
      ),
      ProxySubscriptionPhase.checking when service.nodeCount > 0 => (
        service.checkedCount / service.nodeCount,
        '${service.checkedCount}/${service.nodeCount}',
      ),
      _ => (null, ''),
    };
    return ListTile(
      title: Text('${'proxySubPhase_${service.phase.name}'.tr} $detail'.trim()),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: LinearProgressIndicator(
          value: value,
          borderRadius: BorderRadius.circular(2),
        ),
      ),
      trailing: EHAppleTextButton(
        onPressed: service.cancel,
        child: Text('cancel'.tr),
      ),
    );
  }

  Widget _buildFooter({
    String? source,
    required bool testing,
    required DateTime? testedAt,
    required Future<void> Function() onTest,
    Future<void> Function()? onDelete,
  }) {
    final String tested =
        testing
            ? 'imageRouteTesting'.tr
            : testedAt == null
            ? 'proxyNeverTested'.tr
            : 'proxyTestedAt'.trParams(<String, String>{
              'time': DateFormat('MM-dd HH:mm').format(testedAt),
            });
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
      child: Row(
        children: [
          Expanded(child: _Note(source == null ? tested : '$source · $tested')),
          EHAppleTextButton(
            onPressed: testing ? null : () => unawaited(onTest()),
            child: Text('routesTest'.tr),
          ),
          if (onDelete != null)
            EHAppleIconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: 'delete'.tr,
              onPressed: () => unawaited(onDelete()),
            ),
        ],
      ),
    );
  }
}

/// Name on the left, latency and speed in columns on the right.
class _RouteRow extends StatelessWidget {
  const _RouteRow({
    required this.icon,
    required this.name,
    required this.result,
    required this.pending,
    required this.active,
    this.sameExit = false,
    this.assignedAccount,
  });

  final IconData icon;
  final String name;
  final ProxyNodeResult? result;
  final bool pending;
  final bool active;
  final bool sameExit;
  final String? assignedAccount;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    final ProxyNodeResult? result = this.result;
    final bool failed = result != null && !result.reachesSite;
    final String? note =
        active
            ? (assignedAccount != null && assignedAccount!.isNotEmpty
                ? '${'imageRouteInUse'.tr} · $assignedAccount'
                : 'imageRouteInUse'.tr)
            : assignedAccount != null && assignedAccount!.isNotEmpty
            ? assignedAccount
            : failed
            ? 'proxySubStatus_${result.status.name}'.tr
            : sameExit
            ? 'routesSameExit'.tr
            : null;
    final TextStyle? number = theme.textTheme.bodyMedium?.copyWith(
      color: failed ? theme.disabledColor : null,
      fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
    );
    return ListTile(
      leading: Icon(icon, color: active ? theme.colorScheme.primary : null),
      title: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle:
          note == null
              ? null
              : Text(
                note,
                style:
                    active
                        ? TextStyle(color: theme.colorScheme.primary)
                        : null,
              ),
      trailing:
          pending
              ? const SizedBox.square(
                dimension: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 64,
                    child: Text(
                      result?.latency == null
                          ? '—'
                          : '${result!.latency!.inMilliseconds} ms',
                      textAlign: TextAlign.end,
                      style: number,
                    ),
                  ),
                  SizedBox(
                    width: 92,
                    child: Text(
                      result?.bytesPerSecond == null
                          ? '—'
                          : '${byte2String(result!.bytesPerSecond!)}/s',
                      textAlign: TextAlign.end,
                      style: number,
                    ),
                  ),
                ],
              ),
    );
  }
}

class _Segments extends StatelessWidget {
  const _Segments({
    required this.labels,
    required this.selected,
    required this.onSelected,
  });

  final List<String> labels;
  final int selected;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    if (ThemeConfig.isApple) {
      final List<GlassSegment> segments = [
        for (final String label in labels) GlassSegment(label: label),
      ];
      if (segments.length > 6) {
        return GlassSegmentedControl.scrollable(
          selectedIndex: selected,
          segments: segments,
          onSegmentSelected: onSelected,
        );
      }
      return GlassSegmentedControl(
        selectedIndex: selected,
        segments: segments,
        onSegmentSelected: onSelected,
      );
    }
    return SegmentedButton<int>(
      showSelectedIcon: false,
      segments: [
        for (final (int index, String label) in labels.indexed)
          ButtonSegment<int>(value: index, label: Text(label)),
      ],
      selected: <int>{selected},
      onSelectionChanged: (Set<int> value) => onSelected(value.first),
    );
  }
}

class _Note extends StatelessWidget {
  const _Note(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final ThemeData theme = Theme.of(context);
    return Text(
      text,
      style: theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.onSurfaceVariant,
      ),
    );
  }
}
