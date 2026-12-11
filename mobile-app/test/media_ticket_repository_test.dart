import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/features/alerts/data/repositories/alert_repository_impl.dart';

void main() {
  test('stream url mints a clip ticket, then probes the ticketed URL', () async {
    final seen = <String>[];
    final mock = MockClient((r) async {
          seen.add('${r.method} ${r.url.path}');
          if (r.url.path == '/api/v1/violations/v1/media-ticket') {
            expect(r.headers['Authorization'], 'Bearer session');
            expect(jsonDecode(r.body)['kind'], 'clip');
            return http.Response(
                jsonEncode({
                  'data': {
                    'ticket': 't1',
                    'expires_in': 120,
                    'url': '/api/v1/violations/v1/clip?media_ticket=t1',
                  }
                }),
                200);
          }
          if (r.method == 'HEAD' && r.url.path == '/api/v1/violations/v1/clip') {
            expect(r.url.queryParameters['media_ticket'], 't1');
            return http.Response('', 200);
          }
          return http.Response('unexpected request', 500);
        });
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock)..setAuthToken('session');
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClipStreamUrl('v1'),
        'http://localhost/api/v1/violations/v1/clip?media_ticket=t1');
    expect(seen, [
      'POST /api/v1/violations/v1/media-ticket',
      'HEAD /api/v1/violations/v1/clip',
    ]);
  });

  test('the mint answer is also read at the top level, like the ws ticket', () async {
    final mock = MockClient((r) async {
          if (r.url.path.endsWith('/media-ticket')) {
            return http.Response(
                jsonEncode({
                  'ticket': 't2',
                  'expires_in': 120,
                  'url': '/api/v1/violations/v2/clip?media_ticket=t2',
                }),
                200);
          }
          return http.Response('', 200);
        });
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock);
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClipStreamUrl('v2'),
        'http://localhost/api/v1/violations/v2/clip?media_ticket=t2');
  });

  test('a refused mint returns null so the caller falls back to bytes', () async {
    final mock = MockClient((r) async => http.Response('not found', 404));
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock);
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClipStreamUrl('v1'), isNull);
  });

  test('a ticketed URL that does not answer returns null', () async {
    final mock = MockClient((r) async {
          if (r.url.path.endsWith('/media-ticket')) {
            return http.Response(
                jsonEncode({
                  'data': {
                    'ticket': 't3',
                    'expires_in': 120,
                    'url': '/api/v1/violations/v3/clip?media_ticket=t3',
                  }
                }),
                200);
          }
          // The clip is still recording: the ticket is valid, the file 404s.
          return http.Response('', 404);
        });
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock);
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClipStreamUrl('v3'), isNull);
  });

  test('clip bytes pass through from the authenticated download', () async {
    final mock = MockClient((r) async => http.Response.bytes([9, 8, 7], 200));
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock);
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClip('v1'), [9, 8, 7]);
  });

  test('a missing clip stays null on the byte path', () async {
    final mock = MockClient((r) async => http.Response('not yet', 404));
    final api = ApiClient(baseUrl: 'http://localhost', httpClient: mock);
    final repo = AlertRepositoryImpl(apiClient: api, media: MediaApi(api, baseUrl: 'http://localhost', httpClient: mock));
    expect(await repo.getViolationClip('v1'), isNull);
  });
}
