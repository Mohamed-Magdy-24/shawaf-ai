import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../config/app_config.dart';
import '../errors/exceptions.dart';
import '../storage/token_storage.dart';

abstract class IApiClient {
  void setAuthToken(String? token);
  String? get authToken;
  void setRefreshToken(String? token);
  String? get refreshToken;
  Future<bool> refreshAuthToken();
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams});

  /// Like [get], but returns the decoded response document whole: no
  /// `data` or resource-key unwrapping. For the payloads that are documents
  /// in their own right — the report and analytics reads whose top-level
  /// keys (a zone-activity document's `zones` rows, a violations document's
  /// `violations` list) are part of the document, not the document itself.
  /// These are the reads the legacy transport served whole; error
  /// mapping and the 401 refresh are identical to [get].
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams});
  Future<dynamic> post(String endpoint, {dynamic body});
  Future<dynamic> put(String endpoint, {dynamic body});
  Future<dynamic> patch(String endpoint, {dynamic body});
  Future<dynamic> delete(String endpoint);
}

class ApiClient implements IApiClient {
  final String? _baseUrlOverride;
  String get baseUrl => _baseUrlOverride ?? AppConfig.apiBaseUrl;
  final http.Client _httpClient;
  final ITokenStorage? _tokenStorage;
  String? _authToken;
  String? _refreshToken;
  Completer<bool>? _refreshCompleter;

  ApiClient({
    String? baseUrl,
    http.Client? httpClient,
    ITokenStorage? tokenStorage,
  })  : _baseUrlOverride = baseUrl,
        _httpClient = httpClient ?? http.Client(),
        _tokenStorage = tokenStorage;

  @override
  void setAuthToken(String? token) {
    _authToken = token;
  }

  @override
  String? get authToken => _authToken;

  @override
  void setRefreshToken(String? token) {
    _refreshToken = token;
  }

  @override
  String? get refreshToken => _refreshToken;

  @override
  Future<bool> refreshAuthToken() async {
    if (_refreshToken == null || _refreshToken!.isEmpty) return false;
    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<bool>();
    _refreshCompleter = completer;

    try {
      final uri = _buildUri('/api/v1/auth/refresh');
      final response = await _httpClient
          .post(
            uri,
            headers: {
              'Content-Type': 'application/json',
              'Accept': 'application/json'
            },
            body: jsonEncode({'refresh_token': _refreshToken}),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final decoded = jsonDecode(response.body);
        final newToken = decoded is Map<String, dynamic>
            ? (decoded['token'] as String? ??
                (decoded['data'] != null
                    ? decoded['data']['token'] as String?
                    : null))
            : null;
        // Refresh tokens are single use: keep the new one the server sent.
        final newRefresh = decoded is Map<String, dynamic>
            ? (decoded['refresh_token'] as String? ??
                (decoded['data'] != null
                    ? decoded['data']['refresh_token'] as String?
                    : null))
            : null;
        if (newToken != null && newToken.isNotEmpty) {
          _authToken = newToken;
          if (newRefresh != null && newRefresh.isNotEmpty) {
            _refreshToken = newRefresh;
          }
          if (_tokenStorage != null) {
            await _tokenStorage?.saveTokens(
                accessToken: newToken, refreshToken: _refreshToken);
          }
          completer.complete(true);
          return true;
        }
      }
      completer.complete(false);
      return false;
    } catch (_) {
      completer.complete(false);
      return false;
    } finally {
      _refreshCompleter = null;
    }
  }

  Map<String, String> _buildHeaders() {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (_authToken != null && _authToken!.isNotEmpty) {
      headers['Authorization'] = 'Bearer $_authToken';
    }
    return headers;
  }

  Uri _buildUri(String endpoint, [Map<String, String>? queryParams]) {
    final cleanEndpoint = endpoint.startsWith('/') ? endpoint : '/$endpoint';
    final fullUrl = '$baseUrl$cleanEndpoint';
    final uri = Uri.parse(fullUrl);
    if (queryParams != null && queryParams.isNotEmpty) {
      return uri.replace(queryParameters: queryParams);
    }
    return uri;
  }

  @override
  Future<dynamic> get(String endpoint,
      {Map<String, String>? queryParams}) async {
    try {
      final uri = _buildUri(endpoint, queryParams);
      var response = await _httpClient
          .get(uri, headers: _buildHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .get(uri, headers: _buildHeaders())
              .timeout(const Duration(seconds: 8));
        }
      }
      return _processResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  @override
  Future<dynamic> getRaw(String endpoint,
      {Map<String, String>? queryParams}) async {
    try {
      final uri = _buildUri(endpoint, queryParams);
      var response = await _httpClient
          .get(uri, headers: _buildHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .get(uri, headers: _buildHeaders())
              .timeout(const Duration(seconds: 8));
        }
      }
      return _processRawResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  /// [_processResponse] without the unwrapping: a successful body is
  /// decoded and returned exactly as sent. Error mapping is identical.
  dynamic _processRawResponse(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) return null;
      try {
        return jsonDecode(response.body);
      } catch (_) {
        return response.body;
      }
    } else if (response.statusCode == 401) {
      throw const AuthException('Session expired or unauthorized credentials');
    } else if (response.statusCode == 403) {
      // The server's own refusal reason (e.g. admin-only clean) must reach
      // the operator; the generic policy text is only the fallback.
      throw ForbiddenException(_serverMessage(response) ??
          'Access denied by system governance policy');
    } else {
      throw ServerException(
        _serverMessage(response) ?? friendlyHttpError(response.statusCode),
        response.statusCode,
      );
    }
  }

