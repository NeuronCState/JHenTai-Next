import 'package:jhentai/src/model/lan_device_trust.dart';

enum LanStatusKind {
  disabled,
  noPairedDevice,
  connected,
  connecting,
  disconnected,
}

/// The primary button of the phone status card.
enum LanStatusAction { enable, browse, reconnect, repair, none }

/// What the phone status card shows. Pure, so it can be tested without widgets.
class LanStatusCardState {
  final LanStatusKind kind;
  final LanStatusAction action;

  /// The paired host the card is about; null when disabled or unpaired.
  final TrustedLanDevice? device;

  /// Translation key of the sentence with the reason and what to do.
  final String reasonKey;

  const LanStatusCardState._(
    this.kind,
    this.action,
    this.reasonKey, [
    this.device,
  ]);

  factory LanStatusCardState.resolve({
    required bool enabled,
    required List<TrustedLanDevice> devices,
    required LanConnectionSnapshot Function(String deviceId) connectionOf,
    String preferredDeviceId = '',
  }) {
    if (!enabled) {
      return const LanStatusCardState._(
        LanStatusKind.disabled,
        LanStatusAction.enable,
        'lanEnableHint',
      );
    }
    if (devices.isEmpty) {
      return const LanStatusCardState._(
        LanStatusKind.noPairedDevice,
        LanStatusAction.none,
        'lanChooseComputerHint',
      );
    }

    final TrustedLanDevice device = _pickDevice(
      devices,
      connectionOf,
      preferredDeviceId,
    );
    final LanConnectionSnapshot connection = connectionOf(device.deviceId);
    switch (connection.state) {
      case LanPeerConnectionState.connected:
        return LanStatusCardState._(
          LanStatusKind.connected,
          LanStatusAction.browse,
          'lanStatusConnectedHint',
          device,
        );
      case LanPeerConnectionState.connecting:
        return LanStatusCardState._(
          LanStatusKind.connecting,
          LanStatusAction.reconnect,
          'lanStatusConnectingHint',
          device,
        );
      case LanPeerConnectionState.discovered:
        return LanStatusCardState._(
          LanStatusKind.disconnected,
          LanStatusAction.reconnect,
          'lanStatusDiscoveredHint',
          device,
        );
      case LanPeerConnectionState.offline:
      case LanPeerConnectionState.failed:
      case LanPeerConnectionState.identityMismatch:
        // An offline snapshot carries no issue: the host was not found.
        final LanConnectionIssue issue =
            connection.issue ?? LanConnectionIssue.hostUnreachable;
        final bool mustRepair =
            issue == LanConnectionIssue.pairingRejected ||
            issue == LanConnectionIssue.identityChanged;
        return LanStatusCardState._(
          LanStatusKind.disconnected,
          mustRepair ? LanStatusAction.repair : LanStatusAction.reconnect,
          // Nothing reconnects by itself while auto-connect is off.
          issue == LanConnectionIssue.connectionLost && !device.autoConnect
              ? 'lanIssue_unknown'
              : 'lanIssue_${issue.name}',
          device,
        );
    }
  }

  /// Connected before connecting before the rest; within each, the preferred
  /// server wins, then the most recently connected device.
  static TrustedLanDevice _pickDevice(
    List<TrustedLanDevice> devices,
    LanConnectionSnapshot Function(String deviceId) connectionOf,
    String preferredDeviceId,
  ) {
    int rank(TrustedLanDevice device) {
      switch (connectionOf(device.deviceId).state) {
        case LanPeerConnectionState.connected:
          return 2;
        case LanPeerConnectionState.connecting:
          return 1;
        default:
          return 0;
      }
    }

    final DateTime never = DateTime.utc(0);
    final List<TrustedLanDevice> sorted = List<TrustedLanDevice>.of(devices)
      ..sort((TrustedLanDevice a, TrustedLanDevice b) {
        final int byState = rank(b) - rank(a);
        if (byState != 0) {
          return byState;
        }
        if (a.deviceId == preferredDeviceId) {
          return -1;
        }
        if (b.deviceId == preferredDeviceId) {
          return 1;
        }
        return (b.lastConnectedAt ?? never).compareTo(
          a.lastConnectedAt ?? never,
        );
      });
    return sorted.first;
  }
}
