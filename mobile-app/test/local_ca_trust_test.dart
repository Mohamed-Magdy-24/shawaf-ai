import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shawaf_ai_mobile/core/network/trust/local_ca.dart';

/// The same throwaway CA as ca_fingerprint_test.dart (made by `edged gen-local-ca`),
/// with its openssl-verified fingerprint.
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
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await forgetLocalCa();
  });

  test('a certificate is trusted only with its own confirmed fingerprint',
      () async {
    expect(caFingerprintOf(_caPem), _caFingerprint);
    final problem = await trustCaPem(_caPem,
        confirmedFingerprint: 'AA:BB:CC');
    expect(problem, isNotNull);
    expect(localCaTrusted, isFalse);
    expect(localCaFingerprint, isNull);
  });

  test('the confirmed certificate is installed, fingerprinted and removable',
      () async {
    expect(await trustCaPem(_caPem, confirmedFingerprint: _caFingerprint),
        isNull);
    expect(localCaTrusted, isTrue);
    expect(localCaFingerprint, _caFingerprint);

    // A fresh start re-derives the same pinned state from storage.
    await installLocalCaTrust();
    expect(localCaTrusted, isTrue);
    expect(localCaFingerprint, _caFingerprint);

    await forgetLocalCa();
    expect(localCaTrusted, isFalse);
    expect(localCaFingerprint, isNull);
  });

  test('non-certificate files are refused', () async {
    expect(await trustCaPem('hello', confirmedFingerprint: 'x'), isNotNull);
    expect(localCaTrusted, isFalse);
  });
}
