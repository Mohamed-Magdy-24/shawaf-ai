import 'package:web_socket_channel/web_socket_channel.dart';
import '../../../../models/models.dart';

abstract class IAlertRepository {
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId);
  /// One violation by id, so a detail link works after a reload.
  Future<SurveillanceEvent> getAlert(String eventId);
  Future<bool> executeAlertAction(
    String siteId,
    String eventId,
    String action,
    String note,
  );
  WebSocketChannel? connectWebSocket(
    String siteId,
    Function(SurveillanceEvent) onEvent,
  );
}
