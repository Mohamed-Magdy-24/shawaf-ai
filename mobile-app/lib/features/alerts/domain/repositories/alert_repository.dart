import 'package:web_socket_channel/web_socket_channel.dart';
import '../../../../models/models.dart';

abstract class IAlertRepository {
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId);

  /// The violations of one calendar day (yyyy-MM-dd) in the site's timezone, as the server counts it.
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date);

  /// One violation by id, so a detail link works after a reload.
  Future<SurveillanceEvent> getAlert(String eventId);
  Future<bool> executeAlertAction(
    String siteId,
    String eventId,
    String action,
    String note,
  );

  /// Absolute URL that streams one violation's clip through a media ticket,
  /// so the player needs no Authorization header. Null when the server
  /// cannot issue a usable ticket right now — the caller then falls back
  /// to [getViolationClip].
  Future<String?> getViolationClipStreamUrl(String eventId);

  /// The clip bytes through the authenticated download. Null while no clip
  /// exists yet (still recording, or none was recorded). [download] asks
  /// the server for the attachment form of the same bytes.
  Future<List<int>?> getViolationClip(String eventId, {bool download = false});

  /// The snapshot bytes of one violation. [download] asks the server for
  /// the attachment form of the same bytes.
  Future<List<int>> getViolationSnapshot(String eventId,
      {bool download = false});

  /// Admin only: deletes one violation, its event row and its snapshot and
  /// clip files. Returns the server's summary document.
  Future<Map<String, dynamic>> deleteViolation(
      String siteId, String violationId);

  /// Admin only: deletes every violation of the site (or those older than
  /// [olderThanDays]) with their files. Returns the server's summary
  /// document (violation and file counts).
  Future<Map<String, dynamic>> cleanViolations(String siteId,
      {int? olderThanDays});

  /// One cross-camera incident (journey) with its stops and linked
  /// violations, as the server document.
  Future<Map<String, dynamic>> getJourney(String siteId, String id);

  /// The combined clip of an incident; null while none exists.
  Future<List<int>?> getJourneyClip(String siteId, String id);

  /// The head crop that matched the person on an incident, or null when
  /// there is none or this user may not see biometric photos.
  Future<List<int>?> getJourneyIdentityPhoto(String siteId, String id);

  /// The violations report as a file (CSV or XLSX raw bytes).
  Future<List<int>> downloadReportExport(String siteId, String format);

  WebSocketChannel? connectWebSocket(
    String siteId,
    Function(SurveillanceEvent) onEvent,
  );
}
