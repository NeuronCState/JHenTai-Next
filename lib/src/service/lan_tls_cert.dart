import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

/// Ephemeral self-signed ECDSA P-256 (`secp256r1`) X.509 v3 TLS identity
/// generated in pure Dart with `pointycastle`. Used with Dart's built-in
/// BoringSSL `HttpServer.bindSecure` so `/v2/image` streaming runs at native
/// hardware TLS 1.3 speed across macOS, iOS, Android, Windows, and Linux while
/// clients pin the exact SHA-256 certificate fingerprint received over the
/// encrypted v2 control channel.
class LanEphemeralTlsIdentity {
  LanEphemeralTlsIdentity({
    required this.certificatePem,
    required this.privateKeyPem,
    required this.certSha256,
  });

  final String certificatePem;
  final String privateKeyPem;
  final String certSha256;

  /// Builds a server [SecurityContext] loaded with this certificate and key.
  SecurityContext createServerSecurityContext() =>
      SecurityContext()
        ..useCertificateChainBytes(utf8.encode(certificatePem))
        ..usePrivateKeyBytes(utf8.encode(privateKeyPem));

  /// Verifies a peer's [X509Certificate] against [expectedSha256] (64-char hex)
  /// using constant-time comparison.
  static bool verifyPinnedCertificate(
    X509Certificate cert,
    String expectedSha256,
  ) {
    final String expected = expectedSha256.trim().toLowerCase();
    if (expected.length != 64) {
      return false;
    }
    final String actual = sha256.convert(cert.der).toString().toLowerCase();
    if (actual.length != expected.length) {
      return false;
    }
    int diff = 0;
    for (int i = 0; i < actual.length; i++) {
      diff |= actual.codeUnitAt(i) ^ expected.codeUnitAt(i);
    }
    return diff == 0;
  }

  /// Generates a fresh self-signed ECDSA P-256 certificate and PKCS#8 private key.
  static Future<LanEphemeralTlsIdentity> generate({Random? random}) async {
    final Random rng = random ?? Random.secure();
    final Uint8List seedBytes = Uint8List(32);
    for (int i = 0; i < seedBytes.length; i++) {
      seedBytes[i] = rng.nextInt(256);
    }
    final FortunaRandom fortuna = FortunaRandom()..seed(KeyParameter(seedBytes));
    final ECDomainParameters domain = ECCurve_secp256r1();
    final ECKeyGenerator keyGen =
        ECKeyGenerator()..init(
          ParametersWithRandom(ECKeyGeneratorParameters(domain), fortuna),
        );
    final AsymmetricKeyPair<PublicKey, PrivateKey> pair =
        keyGen.generateKeyPair();
    final ECPrivateKey privKey = pair.privateKey as ECPrivateKey;
    final ECPublicKey pubKey = pair.publicKey as ECPublicKey;

    final Uint8List d = _bigIntToFixedBytes(privKey.d!, 32);
    final Uint8List publicPoint = pubKey.Q!.getEncoded(false); // 0x04 || x || y

    final Uint8List oidEcPublicKey = _derOid(const <int>[1, 2, 840, 10045, 2, 1]);
    final Uint8List oidPrime256v1 = _derOid(const <int>[1, 2, 840, 10045, 3, 1, 7]);
    final Uint8List oidEcdsaSha256 = _derOid(const <int>[1, 2, 840, 10045, 4, 3, 2]);
    final Uint8List oidCommonName = _derOid(const <int>[2, 5, 4, 3]);

    final Uint8List ecKeyAlgId = _derSequence(<Uint8List>[
      oidEcPublicKey,
      oidPrime256v1,
    ]);
    final Uint8List sigAlgId = _derSequence(<Uint8List>[oidEcdsaSha256]);

    // PKCS#8 PrivateKeyInfo wrapping RFC 5915 ECPrivateKey (v1).
    final Uint8List ecPrivateKey = _derSequence(<Uint8List>[
      _derInteger(const <int>[1]),
      _derOctetString(d),
      _derContextSpecific(1, _derBitString(publicPoint)),
    ]);
    final Uint8List pkcs8 = _derSequence(<Uint8List>[
      _derInteger(const <int>[0]),
      ecKeyAlgId,
      _derOctetString(ecPrivateKey),
    ]);

    // X.509 v3 TBSCertificate.
    final Uint8List serial = Uint8List(8);
    for (int i = 0; i < serial.length; i++) {
      serial[i] = rng.nextInt(256);
    }
    serial[0] = (serial[0] & 0x7f) | 0x01; // positive, non-zero

    final Uint8List commonName = _derSequence(<Uint8List>[
      _derSet(<Uint8List>[
        _derSequence(<Uint8List>[
          oidCommonName,
          _derUtf8String('JHenTai-LAN'),
        ]),
      ]),
    ]);

    final DateTime now = DateTime.now().toUtc();
    final DateTime notBefore = now.subtract(const Duration(days: 1));
    final DateTime notAfter = DateTime.utc(
      now.year + 10,
      now.month,
      now.day,
      now.hour,
      now.minute,
      now.second,
    );
    final Uint8List validity = _derSequence(<Uint8List>[
      _derTime(notBefore),
      _derTime(notAfter),
    ]);
    final Uint8List spki = _derSequence(<Uint8List>[
      ecKeyAlgId,
      _derBitString(publicPoint),
    ]);
    final Uint8List tbs = _derSequence(<Uint8List>[
      _derContextSpecific(0, _derInteger(const <int>[2])), // v3
      _derInteger(serial),
      sigAlgId,
      commonName, // issuer
      validity,
      commonName, // subject
      spki,
    ]);

    final ECDSASigner signer =
        ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
          ..init(true, PrivateKeyParameter<ECPrivateKey>(privKey));
    final ECSignature sig = signer.generateSignature(tbs) as ECSignature;
    final Uint8List sigDer = _derSequence(<Uint8List>[
      _derInteger(_bigIntToUnsignedBytes(sig.r)),
      _derInteger(_bigIntToUnsignedBytes(sig.s)),
    ]);
    final Uint8List certDer = _derSequence(<Uint8List>[
      tbs,
      sigAlgId,
      _derBitString(sigDer),
    ]);

    return LanEphemeralTlsIdentity(
      certificatePem: _toPem('CERTIFICATE', certDer),
      privateKeyPem: _toPem('PRIVATE KEY', pkcs8),
      certSha256: sha256.convert(certDer).toString().toLowerCase(),
    );
  }

