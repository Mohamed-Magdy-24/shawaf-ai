import 'package:web_socket_channel/web_socket_channel.dart';
import '../../../../services/api_service.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/alert_repository.dart';

/// The inbox is a view of persisted violations, not a second event workflow.
class AlertRepositoryImpl implements IAlertRepository {
  final ApiService _api;
  AlertRepositoryImpl({required ApiService apiService}) : _api = apiService;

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
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    final violations = await _api.getViolations(siteId);
    return violations.map(_toEvent).toList();
  }

  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async {
    final violations = await _api.getViolations(siteId, date: date);
    return violations.map(_toEvent).toList();
  }

  @override
  Future<SurveillanceEvent> getAlert(String eventId) async => _toEvent(await _api.getViolationDetail(eventId));

  @override
  Future<bool> executeAlertAction(String siteId, String eventId, String action, String note) async {
    final cleanAction = action.trim().toUpperCase();
    if ((cleanAction == 'DISMISS' || cleanAction == 'DISMISSED') && note.trim().length < 10) {
      throw ArgumentError('Audit note must be at least 10 characters for DISMISS action');
    }
    // Verify detail and tenant before dispatching a mutation by global violation ID.
    final detail = await _api.getViolationDetail(eventId);
    if (detail['site_id'] != siteId) {
      throw StateError('Violation does not belong to the selected site');
    }
    final route = switch (cleanAction) {
      'ACKNOWLEDGE' || 'ACKNOWLEDGED' || 'ESCALATE' => 'acknowledge',
      'RESOLVE' || 'RESOLVED' => 'resolve',
      'DISMISS' || 'DISMISSED' => 'dismiss',
      _ => throw ArgumentError('Unsupported alert action'),
    };
    final updated = await _api.transitionViolation(eventId, route, notes: note.trim());
    final expected = switch (route) {
      'acknowledge' => 'ACKNOWLEDGED',
      'resolve' => 'RESOLVED',
      _ => 'FALSE_POSITIVE',
    };
    if (updated['id'] != eventId || updated['status'] != expected) {
      throw StateError('Server did not confirm the requested violation state');
    }
    return true;
  }

  @override
  WebSocketChannel? connectWebSocket(String siteId, Function(SurveillanceEvent) onEvent) => null;
}
