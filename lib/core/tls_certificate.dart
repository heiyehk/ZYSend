import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:pointycastle/export.dart';

class TlsIdentity {
  const TlsIdentity({
    required this.certPem,
    required this.keyPem,
    required this.fingerprint,
    required this.expiresAt,
  });

  final String certPem;
  final String keyPem;
  final String fingerprint;
  final DateTime expiresAt;

  SecurityContext toSecurityContext() {
    final context = SecurityContext();
    context.useCertificateChainBytes(utf8.encode(certPem));
    context.usePrivateKeyBytes(utf8.encode(keyPem));
    return context;
  }
}

String sha256Hex(List<int> bytes) {
  return crypto.sha256.convert(bytes).toString().toUpperCase();
}

String formatShortFingerprint(String hex) {
  final clean = hex.replaceAll(':', '').toUpperCase();
  if (clean.length < 16) return clean;
  final s = clean.substring(0, 16);
  return '${s.substring(0, 4)}:${s.substring(4, 8)}:${s.substring(8, 12)}:${s.substring(12, 16)}';
}

String formatFullFingerprint(String hex) {
  final clean = hex.replaceAll(':', '').toUpperCase();
  final groups = <String>[];
  for (var i = 0; i < clean.length; i += 4) {
    final end = (i + 4 <= clean.length) ? i + 4 : clean.length;
    groups.add(clean.substring(i, end));
  }
  return groups.join(':');
}

/// Generates a self-signed ECDSA P-256 (secp256r1) X.509v3 certificate and
/// PKCS#8 private key in pure Dart, usable directly with [SecurityContext].
TlsIdentity generateSelfSignedTlsIdentity({
  String commonName = 'ZYSend',
  int validDays = 3650,
}) {
  final domain = ECCurve_secp256r1();
  final secureRandom = _createFortunaRandom();

  final keyGen = ECKeyGenerator()
    ..init(
      ParametersWithRandom(
        ECKeyGeneratorParameters(domain),
        secureRandom,
      ),
    );
  final pair = keyGen.generateKeyPair();
  final privateKey = pair.privateKey;
  final publicKey = pair.publicKey;

  final pubBytes = publicKey.Q!.getEncoded(false);
  final privBytes = _bigIntToFixedBytes(privateKey.d!, 32);

  final now = DateTime.now().toUtc();
  final notBefore = now.subtract(const Duration(days: 1));
  final notAfter = now.add(Duration(days: validDays));

  // Random positive 128-bit serial number.
  final serialBytes = Uint8List.fromList(
    List<int>.generate(16, (_) => secureRandom.nextUint8()),
  );
  serialBytes[0] = (serialBytes[0] & 0x7F) | 0x01;

  final sigAlg = _derSeq([_derOid([1, 2, 840, 10045, 4, 3, 2])]); // ecdsa-with-SHA256
  final cn = commonName.trim().isEmpty ? 'ZYSend' : commonName.trim();
  final name = _derSeq([
    _derSet([
      _derSeq([
        _derOid([2, 5, 4, 3]), // CN
        _derUtf8String(cn),
      ]),
    ]),
    _derSet([
      _derSeq([
        _derOid([2, 5, 4, 10]), // O
        _derUtf8String('ZYSend'),
      ]),
    ]),
  ]);

  final validity = _derSeq([
    _derTime(notBefore),
    _derTime(notAfter),
  ]);

  final spki = _derSeq([
    _derSeq([
      _derOid([1, 2, 840, 10045, 2, 1]), // id-ecPublicKey
      _derOid([1, 2, 840, 10045, 3, 1, 7]), // prime256v1
    ]),
    _derBitString(pubBytes),
  ]);

  final extensions = _derExplicitTag(
    0xA3, // [3] EXPLICIT
    _derSeq([
      // BasicConstraints: empty SEQUENCE (non-CA)
      _derSeq([
        _derOid([2, 5, 29, 19]),
        _derOctetString(_derSeq(const [])),
      ]),
      // KeyUsage: digitalSignature (bit 0)
      _derSeq([
        _derOid([2, 5, 29, 15]),
        _derOctetString(_derBitString(const [0x80], unusedBits: 7)),
      ]),
      // ExtendedKeyUsage: serverAuth + clientAuth
      _derSeq([
        _derOid([2, 5, 29, 37]),
        _derOctetString(
          _derSeq([
            _derOid([1, 3, 6, 1, 5, 5, 7, 3, 1]),
            _derOid([1, 3, 6, 1, 5, 5, 7, 3, 2]),
          ]),
        ),
      ]),
    ]),
  );

  final tbs = _derSeq([
    _derExplicitTag(0xA0, _derIntegerFromBytes(const [2])), // v3 (2)
    _derIntegerFromBytes(serialBytes),
    sigAlg,
    name, // issuer
    validity,
    name, // subject
    spki,
    extensions,
  ]);

  // Deterministic RFC 6979 ECDSA-SHA256 signature.
  final signer = ECDSASigner(SHA256Digest(), HMac(SHA256Digest(), 64))
    ..init(true, PrivateKeyParameter<ECPrivateKey>(privateKey));
  final sig = signer.generateSignature(tbs) as ECSignature;
  final sigDer = _derSeq([
    _derIntegerFromBigInt(sig.r),
    _derIntegerFromBigInt(sig.s),
  ]);

  final certDer = _derSeq([
    tbs,
    sigAlg,
    _derBitString(sigDer),
  ]);

  // RFC 5915 ECPrivateKey wrapped in PKCS#8 PrivateKeyInfo.
  final ecPrivateKeyDer = _derSeq([
    _derIntegerFromBytes(const [1]),
    _derOctetString(privBytes),
    _derExplicitTag(0xA1, _derBitString(pubBytes)),
  ]);
  final pkcs8Der = _derSeq([
    _derIntegerFromBytes(const [0]),
    _derSeq([
      _derOid([1, 2, 840, 10045, 2, 1]),
      _derOid([1, 2, 840, 10045, 3, 1, 7]),
    ]),
    _derOctetString(ecPrivateKeyDer),
  ]);

  return TlsIdentity(
    certPem: _encodePem('CERTIFICATE', certDer),
    keyPem: _encodePem('PRIVATE KEY', pkcs8Der),
    fingerprint: sha256Hex(certDer),
    expiresAt: notAfter,
  );
}

