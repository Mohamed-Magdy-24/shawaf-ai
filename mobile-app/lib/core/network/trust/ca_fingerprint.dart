import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// The DER bytes of the first certificate in a PEM text, or null when the text holds no
/// decodable certificate block. Pure Dart: no platform channels, so it is unit-testable
/// and safe to call before anything is trusted.
Uint8List? derFromPem(String pem) {
  final begin = pem.indexOf('-----BEGIN CERTIFICATE-----');
  final end = pem.indexOf('-----END CERTIFICATE-----');
  if (begin < 0 || end <= begin) return null;
  final body = pem
      .substring(begin + '-----BEGIN CERTIFICATE-----'.length, end)
      .replaceAll(RegExp(r'\s+'), '');
  if (body.isEmpty) return null;
  try {
    return base64Decode(body);
  } on FormatException {
    return null;
  }
}

/// The SHA-256 fingerprint of a PEM certificate in the display form the Shawaf PC
/// prints (uppercase hex byte pairs, colon-separated), or null when the text is not a
/// certificate. The operator compares this string on the phone against the PC before
/// the certificate is trusted; both sides derive it from the same DER bytes.
String? caFingerprintOfPem(String pem) {
  final der = derFromPem(pem);
  if (der == null) return null;
  final digest = sha256.convert(der).bytes;
  return digest
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(':');
}
