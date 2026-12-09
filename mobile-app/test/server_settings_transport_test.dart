import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shawaf_ai_mobile/core/config/app_config.dart';
import 'package:shawaf_ai_mobile/core/config/server_settings.dart';

String? n(String input, {bool caPinned = false, bool allowCleartext = true}) =>
    ServerSettings.normalizeTransport(input,
        caPinned: caPinned, allowCleartext: allowCleartext);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() {
    AppConfig.setServer(null);
    ServerSettings.setCaPinned(false);
    ServerSettings.allowCleartext = true;
  });

  test('defaults keep the historical behaviour', () {
    expect(n('192.168.1.20:8080'), 'http://192.168.1.20:8080');
    expect(n('10.10.10.199'), 'https://10.10.10.199:8443');
    expect(n('http://10.0.0.5'), 'http://10.0.0.5');
  });

  test('a pinned certificate makes a bare host:port mean https', () {
    expect(n('192.168.1.20:8444', caPinned: true), 'https://192.168.1.20:8444');
    expect(n('192.168.1.20:8080', caPinned: true), 'https://192.168.1.20:8080');
    // An explicitly typed http address stays available as the fallback while
    // cleartext is allowed.
    expect(n('http://192.168.1.20:8080', caPinned: true),
        'http://192.168.1.20:8080');
  });

  test('turning cleartext off refuses http and upgrades bare addresses', () {
    expect(n('192.168.1.20:8080', allowCleartext: false),
        'https://192.168.1.20:8080');
    expect(n('http://192.168.1.20:8080', allowCleartext: false), isNull);
    expect(n('http://192.168.1.20:8080', caPinned: true, allowCleartext: false),
        isNull);
    expect(n('https://192.168.1.20:8444', allowCleartext: false),
        'https://192.168.1.20:8444');
    // A server on the same device is not a LAN exposure and keeps working.
    expect(n('http://127.0.0.1:8080', allowCleartext: false),
        'http://127.0.0.1:8080');
    expect(n('http://localhost:8080', allowCleartext: false),
        'http://localhost:8080');
  });

  test('the cleartext choice persists and a pinned start re-reads it',
      () async {
    SharedPreferences.setMockInitialValues({});
    await ServerSettings.saveAllowCleartext(false);
    expect(ServerSettings.allowCleartext, isFalse);
    await ServerSettings.load(caPinned: true);
    expect(ServerSettings.allowCleartext, isFalse);
    expect(ServerSettings.caPinned, isTrue);
    await ServerSettings.saveAllowCleartext(true);
    await ServerSettings.load();
    expect(ServerSettings.allowCleartext, isTrue);
    expect(ServerSettings.caPinned, isFalse);
  });
}
