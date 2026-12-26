import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/pages/setting/network/lan/lan_sharing_card_state.dart';

TrustedLanDevice _device(String id) => TrustedLanDevice(
  deviceId: id,
  displayName: id,
  identityPublicKey: '',
  identityFingerprint: '',
  permissions: const {},
  autoConnect: true,
  pairedAt: DateTime.utc(2026),
  lastSeenAt: DateTime.utc(2026),
);

LanStatusCardState _resolve(LanConnectionSnapshot snapshot) =>
    LanStatusCardState.resolve(
      enabled: true,
      devices: [_device('host')],
      connectionOf: (_) => snapshot,
    );

void main() {
  test('disabled offers to enable, unpaired has no button', () {
    LanStatusCardState resolve(bool enabled) => LanStatusCardState.resolve(
      enabled: enabled,
      devices: const [],
      connectionOf: (_) => throw StateError('no device'),
    );

    expect(resolve(false).action, LanStatusAction.enable);
    expect(resolve(true).kind, LanStatusKind.noPairedDevice);
    expect(resolve(true).action, LanStatusAction.none);
  });

  test('connected browses and offline reconnects', () {
    expect(
      _resolve(
        const LanConnectionSnapshot(LanPeerConnectionState.connected),
      ).action,
      LanStatusAction.browse,
    );
    final LanStatusCardState offline = _resolve(
      const LanConnectionSnapshot(LanPeerConnectionState.offline),
    );
    expect(offline.action, LanStatusAction.reconnect);
    expect(offline.reasonKey, 'lanIssue_hostUnreachable');
  });

  test('rejected pairing and changed identity need a new pairing', () {
    expect(
      _resolve(
        const LanConnectionSnapshot(
          LanPeerConnectionState.failed,
          errorMessage: LanConnectionSnapshot.authFailedError,
        ),
      ).action,
      LanStatusAction.repair,
    );
    expect(
      _resolve(
        const LanConnectionSnapshot(LanPeerConnectionState.identityMismatch),
      ).reasonKey,
      'lanIssue_identityChanged',
    );
  });

  test('a connected device wins over the preferred offline one', () {
    final LanStatusCardState state = LanStatusCardState.resolve(
      enabled: true,
      devices: [_device('preferred'), _device('other')],
      preferredDeviceId: 'preferred',
      connectionOf:
          (id) => LanConnectionSnapshot(
            id == 'other'
                ? LanPeerConnectionState.connected
                : LanPeerConnectionState.offline,
          ),
    );

    expect(state.device!.deviceId, 'other');
  });
}