TlsIdentity? parseStoredTlsIdentity(String certPem, String keyPem) {
  try {
    final certDer = _decodePem(certPem, 'CERTIFICATE');
    if (certDer == null || certDer.isEmpty) return null;
    final keyDer = _decodePem(keyPem, 'PRIVATE KEY');
    if (keyDer == null || keyDer.isEmpty) return null;

    // Validate BoringSSL accepts both PEM blobs.
    final ctx = SecurityContext();
    ctx.useCertificateChainBytes(utf8.encode(certPem));
    ctx.usePrivateKeyBytes(utf8.encode(keyPem));

    return TlsIdentity(
      certPem: certPem,
      keyPem: keyPem,
      fingerprint: sha256Hex(certDer),
      expiresAt: DateTime.now().toUtc().add(const Duration(days: 3650)),
    );
  } catch (_) {
    return null;
  }
}

/// Creates an [HttpClient] that accepts self-signed peer certificates only
/// when their SHA-256 DER fingerprint matches [expectedFingerprint] (or records
/// it via [onCertificateSeen] during initial discovery so the caller can verify
/// against the signed/claimed fingerprint).
HttpClient createPinnedHttpClient({
  String? expectedFingerprint,
  void Function(String fingerprint)? onCertificateSeen,
  Duration connectionTimeout = const Duration(seconds: 5),
  int maxConnectionsPerHost = 6,
}) {
  final client = HttpClient()
    ..connectionTimeout = connectionTimeout
    ..idleTimeout = const Duration(seconds: 15)
    ..autoUncompress = false
    ..maxConnectionsPerHost = maxConnectionsPerHost
    ..findProxy = (Uri _) => 'DIRECT';
  final normalizedExpected = expectedFingerprint?.toUpperCase();
  client.badCertificateCallback =
      (X509Certificate cert, String host, int port) {
    final fp = sha256Hex(cert.der);
    onCertificateSeen?.call(fp);
    if (normalizedExpected != null && normalizedExpected.isNotEmpty) {
      return fp == normalizedExpected;
    }
    return true;
  };
  return client;
}

FortunaRandom _createFortunaRandom() {
  final rng = Random.secure();
  final seed = Uint8List.fromList(
    List<int>.generate(32, (_) => rng.nextInt(256)),
  );
  return FortunaRandom()..seed(KeyParameter(seed));
}

Uint8List _bigIntToFixedBytes(BigInt value, int length) {
  final out = Uint8List(length);
  var tmp = value;
  for (var i = length - 1; i >= 0; i--) {
    out[i] = (tmp & BigInt.from(0xFF)).toInt();
    tmp = tmp >> 8;
  }
  return out;
}

