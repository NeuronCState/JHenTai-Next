import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

/// Public keys (SubjectPublicKeyInfo) of the intermediate CAs that issue the
/// certificates of the E-Hentai hosts. Each was checked against the system
/// roots before it was added; all are valid until at least September 2028.
///
/// A certificate from any other issuer is refused, so a site that changes its
/// CA makes domain fronting fail until its new issuer is added here.
const List<String> _trustedIssuerKeys = <String>[
  // Let's Encrypt YR1
  'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAoVi8X2xCYgMXvJxNPKp/oF13UMgm'
  'PABB07VCLNDtoXmt9luEZNJSBV10VyT1Pz6LD8Zq1d2gc43WNl1AdRrj4sEnazbOiz0nPpmG'
  'Bp2hui49oZtDIY6wdKeZAi5BbNU20CH6RSBBMLSQ9cXrH8dxdv4PAJ45ssGML68USE3BsjC2'
  'a6cAN9L5CgXVIQi5tfNiTPoFZZ3S0OlXqLmmtdV95udWAb5b6e/F49DiCsH0Y00Ag72BVIb1'
  'hzynmKe+X0mERBTtsb3BwmpV9ipeBjMLoR/D9cHxHQCWoi5lTmXwY015J5rGelz1nZjJuxc2'
  'kioaX29XJBnhMkP531rSdG5uMwIDAQAB',
  // Let's Encrypt YR2
  'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA2dC8cAaaaofOJbqjHq1f3ni/310O'
  '5i0EL9S56VimW8rxqcesIegH57JQJxensE5HBwPoEjqAb5tw35tOgLhohfikbreHwHKMKpwE'
  'EAlvfPkDz/3jr/8LoOyMpODZDsX9iOoNn+eU+pyaDkyxXLpHkavNCRkBGGp/nTxa/ThlIECt'
  'oRioDZFvO6WqabDgLlCXK6GIUbeblIrOKmmYq3orHrt9oMwyTQQIirbL3eh1+L9uW6ZETXEv'
  'wfxrXPZFW1KQ/tjyz8XXot04pueZOLXwBF8A9qsoj08a0zaupTfgDK+YNnNXTapDk8I8Xlei'
  '+ZaT9axomLy50Wj5TqsmUT1vuQIDAQAB',
  // Let's Encrypt YR3
  'MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEAyUtPkMn62ZvFNJ17oCSoPt562h6M'
  'SjfTTrBrx0/TbXHYE4Vro+oIswzKp/VUIpcjyfqiiu644ATP1yt6IMetRD24EGPC4lTZ+J7J'
  'kdVBVHWpW/3C/5mLV6N5bt6qKe5OjpfqTi875QSDYZfjKu5fVcVAjO9e1KWLpjSsRjUYwCxo'
  'OR9egvd1EJVvCoEaVufH2OQXt3C6r9uG2ykRYrG+0vxzwPeu6VuqwDvwxRSm4t+TXxyhBtIy'
  'BqsbbG2Gyvv9KntteO6faFDv0jXLmk/aaCxVipnGPdFEdIVysvqokeir+/3uYAivwRpIy1zN'
  'QH19QkQ8DoiDz7CvkSTiI9NIpQIDAQAB',
  // Let's Encrypt YE1
  'MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEB2VQdf5oppWtoX0rq8pUnIzzGWjiVy8/zZwHNrMp'
  'ZvFg8oVPQnKfswEkIub0sBhiY0hpJZA/X3T0fBqcgyDiIwhH6527f7/mUhDyyxBm2jOhHHA2'
  'ze6fcbXiJtgL3/q8',
  // Let's Encrypt YE2
  'MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEcZq0M5HWxBC9zKl7d3SULbWHOO2sZHQ0x7neUz6j'
  'Ns+bkg+XJpNFqx5Vl755b6gS6ogd+JJbsSG5jMgIqt/2A+nvNP71dufSvF0CHYxV5aGDmtJi'
  'FO9X+x0NPT72A5cP',
  // Let's Encrypt YE3
  'MHYwEAYHKoZIzj0CAQYFK4EEACIDYgAEux2grwzPWN2mD1voh+rlEytihVGMdL8nucStSjU1'
  'mVIJaIltm7nas7wkGmq5iUzbo4lfma1qzqaMfjeJE7IgnnOsn8O1RphKywuWUqtl+HdryXNY'
  'PFSFN32+wrsyf2wz',
  // Google Trust Services WE1
  'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAEb806/mdXR0whA4VAwkddu1hHD0DBXBeFxhk3'
  '59V87YZLm4HZ1xoTpQoD+JjExuie/xBZjywmmPXmJiW7DwL6Vg==',
  // Google Trust Services WE2
  'MFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcDQgAENX4f8hTtkH3hnio0Q4bB1ZboJ3DfngTLqcqG'
  'eQsITUaKwnSku9m/7v0j1zjzS+9UF+G+58pVJagMMKwtXU6hUQ==',
];

