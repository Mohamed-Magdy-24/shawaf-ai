import 'dart:ui' show Offset;
import '../../../../core/network/api_client.dart';
import '../../domain/camera_rows.dart';
import '../../domain/entities/system_snapshots.dart';
import '../../domain/keep_clear_area.dart';
import '../../domain/repositories/settings_repository.dart';

/// The Settings reads and writes over `IApiClient`. Every endpoint,
/// body and unwrapping is copied from the page and cards it replaces.
class SettingsRepositoryImpl implements ISettingsRepository {
  final IApiClient _apiClient;

  SettingsRepositoryImpl({required IApiClient apiClient})
      : _apiClient = apiClient;

  @override
  Future<AccountsSnapshot> getAccounts() async {
    final r = await _apiClient.get('/api/v1/admin/accounts');
    return AccountsSnapshot(accounts: [
      for (final a in (r as Map)['accounts'] as List)
        Map<String, dynamic>.from(a as Map),
    ]);
  }

  @override
  Future<void> accountAction(Map<String, dynamic> body) async {
    await _apiClient.post('/api/v1/admin/accounts', body: body);
  }

  String _identityPath(String siteId) =>
      '/api/v1/sites/$siteId/identity-settings';

  @override
  Future<Map<String, dynamic>> getIdentitySettings(String siteId) async =>
      Map<String, dynamic>.from(
          await _apiClient.get(_identityPath(siteId)) as Map);

  @override
  Future<Map<String, dynamic>> saveIdentitySettings(
          String siteId, Map<String, dynamic> body) async =>
      Map<String, dynamic>.from(
          await _apiClient.put(_identityPath(siteId), body: body) as Map);

  @override
  Future<Map<String, dynamic>> getRetention(String siteId) async =>
      Map<String, dynamic>.from(
          await _apiClient.get('/api/v1/sites/$siteId/retention') as Map);

  @override
  Future<void> saveRetention(String siteId, int evidenceDays) async {
    await _apiClient.put('/api/v1/sites/$siteId/retention',
        body: {'evidence_days': evidenceDays});
  }

  @override
  Future<Map<String, dynamic>> getShifts(String siteId) async {
    final res = await _apiClient.get('/api/v1/sites/$siteId/shifts');
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> saveShifts(
      String siteId, List<Map<String, String>> rows) async {
    final res = await _apiClient.put('/api/v1/sites/$siteId/shifts', body: {
      'shifts': [
        for (final r in rows)
          {'name': r['name']!.trim(), 'start': r['start'], 'end': r['end']}
      ]
    });
    return res is Map ? Map<String, dynamic>.from(res) : <String, dynamic>{};
  }

  @override
  Future<Map<String, dynamic>> getSafetyRules(String siteId) async =>
      Map<String, dynamic>.from(
          await _apiClient.get('/api/v1/sites/$siteId/safety/rules') as Map);

  @override
  Future<Map<String, dynamic>> getSafetySignals(String siteId) async =>
      Map<String, dynamic>.from(
          await _apiClient.get('/api/v1/sites/$siteId/safety/signals') as Map);

  @override
  Future<void> setSafetyRule(String siteId, String rule, bool enabled) async {
    await _apiClient.put('/api/v1/sites/$siteId/safety/rules/$rule',
        body: {'enabled': enabled});
  }

  @override
  Future<void> reviewSafetySignal(
      String siteId, String signalId, String status) async {
    await _apiClient.post('/api/v1/sites/$siteId/safety/signals/$signalId/review',
        body: {'status': status});
  }

  @override
  Future<List<Map<String, dynamic>>> getCameras(String siteId) async =>
      cameraRows(await _apiClient.get('/api/v1/sites/$siteId/cameras'));

  @override
  Future<List<Offset>?> getKeepClearArea(
          String siteId, String cameraId) async =>
      parseKeepClear((await _apiClient
              .get('/api/v1/sites/$siteId/cameras/$cameraId/keep-clear')
          as Map)['area']);

  @override
  Future<void> saveKeepClearArea(
      String siteId, String cameraId, List<Offset>? area) async {
    if (area == null) {
      await _apiClient.delete('/api/v1/sites/$siteId/cameras/$cameraId/keep-clear');
    } else {
      await _apiClient.put('/api/v1/sites/$siteId/cameras/$cameraId/keep-clear',
          body: {
            'area': [
              for (final o in area) [o.dx, o.dy]
            ]
          });
    }
  }
}
