import 'dart:async';
import 'dart:convert';
import 'export/export_stub.dart'
    if (dart.library.io) 'export/export_io.dart'
    if (dart.library.html) 'export/export_web.dart' as export_file;
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../core/config/app_config.dart';
import '../models/models.dart';
import '../core/errors/exceptions.dart';

part 'api_service_people.dart';
part 'api_service_reports.dart';
part 'api_service_socket.dart';

/// Shared state and request headers; the endpoint groups are mixins in the part files.
abstract class _ApiCore {
  final String? _baseUrlOverride;
  final String? _wsUrlOverride;
  String get baseUrl => _baseUrlOverride ?? AppConfig.apiBaseUrl;
  String get wsUrl => _wsUrlOverride ?? AppConfig.wsBaseUrl;
  final http.Client _client;

  String? _authToken;
  String? get authToken => _authToken;
  String? _refreshToken;
  String? get refreshToken => _refreshToken;

  _ApiCore({
    String? baseUrl,
    String? wsUrl,
    http.Client? client,
  })  : _baseUrlOverride = baseUrl,
        _wsUrlOverride = wsUrl,
        _client = client ?? http.Client();

  void setAuthToken(String? token) {
    _authToken = token;
  }

  void setRefreshToken(String? token) {
    _refreshToken = token;
  }

  Map<String, String> _headers([Map<String, String>? extra]) {
    final headers = <String, String>{
      'Content-Type': 'application/json',
      'Accept': 'application/json',
    };
    if (_authToken != null && _authToken!.isNotEmpty) {
      headers['Authorization'] = 'Bearer $_authToken';
    }
    if (extra != null) {
      headers.addAll(extra);
    }
    return headers;
  }

  /// ADR-017: Mint single-use short-lived WebSocket ticket from server.
  Future<String> requestWsTicket(String siteId);
}

class ApiService extends _ApiCore with _ApiPeople, _ApiReports, _ApiSocket {
  ApiService({super.baseUrl, super.wsUrl, super.client});

