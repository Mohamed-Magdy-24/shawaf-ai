import 'package:web_socket_channel/web_socket_channel.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/alert_repository.dart';

/// The inbox is a view of persisted violations, not a second event workflow.
///
/// This implementation runs entirely on the core transports: JSON reads
/// that are documents in their own right go through [IApiClient.getRaw]
/// (the violations list and detail, the journey document — the shapes the
/// legacy transport returned whole), mutations through the unwrapping
/// [IApiClient] calls, and every byte download through [MediaApi]. It
/// replaces the legacy-backed implementation one for one.
class AlertRepositoryImpl implements IAlertRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  AlertRepositoryImpl({required IApiClient apiClient, required MediaApi media})
      : _apiClient = apiClient,
        _media = media;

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

  /// The violations list in the three shapes the server has used: a bare
  /// list, a `data` envelope, or a `violations` document — the same shapes
  /// the legacy implementation accepted.
  Future<List<Map<String, dynamic>>> _getViolations(String siteId,
      {String? date}) async {
    final queryParams = <String, String>{'site_id': siteId};
    if (date != null && date.isNotEmpty) queryParams['date'] = date;
    final data = await _apiClient.getRaw('/api/v1/violations',
        queryParams: queryParams);
    if (data is List) {
      return data.cast<Map<String, dynamic>>();
    } else if (data is Map) {
      if (data['data'] is List) {
        return (data['data'] as List).cast<Map<String, dynamic>>();
      } else if (data['violations'] is List) {
        return (data['violations'] as List).cast<Map<String, dynamic>>();
      }
    }
    return [];
  }

  @override
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    final violations = await _getViolations(siteId);
    return violations.map(_toEvent).toList();
  }

  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async {
    final violations = await _getViolations(siteId, date: date);
    return violations.map(_toEvent).toList();
  }

  @override
  Future<SurveillanceEvent> getAlert(String eventId) async =>
      _toEvent(await _getViolationDetail(eventId));

  Future<Map<String, dynamic>> _getViolationDetail(String violationId) async {
    final data =
        await _apiClient.getRaw('/api/v1/violations/$violationId');
    return data is Map<String, dynamic> ? data : <String, dynamic>{};
  }

  @override
  Future<bool> executeAlertAction(String siteId, String eventId, String action, String note) async {
    final cleanAction = action.trim().toUpperCase();
    if ((cleanAction == 'DISMISS' || cleanAction == 'DISMISSED') && note.trim().length < 10) {
      throw ArgumentError('Audit note must be at least 10 characters for DISMISS action');
    }
    // Verify detail and tenant before dispatching a mutation by global violation ID.
    final detail = await _getViolationDetail(eventId);
    if (detail['site_id'] != siteId) {
      throw StateError('Violation does not belong to the selected site');
    }
    final route = switch (cleanAction) {
      'ACKNOWLEDGE' || 'ACKNOWLEDGED' || 'ESCALATE' => 'acknowledge',
      'RESOLVE' || 'RESOLVED' => 'resolve',
      'DISMISS' || 'DISMISSED' => 'dismiss',
      _ => throw ArgumentError('Unsupported alert action'),
    };
    final updated = await _apiClient.post(
        '/api/v1/violations/$eventId/$route',
        body: {'notes': note.trim()});
    final doc = updated is Map<String, dynamic> ? updated : <String, dynamic>{};
    final expected = switch (route) {
      'acknowledge' => 'ACKNOWLEDGED',
      'resolve' => 'RESOLVED',
      _ => 'FALSE_POSITIVE',
    };
    if (doc['id'] != eventId || doc['status'] != expected) {
      throw StateError('Server did not confirm the requested violation state');
    }
    return true;
  }

  @override
  Future<String?> getViolationClipStreamUrl(String eventId) async {
    try {
      final url = await _mintViolationMediaTicket(eventId, 'clip');
      // A minted ticket proves nothing about the file: a violation whose
      // clip is still recording mints fine and would 404 in the player.
      // Probe with a HEAD request, so the caller only streams a URL that
      // answers now; anything else takes the byte path, which can tell
      // "no clip yet" apart from a real failure.
      return await _media.headOk(url) ? url : null;
    } catch (_) {
      return null;
    }
  }

  /// Mints a short-lived media ticket for one evidence asset of a violation
  /// and returns the absolute URL of the asset with the ticket attached. A
  /// media element cannot send an Authorization header, so the ticket in
  /// the URL is the credential; it stays valid for the server's window
  /// (120 s) and may be re-requested inside it. Throws on any failure —
  /// callers fall back to the byte downloads.
  Future<String> _mintViolationMediaTicket(String violationId, String kind) async {
    final response = await _apiClient.post(
        '/api/v1/violations/${Uri.encodeComponent(violationId)}/media-ticket',
        body: {'kind': kind});
    final data = response is Map<String, dynamic>
        ? (response['data'] as Map<String, dynamic>? ?? response)
        : const <String, dynamic>{};
    final path = data['url'] as String?;
    if (path == null || path.isEmpty) {
      throw Exception('Malformed media-ticket response: missing url field');
    }
    return '${_media.baseUrl}$path';
  }

  @override
  Future<List<int>?> getViolationClip(String eventId,
      {bool download = false}) async {
    try {
      return await _media.getBytes(
          '/api/v1/violations/${Uri.encodeComponent(eventId)}/clip${download ? '?download=1' : ''}',
          timeout: const Duration(seconds: 60));
    } on ServerException catch (e) {
      // Null while no clip exists (still recording, or none was recorded).
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<List<int>> getViolationSnapshot(String eventId,
          {bool download = false}) =>
      _media.getBytes(
          '/api/v1/violations/${Uri.encodeComponent(eventId)}/snapshot${download ? '?download=1' : ''}');

  @override
  Future<Map<String, dynamic>> deleteViolation(
      String siteId, String violationId) async {
    final r = await _apiClient
        .delete('/api/v1/sites/$siteId/violations/$violationId');
    return r is Map<String, dynamic> ? r : <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> cleanViolations(String siteId,
      {int? olderThanDays}) async {
    final r = await _apiClient.post(
        '/api/v1/sites/$siteId/violations/clean',
        body: {
          'confirm': 'DELETE',
          if (olderThanDays != null) 'older_than_days': olderThanDays,
        });
    return r is Map<String, dynamic> ? r : <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> getJourney(String siteId, String id) async {
    final body = await _apiClient.getRaw(
        '/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}');
    return body is Map<String, dynamic>
        ? (body['data'] as Map<String, dynamic>? ?? body)
        : <String, dynamic>{};
  }

  @override
  Future<List<int>?> getJourneyClip(String siteId, String id) async {
    try {
      return await _media.getBytes(
          '/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}/clip',
          timeout: const Duration(seconds: 60));
    } on ServerException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    }
  }

  @override
  Future<List<int>?> getJourneyIdentityPhoto(String siteId, String id) async {
    try {
      return await _media.getBytes(
          '/api/v1/sites/${Uri.encodeComponent(siteId)}/journeys/${Uri.encodeComponent(id)}/identity-photo');
    } on ServerException catch (e) {
      if (e.statusCode == 404) return null;
      rethrow;
    } on ForbiddenException {
      // This user may not see biometric photos.
      return null;
    }
  }

  @override
  Future<List<int>> downloadReportExport(String siteId, String format) =>
      _media.getBytes(
          '/api/v1/reports/export?site_id=$siteId&format=${format.toLowerCase()}');

  @override
  WebSocketChannel? connectWebSocket(String siteId, Function(SurveillanceEvent) onEvent) => null;
}