  @override
  Future<dynamic> post(String endpoint, {dynamic body}) async {
    try {
      final uri = _buildUri(endpoint);
      final encodedBody =
          body is String ? body : (body != null ? jsonEncode(body) : null);
      var response = await _httpClient
          .post(uri, headers: _buildHeaders(), body: encodedBody)
          .timeout(Duration(
              seconds: endpoint.endsWith('/test-connection') ? 20 : 12));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .post(uri, headers: _buildHeaders(), body: encodedBody)
              .timeout(Duration(
                  seconds: endpoint.endsWith('/test-connection') ? 20 : 12));
        }
      }
      return _processResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  @override
  Future<dynamic> put(String endpoint, {dynamic body}) async {
    try {
      final uri = _buildUri(endpoint);
      final encodedBody =
          body is String ? body : (body != null ? jsonEncode(body) : null);
      var response = await _httpClient
          .put(uri, headers: _buildHeaders(), body: encodedBody)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .put(uri, headers: _buildHeaders(), body: encodedBody)
              .timeout(const Duration(seconds: 8));
        }
      }
      return _processResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  @override
  Future<dynamic> patch(String endpoint, {dynamic body}) async {
    try {
      final uri = _buildUri(endpoint);
      final encodedBody =
          body is String ? body : (body != null ? jsonEncode(body) : null);
      var response = await _httpClient
          .patch(uri, headers: _buildHeaders(), body: encodedBody)
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .patch(uri, headers: _buildHeaders(), body: encodedBody)
              .timeout(const Duration(seconds: 8));
        }
      }
      return _processResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  @override
  Future<dynamic> delete(String endpoint) async {
    try {
      final uri = _buildUri(endpoint);
      var response = await _httpClient
          .delete(uri, headers: _buildHeaders())
          .timeout(const Duration(seconds: 8));
      if (response.statusCode == 401 &&
          _refreshToken != null &&
          !endpoint.contains('/auth/')) {
        final refreshed = await refreshAuthToken();
        if (refreshed) {
          response = await _httpClient
              .delete(uri, headers: _buildHeaders())
              .timeout(const Duration(seconds: 8));
        }
      }
      return _processResponse(response);
    } on http.ClientException catch (e) {
      throw NetworkException(
          'Network error connecting to $baseUrl: ${e.message}');
    } on TimeoutException {
      throw const NetworkException(
          'Request timed out connecting to backend server');
    }
  }

  dynamic _processResponse(http.Response response) {
    if (response.statusCode >= 200 && response.statusCode < 300) {
      if (response.body.isEmpty) return null;
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map<String, dynamic>) {
          if (decoded.containsKey('data')) {
            return decoded['data'];
          }
          if (decoded.containsKey('model_loaded')) return decoded;
          // Report payloads (gate counts, response stats) carry a
          // `cameras` breakdown next to their totals; they are not a bare
          // camera list, so they must reach the caller whole.
          if (decoded.containsKey('available') &&
              decoded.containsKey('days')) {
            return decoded;
          }
          const resourceKeys = [
            'sites',
            'cameras',
            'zones',
            'employees',
            'events',
            'alerts',
            'nvrs',
            'presence',
          ];
          for (final key in resourceKeys) {
            if (decoded.containsKey(key)) {
              return decoded[key];
            }
          }
        }
        return decoded;
      } catch (_) {
        return response.body;
      }
    } else if (response.statusCode == 401) {
      throw const AuthException('Session expired or unauthorized credentials');
    } else if (response.statusCode == 403) {
      // The server's own refusal reason (e.g. admin-only clean) must reach
      // the operator; the generic policy text is only the fallback.
      throw ForbiddenException(_serverMessage(response) ??
          'Access denied by system governance policy');
    } else {
      throw ServerException(
        _serverMessage(response) ?? friendlyHttpError(response.statusCode),
        response.statusCode,
      );
    }
  }

  /// The server's own explanation for a rejected request (4xx only), e.g.
  /// "fps_target is required: a whole number from 1 to 60". 5xx stay generic.
  String? _serverMessage(http.Response response) {
    if (response.statusCode < 400 || response.statusCode >= 500) return null;
    try {
      final body = jsonDecode(response.body);
      if (body is Map<String, dynamic>) {
        final err = body['error'];
        if (err is String && err.trim().isNotEmpty) return err.trim();
        if (err is Map<String, dynamic>) {
          final m = err['message'];
          if (m is String && m.trim().isNotEmpty) return m.trim();
        }
        final m = body['message'];
        if (m is String && m.trim().isNotEmpty) return m.trim();
      }
    } catch (_) {}
    return null;
  }
}
