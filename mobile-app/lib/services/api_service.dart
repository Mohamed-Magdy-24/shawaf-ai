import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:http/http.dart' as http;
import 'package:web_socket_channel/web_socket_channel.dart';
import '../core/config/app_config.dart';
import '../models/models.dart';

class ApiService {
  final String baseUrl;
  final String wsUrl;
  final http.Client _client;

  String? _authToken;
  String? get authToken => _authToken;
  String? _refreshToken;
  String? get refreshToken => _refreshToken;

  ApiService({
    String? baseUrl,
    String? wsUrl,
    http.Client? client,
  })  : baseUrl = baseUrl ?? AppConfig.apiBaseUrl,
        wsUrl = wsUrl ?? AppConfig.wsBaseUrl,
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
      _authToken = data['token'] as String? ?? (data['data'] != null ? data['data']['token'] as String? : null);
      _refreshToken = data['refresh_token'] as String? ?? (data['data'] != null ? data['data']['refresh_token'] as String? : null);
      return data;
    } else {
      throw Exception(
          'Authentication failed (HTTP ${response.statusCode}): ${response.body}');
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
        final newToken = data['token'] as String? ?? (data['data'] != null ? data['data']['token'] as String? : null);
        if (newToken != null && newToken.isNotEmpty) {
          _authToken = newToken;
          return newToken;
        }
      }
    } catch (_) {}
    return null;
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
      throw Exception(
          'Failed to fetch sites (HTTP ${response.statusCode}): ${response.body}');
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
      throw Exception(
          'Failed to fetch cameras for site $siteId (HTTP ${response.statusCode}): ${response.body}');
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
      throw Exception(
          'Failed to register camera (HTTP ${response.statusCode}): ${response.body}');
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
      throw Exception(
          'Failed to fetch zones for site $siteId (HTTP ${response.statusCode}): ${response.body}');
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
      throw Exception(
          'Failed to fetch alerts inbox for site $siteId (HTTP ${response.statusCode}): ${response.body}');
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
      throw Exception(
          'Failed to execute alert action $cleanAction (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// D-011: WebRTC SDP proxy exchange through edged Zero-Trust proxy (ADR-012).
  /// Targets RESTful POST /api/v1/sites/{site_id}/cameras/{camera_id}/webrtc with fallback to /api/v1/webrtc/sdp.
  Future<Map<String, dynamic>> requestWebRTCSdp(
      String siteId, String cameraId, String offerSdp,
      {String streamProfile = 'main'}) async {
    // 1. Primary site-scoped proxy endpoint
    try {
      final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras/$cameraId/webrtc');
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
        throw Exception(
            'D-011: Forbidden - Role unauthorized to access camera WebRTC live feed');
      }
    } catch (e) {
      if (e.toString().contains('Forbidden')) rethrow;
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
      throw Exception(
          'D-011: Forbidden - Role unauthorized to access camera WebRTC live feed');
    } else {
      throw Exception(
          'WebRTC SDP negotiation failed (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Probe camera RTSP connection and latency
  Future<Map<String, dynamic>> testCameraConnection(
      String siteId, Map<String, dynamic> probePayload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/cameras/test-connection');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(probePayload),
        )
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception('RTSP Connection test failed (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// NVR Appliances
  Future<List<NVR>> getNVRs(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/nvrs');
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 5));
    if (response.statusCode == 200) {
      final list = jsonDecode(response.body) as List<dynamic>;
      return list.map((e) => NVR.fromJson(e as Map<String, dynamic>)).toList();
    } else {
      throw Exception('Failed to load NVRs (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  Future<NVR> registerNVR(String siteId, Map<String, dynamic> nvrPayload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/nvrs');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(nvrPayload),
        )
        .timeout(const Duration(seconds: 5));
    if (response.statusCode == 201 || response.statusCode == 200) {
      return NVR.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } else {
      throw Exception('Failed to register NVR (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Personnel & Presence ("Who & Where")
  Future<List<Employee>> getEmployees(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/employees');
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 5));
    if (response.statusCode == 200) {
      final list = jsonDecode(response.body) as List<dynamic>;
      return list.map((e) => Employee.fromJson(e as Map<String, dynamic>)).toList();
    } else {
      throw Exception('Failed to load employees (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  Future<Employee> registerEmployee(String siteId, Map<String, dynamic> empPayload) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/employees');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: jsonEncode(empPayload),
        )
        .timeout(const Duration(seconds: 5));
    if (response.statusCode == 201 || response.statusCode == 200) {
      return Employee.fromJson(jsonDecode(response.body) as Map<String, dynamic>);
    } else {
      throw Exception('Failed to register employee (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  Future<int> importEmployees(String siteId, String csvOrJson) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/employees/import');
    final response = await _client
        .post(
          uri,
          headers: _headers(),
          body: csvOrJson,
        )
        .timeout(const Duration(seconds: 10));
    if (response.statusCode == 200) {
      final map = jsonDecode(response.body) as Map<String, dynamic>;
      return map['imported'] as int? ?? 0;
    } else {
      throw Exception('Failed to import employees (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  Future<List<EmployeePresence>> getEmployeePresence(String siteId) async {
    final uri = Uri.parse('$baseUrl/api/v1/sites/$siteId/presence');
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 5));
    if (response.statusCode == 200) {
      final list = jsonDecode(response.body) as List<dynamic>;
      return list.map((e) => EmployeePresence.fromJson(e as Map<String, dynamic>)).toList();
    } else {
      throw Exception('Failed to load presence radar (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// ADR-017: Mint single-use short-lived WebSocket ticket from server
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
      throw Exception('Failed to request ws-ticket (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Analytics & Dashboard live metrics
  Future<Map<String, dynamic>> getAnalyticsDashboard(String siteId,
      {String? range, String? startDate, String? endDate}) async {
    final queryParams = <String, String>{'site_id': siteId};
    if (range != null && range.isNotEmpty) queryParams['range'] = range;
    if (startDate != null && startDate.isNotEmpty) queryParams['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) queryParams['end_date'] = endDate;

    final uri = Uri.parse('$baseUrl/api/v1/analytics/dashboard').replace(queryParameters: queryParams);
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 8));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception('Failed to load analytics dashboard (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Violations List
  Future<List<Map<String, dynamic>>> getViolations(String siteId,
      {String? status, String? type, String? personId, String? cameraId, String? startDate, String? endDate}) async {
    final queryParams = <String, String>{'site_id': siteId};
    if (status != null && status.isNotEmpty) queryParams['status'] = status;
    if (type != null && type.isNotEmpty) queryParams['type'] = type;
    if (personId != null && personId.isNotEmpty) queryParams['person_id'] = personId;
    if (cameraId != null && cameraId.isNotEmpty) queryParams['camera_id'] = cameraId;
    if (startDate != null && startDate.isNotEmpty) queryParams['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) queryParams['end_date'] = endDate;

    final uri = Uri.parse('$baseUrl/api/v1/violations').replace(queryParameters: queryParams);
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 8));

    if (response.statusCode == 200) {
      final data = jsonDecode(response.body);
      if (data is List) {
        return data.cast<Map<String, dynamic>>();
      } else if (data is Map) {
        if (data['data'] is List) {
          return (data['data'] as List).cast<Map<String, dynamic>>();
        } else if (data['violations'] is List) {
          return (data['violations'] as List).cast<Map<String, dynamic>>();
        }
      }
      return [];
    } else {
      throw Exception('Failed to load violations (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Single Violation Detail
  Future<Map<String, dynamic>> getViolationDetail(String violationId) async {
    final uri = Uri.parse('$baseUrl/api/v1/violations/$violationId');
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception('Failed to load violation detail (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Mutate Violation Workflow State
  Future<Map<String, dynamic>> transitionViolation(String violationId, String action, {String? notes}) async {
    final cleanAction = action.toLowerCase().trim();
    final uri = Uri.parse('$baseUrl/api/v1/violations/$violationId/$cleanAction');
    final response = await _client
        .post(uri, headers: _headers(), body: jsonEncode({'notes': notes ?? ''}))
        .timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception('Failed to transition violation (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Person Profile Dossier
  Future<Map<String, dynamic>> getPersonProfile(String siteId, String personId) async {
    final uri = Uri.parse('$baseUrl/api/v1/persons/$personId?site_id=$siteId');
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 5));

    if (response.statusCode == 200) {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } else {
      throw Exception('Failed to load person profile (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Report Export (CSV or XLSX raw bytes)
  Future<List<int>> downloadReportExport(String siteId, String format, {String? startDate, String? endDate}) async {
    final queryParams = <String, String>{
      'site_id': siteId,
      'format': format.toLowerCase(),
    };
    if (startDate != null && startDate.isNotEmpty) queryParams['start_date'] = startDate;
    if (endDate != null && endDate.isNotEmpty) queryParams['end_date'] = endDate;

    final uri = Uri.parse('$baseUrl/api/v1/reports/export').replace(queryParameters: queryParams);
    final response = await _client.get(uri, headers: _headers()).timeout(const Duration(seconds: 15));

    if (response.statusCode == 200) {
      return response.bodyBytes;
    } else {
      throw Exception('Failed to download report export (HTTP ${response.statusCode}): ${response.body}');
    }
  }

  /// Real File Saving for Desktop/Local Downloads
  Future<String> saveExportFile(String filename, List<int> bytes) async {
    try {
      String downloadsPath;
      if (Platform.isWindows) {
        final profile = Platform.environment['USERPROFILE'] ?? 'C:\\Users\\Default';
        downloadsPath = '$profile\\Downloads';
      } else if (Platform.isLinux || Platform.isMacOS) {
        final home = Platform.environment['HOME'] ?? '.';
        downloadsPath = '$home/Downloads';
      } else {
        downloadsPath = Directory.systemTemp.path;
      }
      final targetDir = Directory(downloadsPath);
      if (!targetDir.existsSync()) {
        targetDir.createSync(recursive: true);
      }
      final separator = Platform.isWindows ? '\\' : '/';
      final filePath = '$downloadsPath$separator$filename';
      final file = File(filePath);
      file.writeAsBytesSync(bytes);
      return file.path;
    } catch (_) {
      final tmpFile = File('${Directory.systemTemp.path}/$filename');
      tmpFile.writeAsBytesSync(bytes);
      return tmpFile.path;
    }
  }

  /// Live roundtrip API latency measurement
  Future<double> measureApiLatency() async {
    final sw = Stopwatch()..start();
    try {
      final uri = Uri.parse('$baseUrl/healthz');
      await _client.get(uri).timeout(const Duration(seconds: 3));
      sw.stop();
      return sw.elapsedMicroseconds / 1000.0;
    } catch (_) {
      sw.stop();
      return 0.0;
    }
  }

  WebSocketChannel? _activeChannel;
  StreamSubscription? _activeSubscription;
  Timer? _reconnectTimer;
  bool _isDisposed = false;
  int _reconnectAttempts = 0;
  String? _activeSiteId;
  Function(SurveillanceEvent)? _activeOnEvent;

  // Injection hooks for testability and verification
  WebSocketChannel Function(Uri uri)? channelFactory;
  Future<String> Function(String siteId)? ticketFetcher;
  void Function(int attempt, Duration delay)? onReconnectScheduled;
  int connectCount = 0;

  WebSocketChannel? get activeChannel => _activeChannel;
  bool get isWebSocketConnected => _activeChannel != null && !_isDisposed;
  int get reconnectAttempts => _reconnectAttempts;

  WebSocketChannel? connectWebSocket(
      String siteId, Function(SurveillanceEvent) onEvent) {
    // One connection per session held by repository
    if (_activeChannel != null && _activeSiteId == siteId && !_isDisposed) {
      return _activeChannel;
    }

    _disconnectInternal(resetState: false);
    _isDisposed = false;
    _activeSiteId = siteId;
    _activeOnEvent = onEvent;
    _reconnectAttempts = 0;

    _establishWebSocketConnection();
    return _activeChannel;
  }

  Future<void> _establishWebSocketConnection() async {
    if (_isDisposed || _activeSiteId == null) return;
    connectCount++;

    try {
      // ORDER 3 / ADR-017: Single short-lived ticket fetched per connect (never pass auth token in query string)
      final String ticket;
      if (ticketFetcher != null) {
        ticket = await ticketFetcher!(_activeSiteId!);
      } else {
        ticket = await requestWsTicket(_activeSiteId!);
      }

      if (_isDisposed) return;

      final wsUri = Uri.parse('$wsUrl?ticket=$ticket');
      final channel = channelFactory != null
          ? channelFactory!(wsUri)
          : WebSocketChannel.connect(wsUri);

      _activeChannel = channel;

      _activeSubscription?.cancel();
      _activeSubscription = channel.stream.listen(
        (message) {
          // On successful message receipt, reset reconnect backoff
          _reconnectAttempts = 0;
          try {
            final data = jsonDecode(message.toString());
            if (data['data'] != null) {
              final event = SurveillanceEvent.fromJson(
                  data['data'] as Map<String, dynamic>);
              if (event.siteId == _activeSiteId) {
                _activeOnEvent?.call(event);
              }
            }
          } catch (_) {}
        },
        onError: (err) {
          _handleWebSocketFailure();
        },
        onDone: () {
          _handleWebSocketFailure();
        },
      );
    } catch (_) {
      _handleWebSocketFailure();
    }
  }

  void _handleWebSocketFailure() {
    if (_isDisposed) return;
    _activeSubscription?.cancel();
    _activeSubscription = null;
    _activeChannel = null;

    _scheduleReconnect();
  }

  void _scheduleReconnect() {
    if (_isDisposed || _activeSiteId == null) return;
    _reconnectTimer?.cancel();

    _reconnectAttempts++;
    // Exponential backoff: 1s, 2s, 4s, 8s, 16s, 32s (capped at 32s)
    final delaySeconds = min(pow(2, _reconnectAttempts - 1).toInt(), 32);
    final delay = Duration(seconds: delaySeconds);

    onReconnectScheduled?.call(_reconnectAttempts, delay);

    _reconnectTimer = Timer(delay, () {
      if (!_isDisposed) {
        _establishWebSocketConnection();
      }
    });
  }

  void _disconnectInternal({bool resetState = true}) {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _activeSubscription?.cancel();
    _activeSubscription = null;
    try {
      _activeChannel?.sink.close();
    } catch (_) {}
    _activeChannel = null;
    if (resetState) {
      _activeSiteId = null;
      _activeOnEvent = null;
      _reconnectAttempts = 0;
    }
  }

  void disconnectWebSocket() {
    _isDisposed = true;
    _disconnectInternal(resetState: true);
  }
}
