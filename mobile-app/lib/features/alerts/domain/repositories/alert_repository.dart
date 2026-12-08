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
  /// exists yet (still recording, or none was recorded).
  Future<List<int>?> getViolationClip(String eventId);
  WebSocketChannel? connectWebSocket(
    String siteId,
    Function(SurveillanceEvent) onEvent,
  );
}
