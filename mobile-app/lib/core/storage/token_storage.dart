import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'remembered_login.dart';
// Web: session tokens stay in process memory. Only when the person ticks Remember me, the single-use refresh
// token is also kept in this browser's storage (see RememberedLogin). Mobile: device keystore.
abstract class ITokenStorage {
 Future<void> saveTokens({required String accessToken,String? refreshToken});
 Future<String?> getAccessToken(); Future<String?> getRefreshToken(); Future<void> clearTokens();
}
class TokenStorage implements ITokenStorage {
 String? _access,_refresh;
 TokenStorage([Object? ignored]);
 @override
  Future<void> saveTokens({required String accessToken,String? refreshToken}) async {_access=accessToken;_refresh=refreshToken;await RememberedLogin.saveRefresh(refreshToken);}
 @override
  Future<String?> getAccessToken() async=>_access;
 @override
  Future<String?> getRefreshToken() async=>_refresh ?? await RememberedLogin.refreshToken();
 @override
  Future<void> clearTokens() async{_access=null;_refresh=null;await RememberedLogin.clearSession();}
}

/// Phone and tablet builds keep the session in the device keystore (Android Keystore / iOS Keychain),
/// so the operator stays signed in across app restarts. The web build never uses this.
class SecureTokenStorage implements ITokenStorage {
  static const _accessKey = 'shawaf_access_token';
  static const _refreshKey = 'shawaf_refresh_token';
  final FlutterSecureStorage _store;
  SecureTokenStorage([FlutterSecureStorage? store])
      : _store = store ?? const FlutterSecureStorage(aOptions: AndroidOptions(encryptedSharedPreferences: true));

  @override
  Future<void> saveTokens({required String accessToken, String? refreshToken}) async {
    await _store.write(key: _accessKey, value: accessToken);
    if (refreshToken == null) {
      await _store.delete(key: _refreshKey);
    } else {
      await _store.write(key: _refreshKey, value: refreshToken);
    }
  }

  @override
  Future<String?> getAccessToken() => _store.read(key: _accessKey);
  @override
  Future<String?> getRefreshToken() => _store.read(key: _refreshKey);
  @override
  Future<void> clearTokens() async {
    await _store.delete(key: _accessKey);
    await _store.delete(key: _refreshKey);
  }
}
