import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/model/lan_device_trust.dart';
import 'package:jhentai/src/service/lan_crypto_worker.dart';

void main() {
  final Uint8List key = Uint8List.fromList(List<int>.generate(32, (i) => i));
  final Uint8List nonce = Uint8List.fromList(List<int>.filled(24, 7));
  const List<int> aad = <int>[1, 2, 3];

  Uint8List bytes(int length) =>
      Uint8List.fromList(List<int>.generate(length, (i) => (i * 31) & 0xff));

  for (final int size in <int>[
    0,
    LanCryptoWorker.minOffloadBytes - 1,
    LanCryptoWorker.minOffloadBytes,
    256 * 1024,
  ]) {
    test('a $size byte record matches the reference cipher', () async {
      final Uint8List clear = bytes(size);
      final SecretBox reference = await Xchacha20.poly1305Aead().encrypt(
        clear,
        secretKey: SecretKeyData(key),
        nonce: nonce,
        aad: aad,
      );

      final Uint8List sealed = await LanCryptoWorker.instance.seal(
        key: key,
        nonce: nonce,
        aad: aad,
        clearText: clear,
      );

      expect(sealed, <int>[...reference.cipherText, ...reference.mac.bytes]);
      expect(
        await LanCryptoWorker.instance.open(
          key: key,
          nonce: nonce,
          aad: aad,
          sealed: sealed,
        ),
        clear,
      );
    });
  }

  test('a tampered large record is rejected', () async {
    final Uint8List sealed = await LanCryptoWorker.instance.seal(
      key: key,
      nonce: nonce,
      aad: aad,
      clearText: bytes(64 * 1024),
    );
    sealed[100] ^= 1;

    await expectLater(
      LanCryptoWorker.instance.open(
        key: key,
        nonce: nonce,
        aad: aad,
        sealed: sealed,
      ),
      throwsA(isA<SecretBoxAuthenticationError>()),
    );
  });

  test('works without any worker isolate', () async {
    final LanCryptoWorker inline = LanCryptoWorker(workerCount: 0);
    final Uint8List clear = bytes(64 * 1024);
    final Uint8List sealed = await inline.seal(
      key: key,
      nonce: nonce,
      aad: aad,
      clearText: clear,
    );
    expect(
      await inline.open(key: key, nonce: nonce, aad: aad, sealed: sealed),
      clear,
    );
  });

  test('connection errors map to something a user can act on', () {
    LanConnectionIssue? issue(String message) =>
        LanConnectionSnapshot(
          LanPeerConnectionState.failed,
          errorMessage: message,
        ).issue;

    expect(
      issue('SocketException: Connection refused'),
      LanConnectionIssue.hostUnreachable,
    );
    expect(issue('LAN_SESSION_CLOSED'), LanConnectionIssue.connectionLost);
    expect(
      issue('FormatException: LAN_AUTH_FAILED'),
      LanConnectionIssue.pairingRejected,
    );
    expect(
      issue('FormatException: LAN_PROTOCOL_UPGRADE_REQUIRED'),
      LanConnectionIssue.upgradeRequired,
    );
    expect(issue('something else'), LanConnectionIssue.unknown);
    expect(
      const LanConnectionSnapshot(LanPeerConnectionState.connected).issue,
      isNull,
    );
  });
}
