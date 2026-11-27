import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';

// Regression: the live app showed "could not load" for the gate and response
// cards because a `cameras` breakdown inside the payload made the client
// unwrap it into a bare list.
void main() {
  ApiClient clientFor(Map<String, dynamic> body) => ApiClient(
      baseUrl: 'http://localhost:1',
      httpClient: MockClient((_) async => http.Response(jsonEncode(body), 200)));

  test('gate-counts payload reaches the caller as a map', () async {
    final r = await clientFor({
      'available': true,
      'days': 7,
      'cameras': [
        {'camera_id': 'c', 'in': 1, 'out': 2}
      ],
      'shifts': []
    }).get('/api/v1/sites/s/gate-counts');
    expect(r, isA<Map>());
    expect((r as Map)['cameras'], hasLength(1));
  });

  test('a plain camera list still unwraps', () async {
    final r = await clientFor({
      'cameras': [
        {'id': 'c'}
      ]
    }).get('/api/v1/sites/s/cameras');
    expect(r, isA<List>());
  });
}
