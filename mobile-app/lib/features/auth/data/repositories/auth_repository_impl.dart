import 'package:get_it/get_it.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/storage/token_storage.dart';
import '../../../../services/api_service.dart';
import '../../domain/repositories/auth_repository.dart';

class AuthRepositoryImpl implements IAuthRepository {
  final IApiClient _apiClient;
  final ITokenStorage? _tokenStorage;

  AuthRepositoryImpl({
    required IApiClient apiClient,
    ITokenStorage? tokenStorage,
  })  : _apiClient = apiClient,
        _tokenStorage = tokenStorage;

  @override
  String? get currentToken => _apiClient.authToken;

  @override
  Future<String?> restoreSession() async {
    if (_tokenStorage == null) return null;
    final accessToken = await _tokenStorage?.getAccessToken();
    final refreshToken = await _tokenStorage?.getRefreshToken();

    if ((accessToken == null || accessToken.isEmpty) && refreshToken != null && refreshToken.isNotEmpty) {
      // A remembered browser has only the refresh token: trade it for a fresh access token.
      _apiClient.setRefreshToken(refreshToken);
      if (await _apiClient.refreshAuthToken()) {
        final fresh = _apiClient.authToken;
        if (GetIt.instance.isRegistered<ApiService>()) {
          final api = GetIt.instance<ApiService>();
          api.setAuthToken(fresh);
          api.setRefreshToken(_apiClient.refreshToken ?? refreshToken);
        }
        await _tokenStorage?.saveTokens(accessToken: fresh ?? '', refreshToken: _apiClient.refreshToken ?? refreshToken);
        return fresh;
      }
      await _tokenStorage?.clearTokens();
      return null;
    }
    if (accessToken != null && accessToken.isNotEmpty) {
      _apiClient.setAuthToken(accessToken);
      _apiClient.setRefreshToken(refreshToken);
      if (GetIt.instance.isRegistered<ApiService>()) {
        final api = GetIt.instance<ApiService>();
        api.setAuthToken(accessToken);
        api.setRefreshToken(refreshToken);
      }
      return accessToken;
    }
    return null;
  }

  @override
  Future<Map<String, dynamic>> login(String username, String password) async {
    final response = await _apiClient.post('/api/v1/auth/login', body: {
      'username': username,
      'password': password,
    });
    if (response is Map<String, dynamic>) {
      final token = response['token'] as String? ?? (response['data'] != null ? response['data']['token'] as String? : null);
      final refreshToken = response['refresh_token'] as String? ?? (response['data'] != null ? response['data']['refresh_token'] as String? : null);
      if (token != null) {
        _apiClient.setAuthToken(token);
        _apiClient.setRefreshToken(refreshToken);
        if (_tokenStorage != null) {
          await _tokenStorage?.saveTokens(accessToken: token, refreshToken: refreshToken);
        }
        if (GetIt.instance.isRegistered<ApiService>()) {
          final api = GetIt.instance<ApiService>();
          api.setAuthToken(token);
          api.setRefreshToken(refreshToken);
        }
      }
      return response;
    }
    throw Exception('Invalid server response format for login');
  }

  @override
  void logout() {
    if (_apiClient.authToken != null) {
      try {
        _apiClient.post('/api/v1/auth/logout');
      } catch (_) {}
    }
    _tokenStorage?.clearTokens();
    _apiClient.setAuthToken(null);
    _apiClient.setRefreshToken(null);
    if (GetIt.instance.isRegistered<ApiService>()) {
      GetIt.instance<ApiService>().logout();
    }
  }
}