const String _oidRsaKey = '2a864886f70d010101';
const String _oidEcKey = '2a8648ce3d0201';
const String _oidP256 = '2a8648ce3d030107';
const String _oidP384 = '2b81040022';
const String _oidRsaSha256 = '2a864886f70d01010b';
const String _oidEcdsaSha256 = '2a8648ce3d040302';
const String _oidEcdsaSha384 = '2a8648ce3d040303';
const String _oidSubjectAltName = '551d11';

/// Domain fronting connects to an IP address and sends no host name, so the
/// platform always reports a name mismatch and cannot say whether anything
/// else is wrong too. This repeats the whole check for the names in [hosts]:
/// name, validity period and a signature by a trusted issuer.
bool verifyFrontedCertificate(
  Uint8List der,
  Iterable<String> hosts, {
  DateTime? now,
}) {
  try {
    final _Certificate certificate = _Certificate.parse(der);
    final DateTime time = (now ?? DateTime.now()).toUtc();
    return !time.isBefore(certificate.notBefore) &&
        !time.isAfter(certificate.notAfter) &&
        hosts.any(certificate.coversHost) &&
        certificate.isSignedByTrustedIssuer();
  } on Object {
    // Malformed input is an invalid certificate.
    return false;
  }
}

class _Certificate {
  _Certificate({
    required this.signedBytes,
    required this.algorithm,
    required this.signature,
    required this.notBefore,
    required this.notAfter,
    required this.dnsNames,
  });

  factory _Certificate.parse(Uint8List der) {
    final _Der root = _Der.parse(der);
    if (root.encoded.length != der.length) {
      throw const FormatException('Trailing data');
    }
    final List<_Der> parts = root.expect(0x30).children();
    final _Der signed = parts[0].expect(0x30);
    final _Der algorithm = parts[1].expect(0x30);
    final List<_Der> fields = signed.children();
    // An optional [0] version precedes the serial number.
    final int first = fields[0].tag == 0xa0 ? 1 : 0;
    if (_hex(fields[first + 1].encoded) != _hex(algorithm.encoded)) {
      throw const FormatException('Signature algorithm mismatch');
    }
    final List<_Der> validity = fields[first + 3].expect(0x30).children();
    return _Certificate(
      signedBytes: signed.encoded,
      algorithm: algorithm.children().first.oid,
      signature: parts[2].bitString,
      notBefore: validity[0].time,
      notAfter: validity[1].time,
      dnsNames: _dnsNames(fields.skip(first + 6)),
    );
  }

  final Uint8List signedBytes;
  final String algorithm;
  final Uint8List signature;
  final DateTime notBefore;
  final DateTime notAfter;
  final List<String> dnsNames;

  static List<String> _dnsNames(Iterable<_Der> optionalFields) {
    for (final _Der field in optionalFields) {
      if (field.tag != 0xa3) {
        continue;
      }
      for (final _Der extension
          in field.children().single.expect(0x30).children()) {
        final List<_Der> parts = extension.expect(0x30).children();
        if (parts.first.oid == _oidSubjectAltName) {
          return <String>[
            for (final _Der name
                in _Der.parse(
                  parts.last.expect(0x04).content,
                ).expect(0x30).children())
              if (name.tag == 0x82) ascii.decode(name.content).toLowerCase(),
          ];
        }
      }
    }
    return const <String>[];
  }

  /// A wildcard stands for exactly one label.
  bool coversHost(String host) {
    final String wanted = host.toLowerCase();
    final int dot = wanted.indexOf('.');
    return dnsNames.any(
      (String name) =>
          name == wanted ||
          (dot > 0 && name == '*${wanted.substring(dot)}'),
    );
  }

  bool isSignedByTrustedIssuer() => _trustedIssuerKeys.any((String encoded) {
    final List<_Der> key =
        _Der.parse(base64.decode(encoded)).expect(0x30).children();
    final List<_Der> type = key[0].expect(0x30).children();
    return switch (type.first.oid) {
      _oidRsaKey => _verifyRsa(key[1].bitString),
      _oidEcKey => _verifyEcdsa(type[1].oid, key[1].bitString),
      _ => false,
    };
  });

  bool _verifyRsa(Uint8List publicKey) {
    if (algorithm != _oidRsaSha256) {
      return false;
    }
    final List<_Der> numbers = _Der.parse(publicKey).expect(0x30).children();
    final RSAPublicKey key = RSAPublicKey(
      numbers[0].integer,
      numbers[1].integer,
    );
    if (signature.length != (key.modulus!.bitLength + 7) ~/ 8) {
      return false;
    }
    // The hex string is the DER encoded identifier of SHA-256.
    final RSASigner signer = RSASigner(SHA256Digest(), '0609608648016503040201')
      ..init(false, PublicKeyParameter<RSAPublicKey>(key));
    return signer.verifySignature(signedBytes, RSASignature(signature));
  }

