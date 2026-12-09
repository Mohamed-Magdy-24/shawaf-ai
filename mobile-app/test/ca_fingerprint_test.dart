import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/network/trust/ca_fingerprint.dart';

/// A throwaway local CA made by `edged gen-local-ca` for this test. Its fingerprint
/// below was computed independently of the Dart code (openssl x509 -outform DER |
/// sha256sum), so the test pins the format both sides must agree on: uppercase
/// colon-separated SHA-256 of the DER bytes.
const _caPem = '''
-----BEGIN CERTIFICATE-----
MIIBrDCCAVKgAwIBAgIQb9T1wXYyeY8/CXGeCnl0DTAKBggqhkjOPQQDAjA2MRow
GAYDVQQKExFTaGF3YWYgQUkgKGxvY2FsKTEYMBYGA1UEAxMPU2hhd2FmIExvY2Fs
IENBMB4XDTI2MTIwOTA2MDIwMloXDTM2MTIwNjA3MDIwMlowNjEaMBgGA1UEChMR
U2hhd2FmIEFJIChsb2NhbCkxGDAWBgNVBAMTD1NoYXdhZiBMb2NhbCBDQTBZMBMG
ByqGSM49AgEGCCqGSM49AwEHA0IABErVop609XCMwqXHqMlBZdH4y4EcwJz/ouTB
q7Vkd9eliel0uewKdNdxxBMarHkEg7fHnGhiZYr29jO4ipjn3VKjQjBAMA4GA1Ud
DwEB/wQEAwIBBjAPBgNVHRMBAf8EBTADAQH/MB0GA1UdDgQWBBQYMh3NteQH8SAo
J5v5RC3tE5Gy6jAKBggqhkjOPQQDAgNIADBFAiEAkpMfbosH8Yal6pbAwmSfNrl3
NczhCTIUZc3h7y8G2fACIDc6E/dg/swZqW8HyFiogCB1D/4Jz7X95ZWaG6VxlNMX
-----END CERTIFICATE-----
''';

const _caFingerprint =
    '05:09:29:DE:7E:0A:17:C1:57:80:2B:96:98:41:C3:5E:8D:59:EA:30:BC:E1:B7:34:11:95:98:2E:F2:79:7E:C2';

void main() {
  test('fingerprint of a real CA matches the openssl-computed value', () {
    expect(caFingerprintOfPem(_caPem), _caFingerprint);
  });

  test('fingerprint survives surrounding text and CRLF line endings', () {
    final messy = 'header\r\n${_caPem.replaceAll('\n', '\r\n')}trailer';
    expect(caFingerprintOfPem(messy), _caFingerprint);
  });

  test('non-certificates have no fingerprint', () {
    for (final bad in [
      '',
      'not a certificate',
      '-----BEGIN CERTIFICATE-----\n!!!\n-----END CERTIFICATE-----',
      '-----BEGIN CERTIFICATE-----\n-----END CERTIFICATE-----',
      '-----BEGIN KEY-----\nAAAA\n-----END KEY-----',
    ]) {
      expect(caFingerprintOfPem(bad), isNull, reason: bad);
    }
  });
}
