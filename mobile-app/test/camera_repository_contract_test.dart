import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/cameras/data/repositories/camera_repository_impl.dart';

void main() {
  test(
      'unwraps real probe and camera response shapes without losing id or start failure',
      () async {
    final api = ApiClient(
        baseUrl: 'http://127.0.0.1',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('test-connection')) {
            return http.Response(
                jsonEncode({
                  'reachable': false,
                  'data': {
                    'stages': {'dns_resolved': true},
                    'failed_stage': 'tcp_connected',
                    'probe_latency_ms': 42.7
                  }
                }),
                200);
          }
          return http.Response(
              jsonEncode({
                'ok': true,
                'camera': {
                  'camera_id': 'test-cam',
                  'site_id': 'test-site',
                  'name': 'Test camera',
                  'rtsp_sub_url': 'rtsp://***:***@127.0.0.1/live'
                },
                'inference': {
                  'status': 'not_started',
                  'error': 'worker unavailable'
                }
              }),
              201);
        }));
    final repo = CameraRepositoryImpl(apiClient: api);
    final probe = await repo.testCameraConnection('test-site', {});
    expect(probe['failed_stage'], 'tcp_connected');
    expect(probe['probe_latency_ms'], 42.7);
    final cam = await repo.registerCamera('test-site',
        name: 'Test camera', rtspUrl: 'rtsp://127.0.0.1/live', fpsTarget: 10);
    expect(cam.id, 'test-cam');
    expect(cam.inferenceStatus, 'not_started');
    expect(cam.inferenceMessage, 'worker unavailable');
  });
}
