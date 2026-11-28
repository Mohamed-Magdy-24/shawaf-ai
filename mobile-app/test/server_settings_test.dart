import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shawaf_ai_mobile/core/config/app_config.dart';
import 'package:shawaf_ai_mobile/core/config/server_settings.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => AppConfig.setServer(null));

  test('normalize accepts host, host:port and full URLs', () {
    expect(ServerSettings.normalize('192.168.1.20:8080'),
        'http://192.168.1.20:8080');
    expect(ServerSettings.normalize(' https://shawaf.local/ '),
        'https://shawaf.local');
    expect(ServerSettings.normalize('http://10.0.0.5'), 'http://10.0.0.5');
    // A bare address with no port is the secure console the PC serves, not http on port 80.
    expect(ServerSettings.normalize('10.10.10.199'), 'https://10.10.10.199:${ServerSettings.secureProxyPort}');
    expect(ServerSettings.normalize('https://10.10.10.199:8443'), 'https://10.10.10.199:8443');
  });

  test('normalize rejects things that are not a server address', () {
    for (final bad in [
      '',
      '  ',
      'ftp://x',
      'http://a/b',
      'http://u:p@host',
      'http://h?x=1',
      'http://'
    ]) {
      expect(ServerSettings.normalize(bad), isNull, reason: bad);
    }
  });

  test(
      'saved address is stored, applied to clients at runtime and survives a restart',
      () async {
    SharedPreferences.setMockInitialValues({});
    final client = ApiClient();
    expect(client.baseUrl, AppConfig.apiBaseUrl);
    expect(await ServerSettings.save('192.168.1.20:8080'), isTrue);
    expect(client.baseUrl, 'http://192.168.1.20:8080');
    expect(AppConfig.wsBaseUrl, 'ws://192.168.1.20:8080/api/v1/ws');
    AppConfig.setServer(null); // simulate a fresh process
    await ServerSettings.load();
    expect(AppConfig.apiBaseUrl, 'http://192.168.1.20:8080');
    expect(await ServerSettings.save('nonsense://'), isFalse);
    expect(AppConfig.apiBaseUrl, 'http://192.168.1.20:8080');
  });
}
