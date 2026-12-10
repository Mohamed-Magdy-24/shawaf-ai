import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../domain/entities/timeline_snapshot.dart';
import '../../domain/repositories/timeline_repository.dart';

class TimelineRepositoryImpl implements ITimelineRepository {
  final IApiClient _apiClient;

  TimelineRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<TimelineSnapshot> getTimeline(String siteId) async {
    final responses = await Future.wait<dynamic>([
      _apiClient.get('/api/v1/violations', queryParams: {'site_id': siteId}),
      _apiClient.get('/api/v1/sites/$siteId/cameras'),
    ]);
    return TimelineSnapshot(
      siteId: siteId,
      alerts: _listOf(responses[0], const ['violations', 'alerts']).map((e) => _toEvent(e as Map<String, dynamic>)).toList(),
      cameras: _listOf(responses[1], const ['cameras']).map((e) => Camera.fromJson(e as Map<String, dynamic>)).toList(),
    );
  }

  /// The same list unwrapping the overview repository applies to these
  /// reads: the client already returns a bare list for most resources, a
  /// map wraps its list under `data` or the resource's own key. Copied so
  /// the timeline pages can never drift into a second response shape.
  List<dynamic> _listOf(dynamic response, List<String> keys) {
    if (response is List) return response;
    if (response is Map) {
      final data = response['data'];
      if (data is List) return data;
      for (final key in keys) {
        final value = response[key];
        if (value is List) return value;
      }
    }
    return const [];
  }

  /// The inbox mapping, copied from AlertRepositoryImpl (as the overview
  /// repository copied it): the timeline is a view of the same persisted
  /// violations, never a second event shape.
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
}
