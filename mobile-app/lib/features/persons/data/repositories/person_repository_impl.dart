import 'dart:typed_data';

import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../../../models/models.dart';
import '../../domain/entities/dwell_episode.dart';
import '../../domain/entities/person.dart';
import '../../domain/entities/person_report.dart';
import '../../domain/entities/track_session.dart';
import '../../domain/repositories/person_repository.dart';

/// Person registry contracts, aligned with the persons backend
/// (2026-12-09). The registry lives in the site subtree under
/// `/person-registry` (the bare `/persons` prefix belongs to the legacy
/// person-profile handler):
///
///   GET    /api/v1/sites/{siteId}/person-registry            -> {"persons": [person]}
///   POST   /api/v1/sites/{siteId}/person-registry            -> 201 person
///   GET    /api/v1/sites/{siteId}/person-registry/{personId} -> person
///   PATCH  /api/v1/sites/{siteId}/person-registry/{personId} -> person
///          body {"full_name"} — the business id is immutable; the
///          server's strict decoder rejects it in an update body.
///   DELETE /api/v1/sites/{siteId}/person-registry/{personId} -> {"deleted": true}
///          (admin only; audited; unwinds attributions and dwell)
///   POST   /api/v1/sites/{siteId}/person-registry/{personId}/photo
///          (multipart, field "photo"; admin only)           -> person
///   GET    /api/v1/sites/{siteId}/person-registry/{personId}/photo
///          (admin only)                                      -> photo bytes
///   POST   /api/v1/sites/{siteId}/person-registry/enroll-from-violation
///          (admin only) body {"violation_id", "business_id", "full_name"}
///                                                             -> 201 person
///   POST   /api/v1/sites/{siteId}/person-registry/{personId}/violations/{violationId}/link
///          body {"cluster_ref"?} — attribution recorded (409 when the
///          violation already belongs to someone else)
///   POST   /api/v1/sites/{siteId}/person-registry/{personId}/violations/{violationId}/unlink
///                                                             -> attribution removed
///   GET    /api/v1/sites/{siteId}/person-registry/{personId}/dwell
///                                                             -> {"summary": ..., "episodes": [...]}
///   GET    /api/v1/sites/{siteId}/person-reports/monthly?month=yyyy-MM
///                                                             -> {"persons": [...], "unknown": {...}, "unknown_dwell": [...]}
///   GET    /api/v1/sites/{siteId}/person-reports/monthly/export?month=yyyy-MM
///                                                             -> .xlsx bytes
///
/// A person's violations come from the violations route that already
/// exists, filtered by its `person_id` parameter
/// (`GET /api/v1/violations?site_id=&person_id=`), and are mapped with
/// the same translation `AlertRepositoryImpl` applies, so a violation
/// looks identical wherever the app shows it. The filter value is the
/// person's BUSINESS id — that is what `violations.person_id` stores.
///
/// Person JSON is `{id, site_id, business_id, full_name, photo_id,
/// has_embedding, violation_count, enrolled_by, created_at,
/// updated_at}` and is served bare (create/enroll answer 201 with the
/// person itself); the unwrapping below also tolerates the wrapped
/// shapes other features use.
///
///   GET    /api/v1/sites/{siteId}/person-registry/{personId}/track
///                                                             -> track session
///   POST   /api/v1/sites/{siteId}/person-registry/{personId}/track
///          body {"ttl_sec"?} (the server's default box applies
///          when the field is omitted)                        -> 201 track session
///   DELETE /api/v1/sites/{siteId}/person-registry/{personId}/track
///                                                             -> track session (ended)
///
/// A track session is `{person_id, status, started_at, expires_at,
/// current, trail, zoom_mode, live_feed}` served bare. The
/// designation is persisted on the server and relayed to the
/// worker's coordinator; the sightings the coordinator posts back
/// are served as the session's current position and trail.
/// `live_feed` stays false: no push channel serves the track view,
/// so positions are the latest recorded, read fresh on every call,
/// and [watchTrack] still fails honestly.
class PersonRepositoryImpl implements IPersonRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  PersonRepositoryImpl({required IApiClient apiClient, required MediaApi media})
      : _apiClient = apiClient,
        _media = media;

  static String _persons(String siteId) => '/api/v1/sites/$siteId/person-registry';
  static String _person(String siteId, String personId) => '${_persons(siteId)}/$personId';
  static String _reports(String siteId) => '/api/v1/sites/$siteId/person-reports';

  /// Collection endpoints answer wrapped: {"persons": [...]} (a bare list
  /// is also accepted), like the zones v2 collections.
  List<dynamic> _list(dynamic response, String key) {
    if (response is List) return response;
    if (response is Map) {
      final v = response[key] ?? response['data'];
      if (v is List) return v;
    }
    throw Exception('Invalid server response for person registry endpoint');
  }

  Person _one(dynamic response) {
    if (response is Map) {
      var v = response['person'] ?? response['data'] ?? response;
      if (v is Map && v['person'] is Map) v = v['person'];
      if (v is Map) return Person.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for person registry endpoint');
  }

  /// The violations wire shape -> [SurveillanceEvent], copied from
  /// `AlertRepositoryImpl._toEvent` so the two can never drift into
  /// different event shapes for the same violation.
  SurveillanceEvent _toEvent(Map<String, dynamic> v) => SurveillanceEvent.fromJson({
        ...v,
        'event_type': v['type'],
        'state': v['status'] == 'FALSE_POSITIVE' ? 'DISMISSED' : v['status'],
        'occurred_at': v['created_at'],
        'confidence': v['confidence'] ?? 0.0,
        'severity': v['severity'] ?? 'UNKNOWN',
        'zone_id': v['zone_id'] ?? 'Unknown',
        'metadata': {
          ...v,
          'employee_id': v['person_id'],
          'confidence_known': v['confidence'] != null,
          'snapshot_rel_path': v['snapshot_path'],
        },
      });

  @override
  Future<List<Person>> getPersons(String siteId, {String? roleId}) async {
    final response = await _apiClient.get(
      _persons(siteId),
      queryParams: roleId == null ? null : {'role_id': roleId},
    );
    return [
      for (final p in _list(response, 'persons'))
        Person.fromJson((p as Map).cast<String, dynamic>()),
    ];
  }

  @override
  Future<Person> getPerson(String siteId, String personId) async =>
      _one(await _apiClient.get(_person(siteId, personId)));

  @override
  Future<Person> createPerson(String siteId, {required String businessId, required String fullName, String? roleId}) async =>
      _one(await _apiClient.post(
        _persons(siteId),
        body: {
          'business_id': businessId,
          'full_name': fullName,
          if (roleId != null) 'role_id': roleId,
        },
      ));

  @override
  Future<Person> updatePerson(String siteId, String personId, {required String businessId, required String fullName, String? roleId}) async =>
      // The business id is the registry key and never changes: the
      // backend's strict update decoder accepts only the mutable fields
      // (full_name, the sealed embedding, role_id) and rejects
      // business_id outright, so it is not sent even though the form
      // carries it.
      _one(await _apiClient.patch(
        _person(siteId, personId),
        body: {
          'full_name': fullName,
          if (roleId != null) 'role_id': roleId,
        },
      ));

  @override
  Future<void> deletePerson(String siteId, String personId) async {
    await _apiClient.delete(_person(siteId, personId));
  }

  @override
  Future<Person> uploadPhoto(String siteId, String personId, UploadFile file) async {
    final body = await _media.postFiles(
      '${_person(siteId, personId)}/photo',
      field: 'photo',
      files: [file],
    );
    return _one(body);
  }

  @override
  Future<Uint8List> getPhoto(String siteId, String personId) =>
      _media.getBytes('${_person(siteId, personId)}/photo');

  @override
  Future<Person> enrollFromViolation(
    String siteId,
    String violationId, {
    required String businessId,
    required String fullName,
    String? roleId,
  }) async =>
      _one(await _apiClient.post(
        '${_persons(siteId)}/enroll-from-violation',
        body: {
          'violation_id': violationId,
          'business_id': businessId,
          'full_name': fullName,
          if (roleId != null) 'role_id': roleId,
        },
      ));

  @override
  Future<List<SurveillanceEvent>> getPersonViolations(String siteId, String personId) async {
    final response = await _apiClient.get(
      '/api/v1/violations',
      queryParams: {'site_id': siteId, 'person_id': personId},
    );
    return [
      for (final v in _list(response, 'violations'))
        _toEvent((v as Map).cast<String, dynamic>()),
    ];
  }

  @override
  Future<PersonDwell> getPersonDwell(String siteId, String personId) async {
    final response = await _apiClient.get('${_person(siteId, personId)}/dwell');
    if (response is Map) {
      final v = response['dwell'] ?? response['data'] ?? response;
      if (v is Map) return PersonDwell.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for person dwell endpoint');
  }

  @override
  Future<void> assignViolationToPerson(String siteId, String violationId, String personId) async {
    await _apiClient.post(
      '${_person(siteId, personId)}/violations/$violationId/link',
      body: const <String, dynamic>{},
    );
  }

  @override
  Future<void> unassignViolation(String siteId, String violationId, String personId) async {
    await _apiClient.post(
      '${_person(siteId, personId)}/violations/$violationId/unlink',
    );
  }

  @override
  Future<MonthlyPersonReport> getMonthlyReport(String siteId, String month) async {
    final response = await _apiClient.get(
      '${_reports(siteId)}/monthly',
      queryParams: {'month': month},
    );
    if (response is Map) {
      var v = response['report'] ?? response['data'] ?? response;
      if (v is Map && v['report'] is Map) v = v['report'];
      if (v is Map) {
        return MonthlyPersonReport.fromJson(
          v.cast<String, dynamic>(),
          siteId: siteId,
          month: month,
        );
      }
    }
    throw Exception('Invalid server response for monthly person report endpoint');
  }

  @override
  Future<Uint8List> exportMonthlyReport(String siteId, String month) =>
      _media.getBytes('${_reports(siteId)}/monthly/export?month=$month');

  /// Track sessions are served bare, like persons; the unwrapping
  /// tolerates the wrapped shapes other features use.
  TrackSession _trackSession(dynamic response) {
    if (response is Map) {
      var v = response['session'] ?? response['data'] ?? response;
      if (v is Map && v['session'] is Map) v = v['session'];
      if (v is Map) return TrackSession.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for person track endpoint');
  }

  @override
  Future<TrackSession> startTracking(String siteId, String personId) async {
    final response = await _apiClient.post(
      '${_person(siteId, personId)}/track',
      body: const <String, dynamic>{},
    );
    return _trackSession(response);
  }

  @override
  Future<TrackSession> getTrackSession(String siteId, String personId) async {
    final response = await _apiClient.get('${_person(siteId, personId)}/track');
    return _trackSession(response);
  }

  @override
  Future<void> stopTracking(String siteId, String personId) async {
    await _apiClient.delete('${_person(siteId, personId)}/track');
  }

  @override
  Stream<TrackSession> watchTrack(String siteId, String personId) => Stream.error(
        StateError(
          'The live track feed is not connected: the server does not '
          'push person positions to the app, so positions are read '
          'with getTrackSession.',
        ),
      );
}
