import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:shawaf_ai_mobile/services/api_service.dart';

void main() {
  group('ApiService & FR-ALT-008 Workflow Validation', () {
    late ApiService apiService;

    setUp(() {
      apiService = ApiService();
    });

    test('FR-ALT-008: executeAlertAction throws ArgumentError when DISMISS has empty note', () async {
      expect(
        () => apiService.executeAlertAction(
          '11111111-1111-1111-1111-111111111111',
          'evt-test-01',
          'DISMISS',
          '',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

    test('FR-ALT-008: executeAlertAction throws ArgumentError when DISMISS note is < 10 characters', () async {
      expect(
        () => apiService.executeAlertAction(
          '11111111-1111-1111-1111-111111111111',
          'evt-test-01',
          'DISMISS',
          'too short',
        ),
        throwsA(isA<ArgumentError>()),
      );
    });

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

    test('D-011: requestWebRTCSdp targets site-scoped proxy endpoint with streamProfile', () async {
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

      final service = ApiService(client: mockClient);
      final resp = await service.requestWebRTCSdp(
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

    test('D-011: requestWebRTCSdp throws Forbidden exception on HTTP 403', () async {
      final mockClient = MockClient((request) async {
        return http.Response(
          jsonEncode({'error': 'forbidden: D-011 role policy denies live video access'}),
          403,
          headers: {'content-type': 'application/json'},
        );
      });

      final service = ApiService(client: mockClient);
      expect(
        () => service.requestWebRTCSdp(
          '11111111-1111-1111-1111-111111111111',
          'bnf_cam_01',
          'v=0...',
          streamProfile: 'main',
        ),
        throwsA(predicate((e) => e.toString().contains('D-011: Forbidden'))),
      );
    });
  });
}
