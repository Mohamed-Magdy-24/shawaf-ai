import 'dart:typed_data';

import '../../../../core/network/media_api.dart';
import '../../../../models/models.dart';
import '../entities/dwell_episode.dart';
import '../entities/person.dart';
import '../entities/person_report.dart';
import '../entities/track_session.dart';

/// The governed person registry of one site (spec:
/// PERSON_IDENTITY_AND_REPORTS.md): manual enrollment, violation
/// attribution, monthly reports, dwell history and designated-person
/// tracking.
///
/// Endpoint contract (aligned with the persons backend 2026-12-09; see
/// the implementation for the exact routes). The registry lives under
/// `/person-registry` in the site subtree; reports under
/// `/person-reports`.
abstract class IPersonRepository {
  /// Everyone enrolled in the site, in enrollment order.
  Future<List<Person>> getPersons(String siteId);

  Future<Person> getPerson(String siteId, String personId);

  /// Enrolls a new person with the operator's own ID and name. The photo,
  /// when there is one, is uploaded separately with [uploadPhoto].
  Future<Person> createPerson(String siteId, {required String businessId, required String fullName});

  Future<Person> updatePerson(String siteId, String personId, {required String businessId, required String fullName});

  Future<void> deletePerson(String siteId, String personId);

  /// Stores (or replaces) the enrollment photo. The server computes the
  /// face embedding from it once and stores it encrypted; the returned
  /// person carries the new photo reference.
  Future<Person> uploadPhoto(String siteId, String personId, UploadFile file);

  /// The enrollment photo bytes, for display. Photos are administrator-
  /// only on the server and are kept in memory by the UI, never on disk.
  Future<Uint8List> getPhoto(String siteId, String personId);

  /// Enrolls a new person straight from a violation: the violation's
  /// snapshot becomes the enrollment photo and the violation is
  /// attributed to the new person by the same call.
  Future<Person> enrollFromViolation(
    String siteId,
    String violationId, {
    required String businessId,
    required String fullName,
  });

  /// Every violation attributed to the person, newest first. Callers
  /// pass the person's **business id**: `violations.person_id` stores
  /// business ids, and the violations route filters on it directly.
  Future<List<SurveillanceEvent>> getPersonViolations(String siteId, String personId);

  /// The person's dwell totals and episodes at the site's dwell doors.
  Future<PersonDwell> getPersonDwell(String siteId, String personId);

  /// Manually attributes a violation to a person (audit-logged on the
  /// server). This is how an "unknown person" violation gets its identity.
  Future<void> assignViolationToPerson(String siteId, String violationId, String personId);

  /// Removes a manual/automatic attribution; the violation goes back to
  /// "unknown person" — an identity is never invented to fill the gap.
  /// The unlink route is nested under the person, so the person id is
  /// part of the call.
  Future<void> unassignViolation(String siteId, String violationId, String personId);

  /// The monthly per-person report for [month] (`yyyy-MM`), repeat
  /// offenders first, unknown-person clusters listed separately.
  Future<MonthlyPersonReport> getMonthlyReport(String siteId, String month);

  /// The same report as a server-generated .xlsx file.
  Future<Uint8List> exportMonthlyReport(String siteId, String month);

  /// Designates the person for tracking and returns the session.
  ///
  /// NOT YET CONNECTED: no backend track endpoints exist and no relay
  /// carries a designation to the worker's coordinator (designations
  /// are in-process and time-boxed there), so the implementation
  /// throws a [StateError] saying so rather than pretending a session
  /// started. [getTrackSession] answers the same truth locally: nobody
  /// is being tracked through this system yet.
  Future<TrackSession> startTracking(String siteId, String personId);

  /// The current tracking session. Until a backend relay exists this
  /// is always a not-tracking session with
  /// [TrackSession.liveFeedAvailable] false — no positions are
  /// invented.
  Future<TrackSession> getTrackSession(String siteId, String personId);

  /// Ends a designation. Also not connected yet; throws a [StateError]
  /// like [startTracking].
  Future<void> stopTracking(String siteId, String personId);

  /// Live position updates for an active session — the contract the
  /// coordinator feed will fulfil: `person_track` messages on the site
  /// socket carrying a track-session payload. Until the server connects
  /// that feed, implementations return a stream that fails with a
  /// [StateError] and callers must rely on [getTrackSession] snapshots;
  /// a session whose [TrackSession.liveFeedAvailable] is false is never
  /// presented as live.
  Stream<TrackSession> watchTrack(String siteId, String personId);
}
