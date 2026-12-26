part of 'setting_lan_sharing_page.dart';

/// Phone layout: one status card first, everything rarely needed collapsed.
class _LanSharingPhoneView extends StatefulWidget {
  const _LanSharingPhoneView();

  @override
  State<_LanSharingPhoneView> createState() => _LanSharingPhoneViewState();
}

class _LanSharingPhoneViewState extends State<_LanSharingPhoneView> {
  final ScrollController _scrollController = ScrollController();

  /// Restarts the nearby-search hint timer after a re-pair.
  int _searchGeneration = 0;

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GetBuilder<LanDeviceTrustService>(
      id: LanDeviceTrustService.incomingPairingsChangedId,
      builder:
          (_) => GetBuilder<LanDeviceTrustService>(
            id: LanDeviceTrustService.devicesChangedId,
            builder: (service) => _buildList(context, service),
          ),
    );
  }

  Widget _buildList(BuildContext context, LanDeviceTrustService service) {
    final List<TrustedLanDevice> devices = service.trustedDevices;
    return EHAppleSettingsListView(
      controller: _scrollController,
      groups: [
        EHAppleSettingsGroup(
          children: [
            GetBuilder<LanDeviceTrustService>(
              id: LanDeviceTrustService.connectionsChangedId,
              builder:
                  (_) => Obx(
                    () => _LanStatusCard(
                      state: LanStatusCardState.resolve(
                        enabled: true,
                        devices: devices,
                        connectionOf: service.connectionFor,
                        preferredDeviceId:
                            advancedSetting.lanPreferredServerDeviceId.value,
                      ),
                      onRepair: _repair,
                    ),
                  ),
            ),
          ],
        ),
        if (service.incomingPairingRequests.isNotEmpty)
          _group(context, 'lanIncomingPairingRequests'.tr, [
            for (final LanIncomingPairingRequest request
                in service.incomingPairingRequests)
              _IncomingPairingTile(request: request),
          ]),
        _group(context, 'lanNearbyDevices'.tr, [
          _LanNearbyDevices(key: ValueKey(_searchGeneration)),
        ]),
        if (devices.length > 1)
          _group(context, 'lanTrustedDevices'.tr, [
            for (final TrustedLanDevice device in devices)
              _TrustedDeviceTile(
                key: ValueKey(device.deviceId),
                device: device,
                phone: true,
              ),
          ]),
        EHAppleSettingsGroup(
          children: [
            ExpansionTile(
              key: const ValueKey('lan-more-options'),
              leading: const Icon(Icons.tune),
              title: Text('lanMoreOptions'.tr),
              children: _moreOptions(context, service),
            ),
          ],
        ),
      ],
    );
  }

  /// The Material list drops group titles, so add them as rows there.
  EHAppleSettingsGroup _group(
    BuildContext context,
    String title,
    List<Widget> children,
  ) {
    if (ThemeConfig.isApple) {
      return EHAppleSettingsGroup(title: title, children: children);
    }
    return EHAppleSettingsGroup(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
          child: Text(title, style: Theme.of(context).textTheme.titleSmall),
        ),
        ...children,
      ],
    );
  }

  List<Widget> _moreOptions(
    BuildContext context,
    LanDeviceTrustService service,
  ) {
    return [
      ...SettingLanSharingPage._localDeviceTiles(context, service),
      SettingLanSharingPage._activeBroadcastSwitch(),
      SettingLanSharingPage._preferredServerTile(),
      SettingLanSharingPage._localTabSwitch(),
      SettingLanSharingPage._zeroStorageSwitch(),
      SettingLanSharingPage._trafficTile(),
      SettingLanSharingPage._unifiedStateTile(),
      if (service.trustedDevices.length == 1)
        _TrustedDeviceTile(
          key: ValueKey(service.trustedDevices.first.deviceId),
          device: service.trustedDevices.first,
          phone: true,
        ),
      EHAppleSwitchListTile(
        key: const ValueKey('lan-turn-off-switch'),
        title: Text('lanSharing'.tr),
        value: true,
        onChanged: (value) {
          if (!value) {
            _setLanSharingEnabled(false);
          }
        },
      ),
    ];
  }

  /// Forgets the old pairing and returns to the nearby devices at the top.
  Future<void> _repair(TrustedLanDevice device) async {
    final bool? confirmed = await showLanRevokeTrustConfirmationDialog(
      context,
      deviceName: device.displayName,
    );
    if (confirmed != true) {
      return;
    }
    await lanDeviceTrustService.revokeTrust(device.deviceId);
    if (!mounted) {
      return;
    }
    setState(() => _searchGeneration++);
    toast('lanRepairPickBelow'.tr);
    if (_scrollController.hasClients) {
      await _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }
}

