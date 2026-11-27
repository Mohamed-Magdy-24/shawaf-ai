import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/config/app_config.dart';

void main() {
  test('https web page uses its own origin for the API', () {
    expect(
        AppConfig.sameOriginServer(
            Uri.parse('https://192.168.1.20:8443/#/login'),
            web: true,
            defined: ''),
        'https://192.168.1.20:8443');
  });
  test('plain http page keeps the old default', () {
    expect(
        AppConfig.sameOriginServer(Uri.parse('http://localhost:3000/'),
            web: true, defined: ''),
        isNull);
  });
  test('native app never uses the page origin', () {
    expect(
        AppConfig.sameOriginServer(Uri.parse('https://x.test/'),
            web: false, defined: ''),
        isNull);
  });
  test('an explicit API_BASE_URL build wins', () {
    expect(
        AppConfig.sameOriginServer(Uri.parse('https://x.test/'),
            web: true, defined: 'http://a:1'),
        isNull);
  });
}
