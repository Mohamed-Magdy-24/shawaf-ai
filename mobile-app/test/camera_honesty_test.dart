import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

Camera cam(String health) => Camera(
    id: 'c', siteId: 's', name: 'n', fpsTarget: 5, isActive: true,
    healthStatus: health, currentFPS: 0);

void main() {
  test('saved camera with no heartbeat is not labelled offline or lost', () {
    expect(cam('DISCONNECTED').healthLabel, 'NO WORKER SIGNAL');
    expect(cam('DISCONNECTED').hasLiveHealthSignal, isFalse);
    expect(cam('COVERAGE_LOST').healthLabel, 'COVERAGE LOST');
    expect(cam('STREAMING').healthLabel, 'STREAMING');
  });

  test('4xx server message reaches the caller, 5xx stays generic', () async {
    final c400 = ApiClient(
        baseUrl: 'http://x',
        httpClient: MockClient((_) async => http.Response(
            '{"error":{"code":"INVALID_FPS","message":"fps_target is required: a whole number from 1 to 60"}}',
            400)));
    await expectLater(
        c400.post('/api/v1/sites/s/cameras', body: {}),
        throwsA(isA<ServerException>().having((e) => (e as ServerException).message, 'message',
            contains('fps_target is required'))));
    final c500 = ApiClient(
        baseUrl: 'http://x',
        httpClient: MockClient(
            (_) async => http.Response('{"error":"db password leaked"}', 500)));
    await expectLater(
        c500.post('/x', body: {}),
        throwsA(isA<ServerException>().having(
            (e) => (e as ServerException).message, "message", isNot(contains('leaked')))));
  });
}