/// Persists the switch and then starts or stops the runtime.
Future<void> _setLanSharingEnabled(bool value) async {
  try {
    await advancedSetting.saveEnableLanSharing(value);
  } on Object catch (error, stack) {
    log.warning('Failed to save LAN sharing setting', error, true);
    log.trace(stack);
    toast('saveFailed'.tr);
    return;
  }
  try {
    await lanSharingRuntime.setEnabled(value);
  } on Object catch (error, stack) {
    log.warning('Failed to update LAN sharing runtime', error, true);
    log.trace(stack);
    if (value) {
      await advancedSetting.saveEnableLanSharing(false);
      toast('lanSharingStartFailed'.tr);
    }
  }
}

class _LanStatusCard extends StatefulWidget {
  const _LanStatusCard({required this.state, this.onRepair});

  final LanStatusCardState state;
  final Future<void> Function(TrustedLanDevice device)? onRepair;

  @override
  State<_LanStatusCard> createState() => _LanStatusCardViewState();
}

class _LanStatusCardViewState extends State<_LanStatusCard> {
  bool _busy = false;

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } on Object catch (error, stack) {
      log.warning('LAN status action failed', error, true);
      log.trace(stack);
    } finally {
      if (mounted) {
        setState(() => _busy = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final LanStatusCardState state = widget.state;
    final ThemeData theme = Theme.of(context);
    final (String status, Color color) = switch (state.kind) {
      LanStatusKind.connected => ('lanStatusConnected'.tr, Colors.green),
      LanStatusKind.connecting => ('lanStatusConnecting'.tr, Colors.orange),
      LanStatusKind.disconnected => (
        'lanStatusNotConnected'.tr,
        theme.colorScheme.error,
      ),
      LanStatusKind.disabled => ('lanSharingDisabled'.tr, Colors.grey),
      LanStatusKind.noPairedDevice => ('lanChooseComputer'.tr, Colors.grey),
    };
    final TrustedLanDevice? device = state.device;
    final Widget content = Padding(
      key: const ValueKey('lan-status-card'),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (device != null) ...[
            Text(device.displayName, style: theme.textTheme.titleLarge),
            const SizedBox(height: 4),
          ],
          Row(
            children: [
              Icon(Icons.circle, size: 12, color: color),
              const SizedBox(width: 8),
              Expanded(
                child: Text(status, style: theme.textTheme.titleMedium),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(state.reasonKey.tr),
          if (state.action != LanStatusAction.none) ...[
            const SizedBox(height: 16),
            _buildButton(state),
          ],
        ],
      ),
    );
    return ThemeConfig.isApple
        ? content
        : Card(margin: const EdgeInsets.all(12), child: content);
  }

  Widget _buildButton(LanStatusCardState state) {
    final bool busy = _busy || state.kind == LanStatusKind.connecting;
    final String label = switch (state.action) {
      LanStatusAction.enable => 'lanEnable'.tr,
      LanStatusAction.browse => 'lanBrowseHost'.tr,
      LanStatusAction.reconnect => 'lanReconnect'.tr,
      LanStatusAction.repair => 'lanRepair'.tr,
      LanStatusAction.none => '',
    };
    return EHAppleFilledButton(
      key: ValueKey('lan-status-action-${state.action.name}'),
      onPressed: busy ? null : () => _onPressed(state),
      child:
          busy
              ? const SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
              : Text(label),
    );
  }

  void _onPressed(LanStatusCardState state) {
    switch (state.action) {
      case LanStatusAction.enable:
        _run(() => _setLanSharingEnabled(true));
      case LanStatusAction.browse:
        Get.to(() => LanGalleryListPage(title: state.device!.displayName));
      case LanStatusAction.reconnect:
        _run(() => lanSharingRuntime.reconnect(state.device!.deviceId));
      case LanStatusAction.repair:
        _run(() async {
          await widget.onRepair?.call(state.device!);
        });
      case LanStatusAction.none:
        break;
    }
  }
}

class _LanNearbyDevices extends StatefulWidget {
  const _LanNearbyDevices({super.key});

  @override
  State<_LanNearbyDevices> createState() => _LanNearbyDevicesState();
}

class _LanNearbyDevicesState extends State<_LanNearbyDevices> {
  late final Timer _timer;
  bool _waitedLong = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(seconds: 10), () {
      if (mounted) {
        setState(() => _waitedLong = true);
      }
    });
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GetBuilder<LanDeviceTrustService>(
      id: LanDeviceTrustService.discoveredDevicesChangedId,
      builder: (service) {
        final List<LanDiscoveredPeer> peers =
            service.discoveredPeers
                .where((peer) => service.deviceById(peer.deviceId) == null)
                .toList();
        if (peers.isEmpty) {
          return ListTile(
            leading: const Icon(Icons.radar),
            title: Text('lanSearchingDevices'.tr),
            subtitle:
                _waitedLong ? Text('lanNearbyNotFoundHint'.tr) : null,
          );
        }
        return Column(
          children: [
            for (final LanDiscoveredPeer peer in peers)
              _DiscoveredDeviceTile(peer: peer),
          ],
        );
      },
    );
  }
}
