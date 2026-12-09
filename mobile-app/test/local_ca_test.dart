import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shawaf_ai_mobile/core/network/trust/local_ca.dart';

// A throwaway test authority. It is public and has no use outside this test.
const _pem = '''-----BEGIN CERTIFICATE-----
MIIDFzCCAf+gAwIBAgIUP5F0Tlw8e7uoWoS3LzswWQAh+/4wDQYJKoZIhvcNAQEL
BQAwGjEYMBYGA1UEAwwPVGVzdCBMb2NhbCBSb290MCAXDTI2MTEyODExMzAwMFoY
DzIxMjYxMTA0MTEzMDAwWjAaMRgwFgYDVQQDDA9UZXN0IExvY2FsIFJvb3QwggEi
MA0GCSqGSIb3DQEBAQUAA4IBDwAwggEKAoIBAQDggOFNUQW1Mpom2Lk8mdIyhaao
FZ9ey2Fuk4alr7fgICtEPTIYkUVWduiptd8niLDVTYBA9Gd9McqwpvEEH4+5tIX6
pVSf72z2I3UUo/+F+gAYmiu2cCZFsiwkhXROn0yF+dyjSBpYevnFkVkyCTgU4o/P
rVTbijCcMPC6vZxxMeYXhotSqh/CBotaTcbi4WWSkxXXMlXE1F6BZWWkPyHu3JWr
QKNBP63prX3rY1crVNmHKwhYW3LwbAR49elPw7w3OMDcOm3GgQnJ98jnmzcizDJV
acCk7au0xZqzF6UN6HO6TeaSh0P969mlw8YGiHhkEP65sg5JMYbpBoJOeDCzAgMB
AAGjUzBRMB0GA1UdDgQWBBSKgtLEyIY2kvUGvj60CkaHie8aPDAfBgNVHSMEGDAW
gBSKgtLEyIY2kvUGvj60CkaHie8aPDAPBgNVHRMBAf8EBTADAQH/MA0GCSqGSIb3
DQEBCwUAA4IBAQBTPN5/vVL/wuPrA1G3LNmWRgJ/aSzG/nxirLonon46adX0kZOS
pTVj4Xv/AckgvWkNeUgodoBb81IdSnfFIXxZZVO5nX2Ea2N/WzrLZSyShe0jVKIQ
tJjqwT3AdKvoKOwS4b9GnJ824AZHV7S4Vymb6diweYcI2mdnlFUb+yOm0aIYcYT4
U03SMACbdqOcp6BN+VFQ3PbaOVi1E+uOASFTDJXrvxvPc9qWXyXTH7Mwqi9IL2iV
045CPWehtm3WIwOKPc9TGKXf8WrKXzcs4ocvMes7fQMGUW5/6wamFTbF/8qz/00c
c0c7DSqM9tcuDy8U2rUbMkpw6aScPpQ5shBc
-----END CERTIFICATE-----
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('a real certificate authority is accepted, saved and applied', () async {
    expect(await trustCaPem(_pem, confirmedFingerprint: caFingerprintOf(_pem)!), isNull);
    expect(localCaTrusted, isTrue);
    expect((await SharedPreferences.getInstance()).getString('server_ca_pem'), isNotNull);
    await forgetLocalCa();
    expect(localCaTrusted, isFalse);
  });

  test('anything else is refused with a reason and nothing is saved', () async {
    expect(await trustCaPem('hello', confirmedFingerprint: caFingerprintOf(_pem)!), contains('not a certificate'));
    expect(await trustCaPem('-----BEGIN CERTIFICATE-----\nabc\n-----END CERTIFICATE-----', confirmedFingerprint: caFingerprintOf(_pem)!), isNotNull);
    expect(localCaTrusted, isFalse);
    expect((await SharedPreferences.getInstance()).getString('server_ca_pem'), isNull);
  });

  test('a saved authority is loaded again at start', () async {
    await trustCaPem(_pem, confirmedFingerprint: caFingerprintOf(_pem)!);
    await forgetLocalCa();
    SharedPreferences.setMockInitialValues({'server_ca_pem': _pem});
    await installLocalCaTrust();
    expect(localCaTrusted, isTrue);
  });
}
