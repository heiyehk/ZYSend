import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:zysend/core/tls_certificate.dart';

void main() {
  test('generates valid ECDSA P-256 cert, serves HTTPS, and pins fingerprint',
      () async {
    final identity = generateSelfSignedTlsIdentity(commonName: 'TestDevice');
    expect(identity.certPem, contains('BEGIN CERTIFICATE'));
    expect(identity.keyPem, contains('BEGIN PRIVATE KEY'));
    expect(identity.fingerprint.length, 64);
    expect(
      formatShortFingerprint(identity.fingerprint),
      matches(RegExp(r'^[0-9A-F]{4}(:[0-9A-F]{4}){3}$')),
    );

    final reloaded = parseStoredTlsIdentity(identity.certPem, identity.keyPem);
    expect(reloaded, isNotNull);
    expect(reloaded!.fingerprint, identity.fingerprint);

    final server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      identity.toSecurityContext(),
    );
    server.listen((req) async {
      req.response
        ..statusCode = HttpStatus.ok
        ..write('secure-ok');
      await req.response.close();
    });

    try {
      // Valid fingerprint succeeds even when environment proxy points to a dead port.
      await HttpOverrides.runZoned(
        () async {
          final goodClient = createPinnedHttpClient(
            expectedFingerprint: identity.fingerprint,
          );
          try {
            final req = await goodClient
                .getUrl(Uri.parse('https://127.0.0.1:${server.port}/ping'));
            final resp = await req.close();
            expect(resp.statusCode, HttpStatus.ok);
            expect(await utf8.decoder.bind(resp).join(), 'secure-ok');
          } finally {
            goodClient.close(force: true);
          }
        },
        findProxyFromEnvironment: (_, _) => 'PROXY 127.0.0.1:1',
      );

      // Mismatched fingerprint is strictly rejected with HandshakeException.
      final badClient = createPinnedHttpClient(
        expectedFingerprint: '0' * 64,
      );
      try {
        await expectLater(
          () async {
            final req = await badClient
                .getUrl(Uri.parse('https://127.0.0.1:${server.port}/ping'));
            await req.close();
          }(),
          throwsA(isA<HandshakeException>()),
        );
      } finally {
        badClient.close(force: true);
      }
    } finally {
      await server.close(force: true);
    }
  });
}