  Future<Map<String, dynamic>> login(String username, String password) async {
    final uri = Uri.parse('$baseUrl/api/v1/auth/login');
    final response = await _client
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'username': username.trim(), 'password': password}),
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      _authToken = data['token'] as String? ??
          (data['data'] != null ? data['data']['token'] as String? : null);
      _refreshToken = data['refresh_token'] as String? ??
          (data['data'] != null
              ? data['data']['refresh_token'] as String?
              : null);
      return data;
    } else {
      if (response.statusCode == 401) {
        throw const AuthException(
            'Username or password is incorrect. Check both and try again.');
      }
      if (response.statusCode == 403) {
        throw const AuthException(
            'This account is disabled. Contact your IT admin.');
      }
      throw AuthException(friendlyHttpError(response.statusCode));
    }
  }

  Future<void> logout() async {
    if (_authToken != null && _authToken!.isNotEmpty) {
      try {
        final uri = Uri.parse('$baseUrl/api/v1/auth/logout');
        await _client
            .post(uri, headers: _headers())
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }
    _authToken = null;
    _refreshToken = null;
  }

  Future<String?> refreshAuthToken() async {
    if (_refreshToken == null || _refreshToken!.isEmpty) return null;
    try {
      final uri = Uri.parse('$baseUrl/api/v1/auth/refresh');
      final response = await _client
          .post(
            uri,
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'refresh_token': _refreshToken}),
          )
          .timeout(const Duration(seconds: 5));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final newToken = data['token'] as String? ??
            (data['data'] != null ? data['data']['token'] as String? : null);
        if (newToken != null && newToken.isNotEmpty) {
          _authToken = newToken;
          return newToken;
        }
      }
    } catch (_) {}
    return null;
  }

  Future<Site> createSite(Map<String, dynamic> payload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites');
    final response = await _client
        .post(uri, headers: _headers(), body: jsonEncode(payload))
        .timeout(const Duration(seconds: 5));
    if (response.statusCode == 201) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return Site.fromJson(data['data'] as Map<String, dynamic>);
    }
    String? serverMessage;
    try {
      final body = jsonDecode(response.body);
      final error = body is Map<String, dynamic> ? body['error'] : null;
      if (error is Map<String, dynamic> && error['message'] is String) {
        serverMessage = error['message'] as String;
      }
    } catch (_) {}
    throw Exception(serverMessage ?? friendlyHttpError(response.statusCode));
  }

  Future<List<Site>> getSites() async {
    final uri = Uri.parse('$baseUrl/api/v1/sites');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final list = (data['sites'] as List? ?? [])
          .map((x) => Site.fromJson(x as Map<String, dynamic>))
          .toList();
      return list;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<List<Camera>> getCameras(String siteId) async {
    // Queries GET /api/v1/sites/{site_id}/cameras
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final list = (data['cameras'] as List? ?? [])
          .map((x) => Camera.fromJson(x as Map<String, dynamic>))
          .toList();
      return list;
    } else {
      // Fallback endpoint if legacy query param was used
      final legacyUri = Uri.parse('$baseUrl/api/v1/cameras?site_id=$siteId');
      final legacyRes = await _client
          .get(legacyUri, headers: _headers())
          .timeout(const Duration(seconds: 5));
      if (legacyRes.statusCode == 200) {
        final data = jsonDecode(legacyRes.body) as Map<String, dynamic>;
        return (data['cameras'] as List? ?? [])
            .map((x) => Camera.fromJson(x as Map<String, dynamic>))
            .toList();
      }
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<Camera> registerCamera(
      String siteId, Map<String, dynamic> cameraPayload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(cameraPayload),
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 201) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return Camera.fromJson(data['camera'] as Map<String, dynamic>);
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<List<Zone>> getZones(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/zones?site_id=$siteId');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final list = (data['zones'] as List? ?? [])
          .map((x) => Zone.fromJson(x as Map<String, dynamic>))
          .toList();
      return list;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/alerts/inbox?site_id=$siteId');
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final list = (data['alerts'] as List? ?? [])
          .map((x) => SurveillanceEvent.fromJson(x as Map<String, dynamic>))
          .toList();
      return list;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// FR-ALT-008: Transition workflow state.
  /// Mandates note length >= 10 when dismissing an incident.
  Future<bool> executeAlertAction(
      String siteId, String eventId, String action, String note) async {
    final cleanAction = action.toUpperCase().trim();
    final cleanNote = note.trim();

    if (cleanAction == 'DISMISS' && cleanNote.length < 10) {
      throw ArgumentError(
          'FR-ALT-008: Mandatory audit note required for dismissal (minimum 10 characters)');
    }

    final uri = Uri.parse('$baseUrl/api/v1/alerts/actions');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({
            'site_id': siteId,
            'event_id': eventId,
            'action': cleanAction,
            'note': cleanNote,
          }),
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return true;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// D-011: WebRTC SDP proxy exchange through edged Zero-Trust proxy (ADR-012).
  /// Targets RESTful POST /api/v1/sites/{site_id}/cameras/{camera_id}/webrtc with fallback to /api/v1/webrtc/sdp.
  Future<Map<String, dynamic>> requestWebRTCSdp(
      String siteId, String cameraId, String offerSdp,
      {String streamProfile = 'main'}) async {
    // 1. Primary site-scoped proxy endpoint
    try {
      final uri =
          Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras/$cameraId/webrtc');
      final response = await _client
          .post(
            uri,
            headers: _headers(),
            body: jsonEncode({
              'sdp': offerSdp,
              'stream': streamProfile,
            }),
          )
          .timeout(const Duration(seconds: 8));

      if (response.statusCode == 200) {
        return jsonDecode(response.body) as Map<String, dynamic>;
      } else if (response.statusCode == 403) {
        throw const ForbiddenException(
            'Your account cannot view this video. Contact your IT admin.');
      }
    } catch (e) {
      if (e is ForbiddenException) rethrow;
      // Fall through to legacy endpoint fallback
    }

    // 2. Legacy root proxy endpoint fallback
    final fallbackUri = Uri.parse('$baseUrl/api/v1/webrtc/sdp');
    final response = await _client
        .post(
          fallbackUri,
          headers: _headers(),
          body: jsonEncode({
            'site_id': siteId,
            'camera_id': cameraId,
            'sdp': offerSdp,
            'stream': streamProfile,
          }),
        )
        .timeout(const Duration(seconds: 8));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else if (response.statusCode == 403) {
      throw const ForbiddenException(
          'Your account cannot view this video. Contact your IT admin.');
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// Ask a camera which streams it offers over ONVIF.
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras/onvif-discover');
    final response = await _client
        .post(uri, headers: _headers(), body: jsonEncode(payload))
        .timeout(const Duration(seconds: 20));
    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      return decoded['data'] is Map<String, dynamic> ? decoded['data'] as Map<String, dynamic> : decoded;
    }
    throw Exception(friendlyHttpError(response.statusCode));
  }

  /// Probe camera RTSP connection and latency
  Future<Map<String, dynamic>> testCameraConnection(
      String siteId, Map<String, dynamic> probePayload) async {
    final uri =
        Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras/test-connection');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(probePayload),
        )
        .timeout(const Duration(seconds: 20));

    if (response.statusCode == 200) {
      final decoded = jsonDecode(response.body) as Map<String, dynamic>;
      return decoded['data'] is Map<String, dynamic>
          ? decoded['data'] as Map<String, dynamic>
          : decoded;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// ADR-017: Mint single-use short-lived WebSocket ticket from server
  @override
  Future<String> requestWsTicket(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/ws-ticket');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode({}),
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      final body = jsonDecode(response.body);
      final ticket = body['ticket'] ?? body['data']?['ticket'];
      if (ticket != null && ticket is String) {
        return ticket;
      }
      throw Exception('Malformed ws-ticket response: missing ticket field');
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }

  /// Analytics & Dashboard live metrics
  Future<Map<String, dynamic>> getAnalyticsDashboard(String siteId,
      {String? range, String? startDate, String? endDate}) async {
    final queryParams = <String, String>{'site_id': siteId};
    if (range != null && range.isNotEmpty) queryParams['range'] = range;
    if (startDate != null && startDate.isNotEmpty) {
      queryParams['start_date'] = startDate;
    }
    if (endDate != null && endDate.isNotEmpty) {
      queryParams['end_date'] = endDate;
    }

    final uri = Uri.parse('$baseUrl/api/v1/analytics/dashboard')
        .replace(queryParameters: queryParams);
    final response = await _client
        .get(uri, headers: _headers())
        .timeout(const Duration(seconds: 8));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception(friendlyHttpError(response.statusCode));
    }
  }
}
