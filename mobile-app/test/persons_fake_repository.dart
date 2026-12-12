import 'dart:typed_data';

import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/dwell_episode.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_report.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/track_session.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/person_repository.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

Person person(String id, {String name = 'Ahmed Samy', int violations = 0, String? roleId, String? roleName}) => Person(
      id: id,
      siteId: 's1',
      businessId: 'EMP-$id',
      fullName: name,
      violationCount: violations,
      roleId: roleId,
      roleName: roleName,
    );

class FakePersonRepository implements IPersonRepository {
  bool deny = false;
  List<Person> stored = [person('p1'), person('p2', name: 'Mona Ali', violations: 4)];
  final List<String> assigned = [];
  final List<String> unassigned = [];
  int created = 0;

  // Scripted answers for the detail / reports / track tests.
  List<SurveillanceEvent> violations = const [];
  PersonDwell dwell = const PersonDwell();
  MonthlyPersonReport? report;
  TrackSession? trackSession;
  bool tracking = false;

  @override
  Future<List<Person>> getPersons(String siteId, {String? roleId}) async {
    if (deny) throw Exception('offline');
    if (roleId == null) return List.of(stored);
    return [for (final p in stored) if (p.roleId == roleId) p];
  }

  @override
  Future<Person> getPerson(String siteId, String personId) async =>
      stored.firstWhere((p) => p.id == personId);

  @override
  Future<Person> createPerson(String siteId, {required String businessId, required String fullName, String? roleId}) async {
    if (deny) throw Exception('business_id already enrolled');
    created++;
    final p = Person(id: 'new$created', siteId: siteId, businessId: businessId, fullName: fullName, roleId: roleId);
    stored = [...stored, p];
    return p;
  }

  @override
  Future<Person> updatePerson(String siteId, String personId, {required String businessId, required String fullName, String? roleId}) async {
    final updated = person(personId, name: fullName, roleId: roleId);
    stored = [for (final p in stored) p.id == personId ? updated : p];
    return updated;
  }

  @override
  Future<void> deletePerson(String siteId, String personId) async {
    stored = [for (final p in stored) if (p.id != personId) p];
  }

  @override
  Future<Person> uploadPhoto(String siteId, String personId, UploadFile file) async =>
      (await getPerson(siteId, personId)).copyWith(photoEvidenceId: 'ev-1');

  @override
  Future<Uint8List> getPhoto(String siteId, String personId) async => Uint8List.fromList([1, 2, 3]);

  @override
  Future<Person> enrollFromViolation(String siteId, String violationId, {required String businessId, required String fullName, String? roleId}) async {
    if (deny) throw Exception('violation not found');
    final p = Person(
        id: 'enrolled-1', siteId: siteId, businessId: businessId, fullName: fullName, photoEvidenceId: 'ev-9', roleId: roleId);
    stored = [...stored, p];
    assigned.add('$violationId->$siteId/${p.id}');
    return p;
  }

  @override
  Future<List<SurveillanceEvent>> getPersonViolations(String siteId, String personId) async {
    if (deny) throw Exception('offline');
    return violations;
  }

  @override
  Future<PersonDwell> getPersonDwell(String siteId, String personId) async {
    if (deny) throw Exception('offline');
    return dwell;
  }

  @override
  Future<void> assignViolationToPerson(String siteId, String violationId, String personId) async {
    if (deny) throw Exception('violation not found');
    assigned.add('$violationId->$personId');
  }

  @override
  Future<void> unassignViolation(String siteId, String violationId, String personId) async {
    unassigned.add(violationId);
  }

  @override
  Future<MonthlyPersonReport> getMonthlyReport(String siteId, String month) async {
    if (deny) throw Exception('offline');
    return report ?? MonthlyPersonReport(siteId: siteId, month: month);
  }

  @override
  Future<Uint8List> exportMonthlyReport(String siteId, String month) async {
    if (deny) throw Exception('export failed');
    return Uint8List.fromList([9]);
  }

  @override
  Future<TrackSession> startTracking(String siteId, String personId) async {
    if (deny) throw Exception('tracking unavailable');
    tracking = true;
    return trackSession ??
        TrackSession(personId: personId, status: TrackStatus.active);
  }

  @override
  Future<TrackSession> getTrackSession(String siteId, String personId) async {
    if (deny) throw Exception('offline');
    return trackSession ??
        TrackSession(
          personId: personId,
          status: tracking ? TrackStatus.active : TrackStatus.notTracking,
        );
  }

  @override
  Future<void> stopTracking(String siteId, String personId) async {
    tracking = false;
  }

  @override
  Stream<TrackSession> watchTrack(String siteId, String personId) =>
      Stream.error(StateError('not connected'));
}

