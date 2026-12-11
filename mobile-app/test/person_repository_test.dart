import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/features/persons/data/repositories/person_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/track_session.dart';

/// Records calls and answers from a script keyed by "METHOD endpoint".
class FakeApiClient implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
  final Map<String, dynamic> answers = {};
  final List<({String method, String endpoint, Map<String, String>? query, dynamic body})> calls = [];

  dynamic _answer(String method, String endpoint, {Map<String, String>? query, dynamic body}) {
    calls.add((method: method, endpoint: endpoint, query: query, body: body));
    final key = '$method $endpoint';
    if (!answers.containsKey(key)) throw Exception('no scripted answer for $key');
    return answers[key];
  }

  @override
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams}) async =>
      _answer('GET', endpoint, query: queryParams);

  @override
  Future<dynamic> post(String endpoint, {dynamic body}) async => _answer('POST', endpoint, body: body);

  @override
  Future<dynamic> put(String endpoint, {dynamic body}) async => _answer('PUT', endpoint, body: body);

  @override
  Future<dynamic> patch(String endpoint, {dynamic body}) async => _answer('PATCH', endpoint, body: body);

  @override
  Future<dynamic> delete(String endpoint) async => _answer('DELETE', endpoint);

  @override
  void setAuthToken(String? token) {}

  @override
  String? get authToken => 'session';

  @override
  void setRefreshToken(String? token) {}

  @override
  String? get refreshToken => null;

  @override
  Future<bool> refreshAuthToken() async => false;
}