  static Uint8List _bigIntToUnsignedBytes(BigInt value) {
    if (value == BigInt.zero) {
      return Uint8List.fromList(<int>[0]);
    }
    final List<int> bytes = <int>[];
    BigInt n = value;
    while (n > BigInt.zero) {
      bytes.insert(0, (n & BigInt.from(0xff)).toInt());
      n >>= 8;
    }
    return Uint8List.fromList(bytes);
  }

  static Uint8List _bigIntToFixedBytes(BigInt value, int length) {
    final Uint8List raw = _bigIntToUnsignedBytes(value);
    final Uint8List out = Uint8List(length);
    if (raw.length >= length) {
      out.setRange(0, length, raw, raw.length - length);
    } else {
      out.setRange(length - raw.length, length, raw);
    }
    return out;
  }

  static String _toPem(String label, Uint8List der) {
    final String b64 = base64Encode(der);
    final StringBuffer sb = StringBuffer()..writeln('-----BEGIN $label-----');
    for (int i = 0; i < b64.length; i += 64) {
      sb.writeln(b64.substring(i, min(i + 64, b64.length)));
    }
    sb.writeln('-----END $label-----');
    return sb.toString();
  }

  static Uint8List _derLength(int length) {
    if (length < 0x80) {
      return Uint8List.fromList(<int>[length]);
    }
    final List<int> bytes = <int>[];
    int n = length;
    while (n > 0) {
      bytes.insert(0, n & 0xff);
      n >>= 8;
    }
    return Uint8List.fromList(<int>[0x80 | bytes.length, ...bytes]);
  }

  static Uint8List _derWrap(int tag, Uint8List content) {
    final Uint8List len = _derLength(content.length);
    final Uint8List out = Uint8List(1 + len.length + content.length);
    out[0] = tag;
    out.setRange(1, 1 + len.length, len);
    out.setRange(1 + len.length, out.length, content);
    return out;
  }

  static Uint8List _concat(List<Uint8List> parts) {
    int total = 0;
    for (final Uint8List p in parts) {
      total += p.length;
    }
    final Uint8List out = Uint8List(total);
    int offset = 0;
    for (final Uint8List p in parts) {
      out.setRange(offset, offset + p.length, p);
      offset += p.length;
    }
    return out;
  }

  static Uint8List _derSequence(List<Uint8List> items) =>
      _derWrap(0x30, _concat(items));

  static Uint8List _derSet(List<Uint8List> items) =>
      _derWrap(0x31, _concat(items));

  static Uint8List _derContextSpecific(int tagNumber, Uint8List content) =>
      _derWrap(0xa0 | tagNumber, content);

  static Uint8List _derOctetString(Uint8List bytes) => _derWrap(0x04, bytes);

  static Uint8List _derBitString(Uint8List bytes) {
    final Uint8List payload = Uint8List(bytes.length + 1);
    payload[0] = 0; // unused bits
    payload.setRange(1, payload.length, bytes);
    return _derWrap(0x03, payload);
  }

  static Uint8List _derUtf8String(String value) =>
      _derWrap(0x0c, Uint8List.fromList(utf8.encode(value)));

  static Uint8List _derInteger(List<int> raw) {
    int start = 0;
    while (start < raw.length - 1 && raw[start] == 0) {
      start++;
    }
    final List<int> trimmed = raw.sublist(start);
    final bool needsZeroPad = (trimmed[0] & 0x80) != 0;
    final Uint8List payload = Uint8List(trimmed.length + (needsZeroPad ? 1 : 0));
    if (needsZeroPad) {
      payload[0] = 0;
      payload.setRange(1, payload.length, trimmed);
    } else {
      payload.setRange(0, payload.length, trimmed);
    }
    return _derWrap(0x02, payload);
  }

  static Uint8List _derOid(List<int> arcs) {
    final List<int> bytes = <int>[arcs[0] * 40 + arcs[1]];
    for (int i = 2; i < arcs.length; i++) {
      int v = arcs[i];
      final List<int> enc = <int>[v & 0x7f];
      v >>= 7;
      while (v > 0) {
        enc.insert(0, (v & 0x7f) | 0x80);
        v >>= 7;
      }
      bytes.addAll(enc);
    }
    return _derWrap(0x06, Uint8List.fromList(bytes));
  }

  static Uint8List _derTime(DateTime dt) {
    final DateTime u = dt.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    if (u.year >= 1950 && u.year <= 2049) {
      final String s =
          '${two(u.year % 100)}${two(u.month)}${two(u.day)}'
          '${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
      return _derWrap(0x17, Uint8List.fromList(ascii.encode(s))); // UTCTime
    }
    final String s =
        '${u.year.toString().padLeft(4, '0')}${two(u.month)}${two(u.day)}'
        '${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
    return _derWrap(0x18, Uint8List.fromList(ascii.encode(s))); // GeneralizedTime
  }
}
