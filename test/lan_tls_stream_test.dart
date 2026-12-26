import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/service/lan_tls_cert.dart';

void main() {
  test(
    'LanEphemeralTlsIdentity binds native BoringSSL TLS server and transfers 2 MB with pinning',
    () async {
      final LanEphemeralTlsIdentity identity =
          await LanEphemeralTlsIdentity.generate();
      expect(identity.certSha256.length, 64);
      expect(identity.certificatePem, contains('BEGIN CERTIFICATE'));
      expect(identity.privateKeyPem, contains('BEGIN PRIVATE KEY'));

      final Uint8List payload = Uint8List(2 * 1024 * 1024);
      for (int i = 0; i < payload.length; i++) {
        payload[i] = (i * 31 + 7) & 0xff;
      }

      final HttpServer server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        identity.createServerSecurityContext(),
      );
      server.listen((HttpRequest request) async {
        final String? auth = request.headers.value(
          HttpHeaders.authorizationHeader,
        );
        if (auth != 'Bearer test-token') {
          request.response.statusCode = HttpStatus.unauthorized;
          await request.response.close();
          return;
        }
        request.response.statusCode = HttpStatus.ok;
        request.response.contentLength = payload.length;
        request.response.add(payload);
        await request.response.close();
      });

      final HttpClient pinnedClient =
          HttpClient()
            ..badCertificateCallback =
                (X509Certificate cert, String host, int port) =>
                    LanEphemeralTlsIdentity.verifyPinnedCertificate(
                      cert,
                      identity.certSha256,
                    );
      final HttpClient wrongPinClient =
          HttpClient()
            ..badCertificateCallback =
                (X509Certificate cert, String host, int port) =>
                    LanEphemeralTlsIdentity.verifyPinnedCertificate(
                      cert,
                      '0' * 64,
                    );

      try {
        final Uri uri = Uri(
          scheme: 'https',
          host: InternetAddress.loopbackIPv4.address,
          port: server.port,
          path: '/v2/image',
        );

        // 1. Unauthenticated request is rejected with 401.
        final HttpClientRequest unauthReq = await pinnedClient.getUrl(uri);
        final HttpClientResponse unauthRes = await unauthReq.close();
        expect(unauthRes.statusCode, HttpStatus.unauthorized);
        await unauthRes.drain<void>();

        // 2. Pinned authenticated request transfers 2 MB bit-identically.
        final Stopwatch sw = Stopwatch()..start();
        final HttpClientRequest req = await pinnedClient.getUrl(uri);
        req.headers.set(HttpHeaders.authorizationHeader, 'Bearer test-token');
        final HttpClientResponse res = await req.close();
        expect(res.statusCode, HttpStatus.ok);
        final BytesBuilder builder = BytesBuilder(copy: false);
        await for (final List<int> chunk in res) {
          builder.add(chunk);
        }
        sw.stop();
        final Uint8List received = builder.takeBytes();
        expect(received.length, payload.length);
        expect(received, payload);
        final double mbPerSec =
            (payload.length / (1024 * 1024)) /
            (sw.elapsedMicroseconds / 1000000.0);
        // ignore: avoid_print
        print(
          '[TLS1.3 BENCH] 2.0 MB loopback transfer: '
          '${sw.elapsedMilliseconds}ms (${mbPerSec.toStringAsFixed(1)} MB/s)',
        );

        // 3. Wrong certificate pin is rejected at TLS handshake.
        await expectLater(
          () async {
            final HttpClientRequest badReq = await wrongPinClient.getUrl(uri);
            await badReq.close();
          }(),
          throwsA(isA<HandshakeException>()),
        );
      } finally {
        pinnedClient.close(force: true);
        wrongPinClient.close(force: true);
        await server.close(force: true);
      }
    },
  );
}