void main() {
  late FakeApiClient api;
  late PersonRepositoryImpl repo;
  final mediaPaths = <String>[];

  setUp(() {
    api = FakeApiClient();
    mediaPaths.clear();
    final media = MediaApi(
      api,
      baseUrl: 'http://localhost',
      httpClient: MockClient((request) async {
        mediaPaths.add('${request.method} ${request.url.path}?${request.url.query}');
        if (request.url.path.endsWith('/photo') && request.method == 'GET') {
          return http.Response.bytes([7, 7, 7], 200);
        }
        if (request.url.path.endsWith('/photo') && request.method == 'POST') {
          // The backend answers a bare person JSON (photo_id, not wrapped).
          return http.Response(
            jsonEncode({'id': 'p1', 'site_id': 's1', 'business_id': 'EMP-1', 'full_name': 'Ahmed Samy', 'photo_id': 'ev-1'}),
            200,
          );
        }
        if (request.url.path.endsWith('/monthly/export')) {
          return http.Response.bytes([80, 75, 3, 4], 200);
        }
        return http.Response('unexpected ${request.url}', 500);
      }),
    );
    repo = PersonRepositoryImpl(apiClient: api, media: media);
  });

  test('getPersons reads the person-registry subtree and maps the registry', () async {
    api.answers['GET /api/v1/sites/s1/person-registry'] = {
      'persons': [
        {'id': 'p1', 'site_id': 's1', 'business_id': 'EMP-1', 'full_name': 'Ahmed Samy', 'photo_id': 'ev-1', 'violation_count': 3},
        {'id': 'p2', 'site_id': 's1', 'business_id': 'EMP-2', 'full_name': 'Mona Ali', 'photo_id': ''},
      ],
    };
    final persons = await repo.getPersons('s1');
    expect(persons.length, 2);
    expect(persons.first.hasPhoto, isTrue);
    expect(persons.first.violationCount, 3);
    expect(persons.last.hasPhoto, isFalse, reason: 'an empty photo id means no photo, not a broken one');
  });

  test('createPerson posts only the operator payload and reads the bare person', () async {
    api.answers['POST /api/v1/sites/s1/person-registry'] = {
      'id': 'p9', 'site_id': 's1', 'business_id': 'EMP-9', 'full_name': 'New Person',
    };
    final person = await repo.createPerson('s1', businessId: 'EMP-9', fullName: 'New Person');
    expect(person.id, 'p9');
    final call = api.calls.single;
    expect(call.body, {'business_id': 'EMP-9', 'full_name': 'New Person'});
  });

  test('updatePerson patches only the mutable fields (the business id is immutable)', () async {
    api.answers['PATCH /api/v1/sites/s1/person-registry/p1'] = {
      'id': 'p1', 'site_id': 's1', 'business_id': 'EMP-1', 'full_name': 'Ahmed Samy Jr',
    };
    final person = await repo.updatePerson('s1', 'p1', businessId: 'EMP-1', fullName: 'Ahmed Samy Jr');
    expect(person.fullName, 'Ahmed Samy Jr');
    final call = api.calls.single;
    expect(call.method, 'PATCH');
    expect(call.body, {'full_name': 'Ahmed Samy Jr'},
        reason: 'the strict backend decoder rejects business_id in an update body');
  });

  test('enrollFromViolation posts the violation id in the body', () async {
    api.answers['POST /api/v1/sites/s1/person-registry/enroll-from-violation'] = {
      'id': 'p5', 'site_id': 's1', 'business_id': 'EMP-5', 'full_name': 'From Violation', 'photo_id': 'ev-5',
    };
    final person = await repo.enrollFromViolation('s1', 'v5', businessId: 'EMP-5', fullName: 'From Violation');
    expect(person.photoEvidenceId, 'ev-5');
    final call = api.calls.single;
    expect(call.endpoint, '/api/v1/sites/s1/person-registry/enroll-from-violation');
    expect(call.body, {'violation_id': 'v5', 'business_id': 'EMP-5', 'full_name': 'From Violation'});
  });

  test('getPersonViolations uses the existing violations route with the business-id filter', () async {
    api.answers['GET /api/v1/violations'] = {
      'data': [
        {
          'id': 'v1', 'site_id': 's1', 'camera_id': 'cam-1', 'type': 'ppe.missing',
          'status': 'NEW', 'created_at': '2026-12-03T10:30:00Z', 'confidence': 0.8,
          'severity': 'SEV2', 'person_id': 'EMP-1', 'snapshot_path': 'snap/v1.jpg',
        },
        {
          'id': 'v2', 'site_id': 's1', 'camera_id': 'cam-1', 'type': 'smoking.detected',
          'status': 'FALSE_POSITIVE', 'created_at': '2026-12-04T11:00:00Z',
        },
      ],
      'total': 2,
    };
    final violations = await repo.getPersonViolations('s1', 'EMP-1');
    final call = api.calls.single;
    expect(call.query, {'site_id': 's1', 'person_id': 'EMP-1'});
    expect(violations.first.label, 'ppe missing');
    expect(violations.first.metadata['employee_id'], 'EMP-1');
    expect(violations.first.snapshotUrl, 'snap/v1.jpg');
    expect(violations.last.state, 'DISMISSED', reason: 'FALSE_POSITIVE maps like the inbox maps it');
  });

  test('assign and unassign hit the link and unlink routes under the person', () async {
    api.answers['POST /api/v1/sites/s1/person-registry/p2/violations/v1/link'] = {'linked': true};
    api.answers['POST /api/v1/sites/s1/person-registry/p2/violations/v1/unlink'] = {'linked': false};
    await repo.assignViolationToPerson('s1', 'v1', 'p2');
    await repo.unassignViolation('s1', 'v1', 'p2');
    expect(api.calls[0].method, 'POST');
    expect(api.calls[0].body, <String, dynamic>{});
    expect(api.calls[1].method, 'POST');
    expect(api.calls[1].endpoint, endsWith('/unlink'));
  });

  test('getMonthlyReport reads person-reports and parses rows, unknown and unknown dwell', () async {
    api.answers['GET /api/v1/sites/s1/person-reports/monthly'] = {
      'site_id': 's1',
      'month': '2026-12',
      'persons': [
        {
          'person_id': 'p2', 'business_id': 'EMP-2', 'full_name': 'Mona Ali', 'photo_id': 'ev-2',
          'total': 4, 'by_type': {'ppe.missing': 4},
          'dwell': {'visits': 3, 'total_sec': 1500, 'over_threshold': 1, 'longest_sec': 900},
        },
      ],
      'unknown': {'total': 1, 'by_type': {'smoking.detected': 1}},
      'unknown_dwell': [
        {'cluster_ref': 'cluster-3', 'visits': 2, 'total_sec': 700, 'over_threshold': 0, 'longest_sec': 400},
      ],
    };
    final report = await repo.getMonthlyReport('s1', '2026-12');
    expect(api.calls.single.query, {'month': '2026-12'});
    expect(report.rows.single.isRepeatOffender, isTrue);
    expect(report.rows.single.hasPhoto, isTrue);
    expect(report.rows.single.dwell.visits, 3);
    expect(report.rows.single.dwell.totalDurationSec, 1500);
    expect(report.unknown.total, 1);
    expect(report.unknownDwell.single.clusterRef, 'cluster-3');
    expect(report.totalViolations, 5);
  });

  test('photo upload and download go through the media layer', () async {
    final person = await repo.uploadPhoto('s1', 'p1', UploadFile('face.jpg', Uint8List.fromList([1])));
    expect(person.photoEvidenceId, 'ev-1');
    final bytes = await repo.getPhoto('s1', 'p1');
    expect(bytes, [7, 7, 7]);
    expect(mediaPaths.first, contains('/api/v1/sites/s1/person-registry/p1/photo'));
  });

  test('exportMonthlyReport downloads the xlsx for the month', () async {
    final bytes = await repo.exportMonthlyReport('s1', '2026-12');
    expect(bytes, [80, 75, 3, 4]);
    expect(mediaPaths.single, contains('/person-reports/monthly/export?month=2026-12'));
  });

  test('getTrackSession reads the server session: current position and trail', () async {
    api.answers['GET /api/v1/sites/s1/person-registry/p1/track'] = {
      'person_id': 'p1',
      'status': 'active',
      'started_at': '2026-12-09T10:00:00Z',
      'expires_at': '2026-12-09T10:30:00Z',
      'current': {
        'camera_id': 'cam-2',
        'camera_name': 'Line 3',
        'entered_at': '2026-12-09T10:02:00Z',
        'exited_at': null,
      },
      'trail': [
        {
          'camera_id': 'cam-1',
          'camera_name': 'Gate',
          'entered_at': '2026-12-09T10:00:00Z',
          'exited_at': '2026-12-09T10:02:00Z',
        },
        {
          'camera_id': 'cam-2',
          'camera_name': 'Line 3',
          'entered_at': '2026-12-09T10:02:00Z',
          'exited_at': null,
        },
      ],
      'zoom_mode': 'ptz',
      'live_feed': false,
    };
    final session = await repo.getTrackSession('s1', 'p1');
    expect(api.calls.single.endpoint, '/api/v1/sites/s1/person-registry/p1/track');
    expect(session.personId, 'p1');
    expect(session.status, TrackStatus.active);
    expect(session.isActive, isTrue);
    expect(session.liveFeedAvailable, isFalse,
        reason: 'positions are recorded snapshots, never a simulated live feed');
    expect(session.current?.cameraName, 'Line 3');
    expect(session.trail.length, 2);
    expect(session.trail.first.cameraName, 'Gate');
    expect(session.trail.first.isCurrent, isFalse);
    expect(session.zoomMode, TrackZoomMode.ptz);
  });

  test('startTracking posts the designation and returns the active session', () async {
    api.answers['POST /api/v1/sites/s1/person-registry/p1/track'] = {
      'person_id': 'p1',
      'status': 'active',
      'started_at': '2026-12-09T10:00:00Z',
      'expires_at': '2026-12-09T10:30:00Z',
      'current': null,
      'trail': <dynamic>[],
      'zoom_mode': 'none',
      'live_feed': false,
    };
    final session = await repo.startTracking('s1', 'p1');
    expect(session.status, TrackStatus.active);
    final call = api.calls.single;
    expect(call.method, 'POST');
    expect(call.endpoint, '/api/v1/sites/s1/person-registry/p1/track');
    expect(call.body, <String, dynamic>{});
  });

  test('stopTracking deletes the designation', () async {
    api.answers['DELETE /api/v1/sites/s1/person-registry/p1/track'] = {
      'person_id': 'p1',
      'status': 'ended',
    };
    await repo.stopTracking('s1', 'p1');
    expect(api.calls.single.method, 'DELETE');
    expect(api.calls.single.endpoint, '/api/v1/sites/s1/person-registry/p1/track');
  });

  test('watchTrack fails with a StateError until the live feed exists', () async {
    await expectLater(repo.watchTrack('s1', 'p1'), emitsError(isA<StateError>()));
  });
}
