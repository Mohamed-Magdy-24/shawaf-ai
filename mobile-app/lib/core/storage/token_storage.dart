// Session tokens stay in process memory, never browser local/session storage.
abstract class ITokenStorage {
 Future<void> saveTokens({required String accessToken,String? refreshToken});
 Future<String?> getAccessToken(); Future<String?> getRefreshToken(); Future<void> clearTokens();
}
class TokenStorage implements ITokenStorage {
 String? _access,_refresh;
 TokenStorage([Object? ignored]);
 Future<void> saveTokens({required String accessToken,String? refreshToken}) async {_access=accessToken;_refresh=refreshToken;}
 Future<String?> getAccessToken() async=>_access;
 Future<String?> getRefreshToken() async=>_refresh;
 Future<void> clearTokens() async{_access=null;_refresh=null;}
}
