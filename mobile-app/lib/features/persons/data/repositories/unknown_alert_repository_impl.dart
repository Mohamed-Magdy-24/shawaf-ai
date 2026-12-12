import 'dart:typed_data';

import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../domain/entities/unknown_alert.dart';
import '../../domain/repositories/unknown_alert_repository.dart';

/// Unknown-alert queue contracts, aligned with the roles backend
/// (slice 1, merged 2026-12-11):
///
///   GET  /api/v1/sites/{siteId}/unknown-alerts?status=&severity=&identity_status=
///        -> {"alerts": [alert]} (pending first, critical first)
///   POST /api/v1/sites/{siteId}/unknown-alerts/{id}/enroll
///        body {"business_id", "full_name", "role_id"?}
///        -> 201 {"person": ..., "alert": alert}
///   POST /api/v1/sites/{siteId}/unknown-alerts/{id}/visit
///        body {"visitor_name", "host_name", "purpose", "valid_from",
///              "valid_until", "allowed_zone_ids"}
///        -> 201 {"visit": visit, "alert": alert}
///   POST /api/v1/sites/{siteId}/unknown-alerts/{id}/dismiss
///        body {"reason"} -> alert
///   GET  /api/v1/sites/{siteId}/person-roles -> {"roles": [role]}
///
/// Resolving an already-resolved alert answers 409 with its current
/// status; that error travels to the operator unchanged.
///
/// Evidence bytes follow the violation convention
/// (`GET .../unknown-alerts/{id}/snapshot|clip`). The slice 1 backend
/// stores snapshot/clip paths on the alert but does not serve them
/// yet, so until that small endpoint lands the queue shows its honest
/// "evidence unavailable" state instead of a broken image.
class UnknownAlertRepositoryImpl implements IUnknownAlertRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  UnknownAlertRepositoryImpl({required IApiClient apiClient, required MediaApi media})
      : _apiClient = apiClient,
        _media = media;

  static String _alerts(String siteId) => '/api/v1/sites/$siteId/unknown-alerts';
  static String _alert(String siteId, String alertId) => '${_alerts(siteId)}/$alertId';

  List<dynamic> _list(dynamic response, String key) {
    if (response is List) return response;
    if (response is Map) {
      final v = response[key] ?? response['data'];
      if (v is List) return v;
    }
    throw Exception('Invalid server response for unknown alerts endpoint');
  }

  UnknownAlert _alertOf(dynamic response) {
    if (response is Map) {
      final v = response['alert'] ?? response['data'] ?? response;
      if (v is Map) return UnknownAlert.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for unknown alerts endpoint');
  }

  @override
  Future<List<UnknownAlert>> getAlerts(
    String siteId, {
    String? status,
    String? severity,
    String? identityStatus,
  }) async {
    final response = await _apiClient.get(
      _alerts(siteId),
      queryParams: {
        if (status != null) 'status': status,
        if (severity != null) 'severity': severity,
        if (identityStatus != null) 'identity_status': identityStatus,
      },
    );
    return [
      for (final a in _list(response, 'alerts'))
        UnknownAlert.fromJson((a as Map).cast<String, dynamic>()),
    ];
  }

  @override
  Future<List<RoleOption>> getRoles(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/person-roles');
    return [
      for (final r in _list(response, 'roles'))
        RoleOption.fromJson((r as Map).cast<String, dynamic>()),
    ];
  }

  @override
  Future<UnknownAlert> enrollFromAlert(
    String siteId,
    String alertId, {
    required String businessId,
    required String fullName,
    String? roleId,
  }) async =>
      _alertOf(await _apiClient.post(
        '${_alert(siteId, alertId)}/enroll',
        body: {
          'business_id': businessId,
          'full_name': fullName,
          if (roleId != null && roleId.isNotEmpty) 'role_id': roleId,
        },
      ));

  @override
  Future<({UnknownAlert alert, Visit visit})> markAsVisit(
    String siteId,
    String alertId, {
    String visitorName = '',
    String hostName = '',
    String purpose = '',
    required DateTime validFrom,
    required DateTime validUntil,
    List<String> allowedZoneIds = const [],
  }) async {
    final response = await _apiClient.post(
      '${_alert(siteId, alertId)}/visit',
      body: {
        'visitor_name': visitorName,
        'host_name': hostName,
        'purpose': purpose,
        'valid_from': validFrom.toUtc().toIso8601String(),
        'valid_until': validUntil.toUtc().toIso8601String(),
        'allowed_zone_ids': allowedZoneIds,
      },
    );
    if (response is Map && response['visit'] is Map) {
      return (
        alert: _alertOf(response),
        visit: Visit.fromJson((response['visit'] as Map).cast<String, dynamic>()),
      );
    }
    throw Exception('Invalid server response for unknown alerts endpoint');
  }

  @override
  Future<UnknownAlert> dismiss(String siteId, String alertId, {required String reason}) async =>
      _alertOf(await _apiClient.post(
        '${_alert(siteId, alertId)}/dismiss',
        body: {'reason': reason},
      ));

  @override
  Future<Uint8List> getAlertSnapshot(String siteId, String alertId) =>
      _media.getBytes('${_alert(siteId, alertId)}/snapshot');

  @override
  Future<Uint8List> getAlertClip(String siteId, String alertId) =>
      _media.getBytes('${_alert(siteId, alertId)}/clip');
}