String _encodePem(String label, List<int> der) {
  final b64 = base64Encode(der);
  final buf = StringBuffer()..writeln('-----BEGIN $label-----');
  for (var i = 0; i < b64.length; i += 64) {
    final end = (i + 64 <= b64.length) ? i + 64 : b64.length;
    buf.writeln(b64.substring(i, end));
  }
  buf.writeln('-----END $label-----');
  return buf.toString();
}

Uint8List? _decodePem(String pem, String label) {
  final begin = '-----BEGIN $label-----';
  final end = '-----END $label-----';
  final startIdx = pem.indexOf(begin);
  final endIdx = pem.indexOf(end);
  if (startIdx < 0 || endIdx <= startIdx) return null;
  final body = pem
      .substring(startIdx + begin.length, endIdx)
      .replaceAll(RegExp(r'\s+'), '');
  return base64Decode(body);
}

Uint8List _derLength(int length) {
  if (length < 0x80) return Uint8List.fromList([length]);
  final bytes = <int>[];
  var remaining = length;
  while (remaining > 0) {
    bytes.insert(0, remaining & 0xFF);
    remaining >>= 8;
  }
  return Uint8List.fromList([0x80 | bytes.length, ...bytes]);
}

Uint8List _derWrap(int tag, List<int> content) {
  final len = _derLength(content.length);
  return Uint8List.fromList([tag, ...len, ...content]);
}

Uint8List _derExplicitTag(int tag, List<int> inner) => _derWrap(tag, inner);

Uint8List _derSeq(List<Uint8List> items) {
  final out = BytesBuilder(copy: false);
  for (final item in items) {
    out.add(item);
  }
  return _derWrap(0x30, out.takeBytes());
}

Uint8List _derSet(List<Uint8List> items) {
  final out = BytesBuilder(copy: false);
  for (final item in items) {
    out.add(item);
  }
  return _derWrap(0x31, out.takeBytes());
}

Uint8List _derOctetString(List<int> bytes) => _derWrap(0x04, bytes);

Uint8List _derBitString(List<int> bytes, {int unusedBits = 0}) {
  return _derWrap(0x03, [unusedBits, ...bytes]);
}

Uint8List _derUtf8String(String value) => _derWrap(0x0C, utf8.encode(value));

Uint8List _derIntegerFromBytes(List<int> rawBytes) {
  var start = 0;
  while (start < rawBytes.length - 1 &&
      rawBytes[start] == 0 &&
      (rawBytes[start + 1] & 0x80) == 0) {
    start++;
  }
  final sliced = rawBytes.sublist(start);
  if (sliced.isEmpty) {
    return _derWrap(0x02, const [0]);
  }
  if ((sliced[0] & 0x80) != 0) {
    return _derWrap(0x02, [0, ...sliced]);
  }
  return _derWrap(0x02, sliced);
}

Uint8List _derIntegerFromBigInt(BigInt value) {
  if (value == BigInt.zero) {
    return _derWrap(0x02, const [0]);
  }
  final hex = value.toRadixString(16);
  final padded = hex.length.isOdd ? '0$hex' : hex;
  final bytes = Uint8List(padded.length ~/ 2);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = int.parse(padded.substring(i * 2, i * 2 + 2), radix: 16);
  }
  return _derIntegerFromBytes(bytes);
}

Uint8List _derOid(List<int> arcs) {
  assert(arcs.length >= 2);
  final out = <int>[arcs[0] * 40 + arcs[1]];
  for (var i = 2; i < arcs.length; i++) {
    var v = arcs[i];
    if (v == 0) {
      out.add(0);
      continue;
    }
    final encoded = <int>[v & 0x7F];
    v >>= 7;
    while (v > 0) {
      encoded.insert(0, 0x80 | (v & 0x7F));
      v >>= 7;
    }
    out.addAll(encoded);
  }
  return _derWrap(0x06, out);
}

Uint8List _derTime(DateTime dt) {
  final u = dt.toUtc();
  String two(int n) => n.toString().padLeft(2, '0');
  if (u.year >= 1950 && u.year < 2050) {
    final s =
        '${two(u.year % 100)}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
    return _derWrap(0x17, ascii.encode(s));
  }
  final s =
      '${u.year.toString().padLeft(4, '0')}${two(u.month)}${two(u.day)}${two(u.hour)}${two(u.minute)}${two(u.second)}Z';
  return _derWrap(0x18, ascii.encode(s));
}