  bool _verifyEcdsa(String curve, Uint8List publicKey) {
    final ECDomainParameters? domain = switch (curve) {
      _oidP256 => ECCurve_secp256r1(),
      _oidP384 => ECCurve_secp384r1(),
      _ => null,
    };
    final Digest? digest = switch (algorithm) {
      _oidEcdsaSha256 => SHA256Digest(),
      _oidEcdsaSha384 => SHA384Digest(),
      _ => null,
    };
    if (domain == null || digest == null) {
      return false;
    }
    final List<_Der> numbers = _Der.parse(signature).expect(0x30).children();
    final ECDSASigner signer = ECDSASigner(digest)..init(
      false,
      PublicKeyParameter<ECPublicKey>(
        ECPublicKey(domain.curve.decodePoint(publicKey), domain),
      ),
    );
    return signer.verifySignature(
      signedBytes,
      ECSignature(numbers[0].integer, numbers[1].integer),
    );
  }
}

/// Just enough DER for an X.509 certificate. Out-of-range lengths throw.
class _Der {
  _Der(this.tag, this.content, this.encoded);

  factory _Der.parse(Uint8List bytes, [int start = 0]) {
    final int tag = bytes[start];
    int offset = start + 1;
    int length = bytes[offset++];
    if (length >= 0x80) {
      final int count = length & 0x7f;
      if (count == 0 || count > 3) {
        throw const FormatException('Unsupported DER length');
      }
      length = 0;
      for (int i = 0; i < count; i++) {
        length = (length << 8) | bytes[offset++];
      }
    }
    return _Der(
      tag,
      Uint8List.sublistView(bytes, offset, offset + length),
      Uint8List.sublistView(bytes, start, offset + length),
    );
  }

  final int tag;
  final Uint8List content;
  final Uint8List encoded;

  _Der expect(int expected) =>
      tag == expected ? this : throw const FormatException('Unexpected tag');

  List<_Der> children() {
    final List<_Der> result = <_Der>[];
    int offset = 0;
    while (offset < content.length) {
      final _Der child = _Der.parse(content, offset);
      result.add(child);
      offset += child.encoded.length;
    }
    return result;
  }

  String get oid => _hex(expect(0x06).content);

  /// Only whole-byte bit strings occur in keys and signatures.
  Uint8List get bitString {
    if (expect(0x03).content.first != 0) {
      throw const FormatException('Unexpected unused bits');
    }
    return Uint8List.sublistView(content, 1);
  }

  BigInt get integer => BigInt.parse(_hex(expect(0x02).content), radix: 16);

  DateTime get time {
    String text = ascii.decode(content);
    if (tag == 0x17) {
      // UTCTime has a two-digit year; X.509 puts the pivot at 2050.
      text = '${int.parse(text.substring(0, 2)) >= 50 ? '19' : '20'}$text';
    } else {
      expect(0x18);
    }
    if (!RegExp(r'^\d{14}Z$').hasMatch(text)) {
      throw const FormatException('Unsupported time');
    }
    int part(int start, int end) => int.parse(text.substring(start, end));
    return DateTime.utc(
      part(0, 4),
      part(4, 6),
      part(6, 8),
      part(8, 10),
      part(10, 12),
      part(12, 14),
    );
  }
}

String _hex(List<int> bytes) =>
    <String>[for (final int b in bytes) b.toRadixString(16).padLeft(2, '0')]
        .join();

/// Remembers recent verdicts: every new connection presents the same few
/// certificates, and checking a signature in Dart takes several milliseconds.
class FrontedCertificateVerifier {
  FrontedCertificateVerifier(this._hostsByIp);

  final Map<String, Set<String>> _hostsByIp;
  final Map<String, ({bool valid, DateTime until})> _verdicts =
      <String, ({bool valid, DateTime until})>{};

  /// Registers runtime-verified [ips] for [host] and invalidates any cached
  /// verdicts for those addresses.
  void registerHostIps(String host, Iterable<String> ips) {
    for (final String ip in ips) {
      (_hostsByIp[ip] ??= <String>{}).add(host);
      _verdicts.removeWhere((String key, _) => key.startsWith('$ip '));
    }
  }

  /// [address] is the IP address the client connected to.
  bool accepts(Uint8List der, String address) {
    final Set<String>? hosts = _hostsByIp[address];
    if (hosts == null) {
      return false;
    }
    final String key = '$address ${crypto.sha256.convert(der)}';
    final DateTime now = DateTime.now();
    final ({bool valid, DateTime until})? known = _verdicts[key];
    if (known != null && now.isBefore(known.until)) {
      return known.valid;
    }
    if (_verdicts.length >= 64) {
      _verdicts.clear();
    }
    final bool valid = verifyFrontedCertificate(der, hosts, now: now);
    _verdicts[key] = (valid: valid, until: now.add(const Duration(hours: 1)));
    return valid;
  }
}
