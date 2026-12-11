import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/core/storage/token_storage.dart';
import 'package:shawaf_ai_mobile/features/alerts/data/repositories/alert_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/auth/data/repositories/auth_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/cameras/data/repositories/camera_repository_impl.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

/// Core transport coverage: ApiClient (unwrapping get, whole-document
/// getRaw, 401 refresh), token storage, and the repository seams that
/// replaced the legacy transport. Converted from the legacy service tests
/// when that layer was retired; dead-surface cases were dropped, the rest
/// re-pointed at the transports that now serve them.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Models', () {
    test('Models: Site fromJson parses correctly with strict BNF naming', () {
      final json = {
        'id': '11111111-1111-1111-1111-111111111111',
        'code': 'BNF',
        'name': 'BNF',
        'timezone': 'Africa/Cairo',
        'is_active': true,
      };
      final site = Site.fromJson(json);
      expect(site.id, '11111111-1111-1111-1111-111111111111');
      expect(site.code, 'BNF');
      expect(site.name, 'BNF');
      expect(site.isActive, isTrue);
    });

    test('Models: Camera fromJson parses correctly', () {
      final json = {
        'id': 'bnf_cam_01',
        'site_id': '11111111-1111-1111-1111-111111111111',
        'name': 'BNF Camera 01',
        'fps_target': 15,
        'is_active': true,
        'health_status': 'STREAMING',
        'current_fps': 15.0,
        'rtsp_url': 'rtsp://mediamtx:8554/bnf_cam_01',
      };
      final cam = Camera.fromJson(json);
      expect(cam.id, 'bnf_cam_01');
      expect(cam.fpsTarget, 15);
      expect(cam.healthStatus, 'STREAMING');
      expect(cam.currentFPS, 15.0);
    });

    test('Models: SurveillanceEvent fromJson parses correctly and copyWith works', () {
      final json = {
        'id': 'evt-1001',
        'site_id': '11111111-1111-1111-1111-111111111111',
        'camera_id': 'bnf_cam_01',
        'zone_id': 'bnf_zone_restricted_01',
        'event_type': 'ZONE_INTRUSION',
        'severity': 'SEV1',
        'state': 'NEW',
        'confidence': 0.95,
        'track_id': 102,
        'occurred_at': '2026-11-16T12:00:00Z',
        'metadata': {'zone_name': 'Danger Perimeter'},
      };
      final evt = SurveillanceEvent.fromJson(json);
      expect(evt.id, 'evt-1001');
      expect(evt.severity, 'SEV1');
      expect(evt.confidence, 0.95);
      expect(evt.trackId, 102);

      final acknowledged = evt.copyWith(state: 'ACKNOWLEDGED');
      expect(acknowledged.state, 'ACKNOWLEDGED');
      expect(acknowledged.id, evt.id);
    });

  });

  group('FR-ALT-008 alert action validation', () {
    AlertRepositoryImpl repo() {
      final api = ApiClient(baseUrl: 'http://localhost', httpClient: MockClient((_) async => http.Response('{}', 200)));
      return AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost'));
    }

    test('executeAlertAction throws ArgumentError when DISMISS has empty note', () async {
      expect(
        () => repo().executeAlertAction(
          '11111111-1111-1111-1111-111111111111',
          'evt-test-01',
          'DISMISS',
          '',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('executeAlertAction throws ArgumentError when DISMISS note is < 10 characters', () async {
      expect(
        () => repo().executeAlertAction(
          '11111111-1111-1111-1111-111111111111',
          'evt-test-01',
          'DISMISS',
          'too short',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });
  });

  group('D-011 WebRTC SDP proxy', () {
    test('requestWebRTCSdp targets site-scoped proxy endpoint with streamProfile', () async {
      String? capturedPath;
      Map<String, dynamic>? capturedBody;

      final mockClient = MockClient((request) async {
        capturedPath = request.url.path;
        capturedBody = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response(
          jsonEncode({
            'sdp': 'v=0\r\no=- 123 2 IN IP4 127.0.0.1\r\ns=Live\r\n',
            'stream': capturedBody?['stream'],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final repo = CameraRepositoryImpl(apiClient: ApiClient(httpClient: mockClient));
      final resp = await repo.requestWebRTCSdp(
        '11111111-1111-1111-1111-111111111111',
        'bnf_cam_01',
        'v=0\r\no=- 456 2 IN IP4 127.0.0.1\r\n',
        streamProfile: 'sub',
      );

      expect(capturedPath, '/api/v1/sites/11111111-1111-1111-1111-111111111111/cameras/bnf_cam_01/webrtc');
      expect(capturedBody?['stream'], 'sub');
      expect(resp['sdp'], contains('v=0'));
      expect(resp['stream'], 'sub');
    });

    test('requestWebRTCSdp throws Forbidden exception on HTTP 403', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'error': 'forbidden: D-011 role policy denies live video access'}),
          403,
          headers: {'content-type': 'application/json'},
        );
      });

      final repo = CameraRepositoryImpl(apiClient: ApiClient(httpClient: mockClient));
      expect(
        () => repo.requestWebRTCSdp(
          '11111111-1111-1111-1111-111111111111',
          'bnf_cam_01',
          'v=0...',
          streamProfile: 'main',
        ),
        throwsA(isA<ForbiddenException>()),
      );
    });
  });

  group('getRaw whole-document reads', () {
    test('getRaw returns the data envelope whole, where get unwraps it', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/api/v1/violations');
        expect(request.url.queryParameters['site_id'], 'site_bnf');
        return http.Response(
          jsonEncode({
            'data': [
              {
                'id': 'v-001',
                'site_id': 'site_bnf',
                'camera_id': 'cam-1',
                'type': 'PPE_HELMET_MISSING',
                'status': 'NEW',
              }
            ],
            'total': 1,
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final api = ApiClient(baseUrl: 'http://localhost:8080', httpClient: mockClient);
      final doc = await api.getRaw('/api/v1/violations', queryParams: {'site_id': 'site_bnf'});
      expect(doc['total'], 1);
      expect((doc['data'] as List).single['id'], 'v-001');
      expect((doc['data'] as List).single['type'], 'PPE_HELMET_MISSING');
    });

    test('getRaw keeps violations documents and raw lists whole', () async {
      final mockClient = MockClient((request) async {
        if (request.url.queryParameters['status'] == 'RAW') {
          return http.Response(
            jsonEncode([
              {'id': 'v-raw-01', 'status': 'NEW'}
            ]),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response(
          jsonEncode({
            'violations': [
              {'id': 'v-legacy-01', 'status': 'ACKNOWLEDGED'}
            ]
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final api = ApiClient(baseUrl: 'http://localhost:8080', httpClient: mockClient);
      final legacy = await api.getRaw('/api/v1/violations', queryParams: {'site_id': 'site_bnf'});
      expect((legacy['violations'] as List).single['id'], 'v-legacy-01');

      final raw = await api.getRaw('/api/v1/violations', queryParams: {'site_id': 'site_bnf', 'status': 'RAW'});
      expect(raw.single['id'], 'v-raw-01');
    });

    test('person profile read queries /api/v1/persons/{id}?site_id={site_id}', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/api/v1/persons/EMP-1042');
        expect(request.url.queryParameters['site_id'], 'site_bnf');
        return http.Response(
          jsonEncode({
            'person_id': 'EMP-1042',
            'full_name': 'Ahmed Hassan',
            'department': 'Operations',
            'total_violations': 7,
            'violations_7_days': 4,
            'is_repeat_offender': true,
            'most_common_violation': 'PPE_HELMET_MISSING',
            'sites_seen': ['BNF'],
            'cameras_seen': ['bnf_cam_01'],
            'incident_history': [
              {
                'id': 'v-101',
                'type': 'PPE_HELMET_MISSING',
                'status': 'RESOLVED',
              }
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final api = ApiClient(baseUrl: 'http://localhost:8080', httpClient: mockClient);
      final profile = await api.get('/api/v1/persons/EMP-1042', queryParams: {'site_id': 'site_bnf'});
      expect(profile['person_id'], 'EMP-1042');
      expect(profile['full_name'], 'Ahmed Hassan');
      expect(profile['is_repeat_offender'], isTrue);
      expect((profile['incident_history'] as List).length, 1);
    });

    test('downloadReportExport retrieves raw export bytes', () async {
      final mockClient = MockClient((request) async {
        expect(request.url.path, '/api/v1/reports/export');
        expect(request.url.queryParameters['format'], 'csv');
        expect(request.url.queryParameters['site_id'], 'site_bnf');
        return http.Response(
          'Person ID,Timestamp,Camera ID\nEMP-1042,2026-11-23T00:00:00Z,cam-01\n',
          200,
          headers: {'content-type': 'text/csv'},
        );
      });

      final api = ApiClient(baseUrl: 'http://localhost:8080', httpClient: mockClient);
      final repo = AlertRepositoryImpl(
          apiClient: api,
          media: MediaApi(api, baseUrl: 'http://localhost:8080', httpClient: mockClient));
      final bytes = await repo.downloadReportExport('site_bnf', 'csv');
      final content = utf8.decode(bytes);
      expect(content, contains('Person ID,Timestamp,Camera ID'));
    });
  });

  group('Operator identity, token storage, refresh and logout', () {
    test('TokenStorage persists and clears access and refresh tokens', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = TokenStorage(prefs);

      expect(await storage.getAccessToken(), isNull);
      expect(await storage.getRefreshToken(), isNull);

      await storage.saveTokens(
        accessToken: 'access_token_123',
        refreshToken: 'refresh_token_456',
      );

      expect(await storage.getAccessToken(), 'access_token_123');
      expect(await storage.getRefreshToken(), 'refresh_token_456');

      await storage.clearTokens();
      expect(await storage.getAccessToken(), isNull);
      expect(await storage.getRefreshToken(), isNull);
    });
    test('ApiClient: automatically attempts token refresh on HTTP 401 and retries request', () async {
      int sitesCalls = 0;
      bool refreshCalled = false;

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/sites') {
          sitesCalls++;
          if (sitesCalls == 1) {
            // First attempt: token expired
            return http.Response(jsonEncode({'error': 'unauthorized'}), 401);
          }
          // Second attempt: retried with new token
          expect(request.headers['Authorization'], 'Bearer refreshed_token_abc');
          return http.Response(
            jsonEncode({'sites': [{'id': '11111111-1111-1111-1111-111111111111', 'code': 'BNF', 'name': 'BNF', 'timezone': 'Africa/Cairo', 'is_active': true}]}),
            200,
            headers: {'content-type': 'application/json'},
          );
        } else if (request.url.path == '/api/v1/auth/refresh') {
          refreshCalled = true;
          return http.Response(
            jsonEncode({'token': 'refreshed_token_abc'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });

      final apiClient = ApiClient(httpClient: mockClient);
      apiClient.setAuthToken('expired_token_xyz');
      apiClient.setRefreshToken('valid_refresh_token_123');

      final result = await apiClient.get('/api/v1/sites');
      expect(refreshCalled, isTrue);
      expect(sitesCalls, 2);
      expect(apiClient.authToken, 'refreshed_token_abc');
      expect(result, isList);
    });

    test('AuthRepositoryImpl: login writes to tokenStorage and logout clears it', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = TokenStorage(prefs);

      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/auth/login') {
          return http.Response(
            jsonEncode({
              'token': 'tok_repo_test',
              'refresh_token': 'ref_repo_test',
              'role': 'security_manager',
            }),
            200,
            headers: {'content-type': 'application/json'},
          );
        } else if (request.url.path == '/api/v1/auth/logout') {
          return http.Response(jsonEncode({'success': true}), 200);
        }
        return http.Response('not found', 404);
      });

      final apiClient = ApiClient(httpClient: mockClient);
      final authRepo = AuthRepositoryImpl(apiClient: apiClient, tokenStorage: storage);

      final res = await authRepo.login('sec_mgr_bnf', 'AdminPassword123!');
      expect(res['token'], 'tok_repo_test');
      expect(await storage.getAccessToken(), 'tok_repo_test');
      expect(await storage.getRefreshToken(), 'ref_repo_test');
      expect(authRepo.currentToken, 'tok_repo_test');

      authRepo.logout();
      expect(await storage.getAccessToken(), isNull);
      expect(await storage.getRefreshToken(), isNull);
      expect(authRepo.currentToken, isNull);
    });

    test('AuthRepositoryImpl: restoreSession populates apiClient and returns saved token', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = TokenStorage(prefs);
      await storage.saveTokens(accessToken: 'saved_access_token_123', refreshToken: 'saved_refresh_token_456');

      final apiClient = ApiClient(tokenStorage: storage);
      final authRepo = AuthRepositoryImpl(apiClient: apiClient, tokenStorage: storage);

      expect(authRepo.currentToken, isNull);
      final restored = await authRepo.restoreSession();

      expect(restored, 'saved_access_token_123');
      expect(authRepo.currentToken, 'saved_access_token_123');
      expect(apiClient.authToken, 'saved_access_token_123');
      expect(apiClient.refreshToken, 'saved_refresh_token_456');
    });

    test('ApiClient: refreshAuthToken persists new token into tokenStorage and multiplexes concurrent refreshes', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final storage = TokenStorage(prefs);
      await storage.saveTokens(accessToken: 'initial_tok', refreshToken: 'valid_refresh_tok');

      int refreshCount = 0;
      final mockClient = MockClient((request) async {
        if (request.url.path == '/api/v1/auth/refresh') {
          refreshCount++;
          // Simulated network delay
          await Future.delayed(const Duration(milliseconds: 50));
          return http.Response(
            jsonEncode({'token': 'multiplexed_refreshed_token'}),
            200,
            headers: {'content-type': 'application/json'},
          );
        }
        return http.Response('not found', 404);
      });

      final apiClient = ApiClient(httpClient: mockClient, tokenStorage: storage);
      apiClient.setRefreshToken('valid_refresh_tok');

      // Launch 3 concurrent refresh calls simultaneously
      final results = await Future.wait([
        apiClient.refreshAuthToken(),
        apiClient.refreshAuthToken(),
        apiClient.refreshAuthToken(),
      ]);

      expect(results, [true, true, true]);
      // Multiplexing verification: exactly ONE HTTP refresh call was made
      expect(refreshCount, 1);
      expect(apiClient.authToken, 'multiplexed_refreshed_token');
      // Storage verification: TokenStorage was updated with refreshed token
      expect(await storage.getAccessToken(), 'multiplexed_refreshed_token');
    });

  });
}
