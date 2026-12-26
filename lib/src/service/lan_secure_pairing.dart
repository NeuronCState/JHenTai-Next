import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:cryptography/cryptography.dart';

import 'lan_protocol_v2.dart';

/// The peer advertises secure pairing, so the plaintext pairing path is refused.
class LanPairingDowngradeException implements Exception {
  const LanPairingDowngradeException();

  @override
  String toString() => 'LAN_PAIRING_DOWNGRADE_REFUSED';
}

/// The user rejected or did not answer the pairing confirmation.
class LanPairingRejectedException implements Exception {
  const LanPairingRejectedException();

  @override
  String toString() => 'LAN_PAIRING_REJECTED';
}

/// The public values one side contributes to a secure pairing.
class LanPairingParty {
  final String deviceId;
  final String displayName;
  final String identityPublicKey;

  /// Inbound port of the initiator; 0 for the responder.
  final int port;
  final int protocolVersion;
  final List<String> capabilities;
  final String ephemeralPublicKey;
  final String nonce;

  const LanPairingParty({
    required this.deviceId,
    required this.displayName,
    required this.identityPublicKey,
    this.port = 0,
    required this.protocolVersion,
    required this.capabilities,
    required this.ephemeralPublicKey,
    required this.nonce,
  });

  Map<String, dynamic> toTranscriptJson(String role) => <String, dynamic>{
    'role': role,
    'deviceId': deviceId,
    'displayName': displayName,
    'identityPublicKey': identityPublicKey,
    'port': port,
    'protocolVersion': protocolVersion,
    'capabilities': capabilities,
    'ephemeralPublicKey': ephemeralPublicKey,
    'nonce': nonce,
  };
}

/// Secure pairing (`securePairingV1`).
///
/// 1. `start`:   initiator sends its identity, capabilities and a commitment to
///    its ephemeral key and nonce; responder answers with its own identity,
///    capabilities, ephemeral key and nonce.
/// 2. `reveal`:  initiator opens the commitment and signs the transcript; the
///    responder checks both and signs the same transcript.
/// 3. `confirm`: after both users compared the code, the access tokens travel
///    inside [LanSecureSession] records.
///
/// The commitment stops an active attacker from choosing keys after seeing the
/// other side's, so it cannot search for a matching short code.
class LanSecurePairing {
  static const String capability = 'securePairingV1';
  static const int version = 1;
  static const String startPath = '/v1/pair/secure/start';
  static const String revealPath = '/v1/pair/secure/reveal';
  static const String confirmPath = '/v1/pair/secure/confirm';
  static const String initiatorRole = 'initiator';
  static const String responderRole = 'responder';

  static const String _label = 'JHenTai LAN secure pairing v1';

  static String commitment({
    required String identityPublicKey,
    required String ephemeralPublicKey,
    required String nonce,
  }) => LanProtocolV2.encodeBytes(
    sha256
        .convert(
          utf8.encode(
            LanProtocolV2.canonicalJson(<String, dynamic>{
              'label': '$_label commitment',
              'role': initiatorRole,
              'identityPublicKey': identityPublicKey,
              'ephemeralPublicKey': ephemeralPublicKey,
              'nonce': nonce,
            }),
          ),
        )
        .bytes,
  );

  /// The one transcript both signatures, the key schedule and the short code
  /// are derived from.
  static List<int> transcript({
    required String pairingId,
    required String commitment,
    required LanPairingParty initiator,
    required LanPairingParty responder,
  }) => utf8.encode(
    LanProtocolV2.canonicalJson(<String, dynamic>{
      'label': _label,
      'version': version,
      'cipherSuite': LanProtocolV2.cipherSuite,
      'pairingId': pairingId,
      'commitment': commitment,
      'initiator': initiator.toTranscriptJson(initiatorRole),
      'responder': responder.toTranscriptJson(responderRole),
    }),
  );

  /// The bytes a party signs with its Ed25519 identity key.
  static List<int> signedMessage(List<int> transcript, String role) =>
      utf8.encode(
        LanProtocolV2.canonicalJson(<String, dynamic>{
          'label': _label,
          'role': role,
          'transcript': sha256.convert(transcript).toString(),
        }),
      );

  /// 6 digits shown on both devices.
  static String verificationCode(List<int> transcript) {
    final List<int> digest =
        sha256.convert(<int>[
          ...utf8.encode('$_label short authentication code'),
          ...transcript,
        ]).bytes;
    int value = 0;
    // 48 bits keeps the modulo bias negligible and fits every Dart int.
    for (int index = 0; index < 6; index++) {
      value = value * 256 + digest[index];
    }
    return (value % 1000000).toString().padLeft(6, '0');
  }

  static Future<bool> verify({
    required String identityPublicKey,
    required List<int> message,
    required String signature,
  }) async {
    try {
      final List<int> bytes = LanProtocolV2.decodeBytes(signature);
      if (bytes.length != 64) {
        return false;
      }
      return await Ed25519().verify(
        message,
        signature: Signature(
          bytes,
          publicKey: SimplePublicKey(
            LanProtocolV2.decodeBytes(identityPublicKey),
            type: KeyPairType.ed25519,
          ),
        ),
      );
    } on Object {
      return false;
    }
  }

  static Future<LanSecureSession> deriveSession({
    required SimpleKeyPair localEphemeralKeyPair,
    required LanPairingParty initiator,
    required LanPairingParty responder,
    required List<int> transcript,
    required bool isInitiator,
  }) => LanSecureSession.derive(
    localEphemeralKeyPair: localEphemeralKeyPair,
    remoteEphemeralPublicKey: SimplePublicKey(
      LanProtocolV2.decodeBytes(
        isInitiator
            ? responder.ephemeralPublicKey
            : initiator.ephemeralPublicKey,
      ),
      type: KeyPairType.x25519,
    ),
    clientNonce: LanProtocolV2.decodeBytes(initiator.nonce),
    serverNonce: LanProtocolV2.decodeBytes(responder.nonce),
    transcript: transcript,
    isClient: isInitiator,
  );
}
