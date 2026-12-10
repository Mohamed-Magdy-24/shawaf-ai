import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../../cameras/domain/zone_rule.dart';
import '../../domain/entities/infrastructure_snapshot.dart';
import '../../domain/entities/nvr_record.dart';
import '../../domain/entities/saved_zone.dart';
import '../../domain/repositories/infrastructure_repository.dart';

class InfrastructureRepositoryImpl implements IInfrastructureRepository {
  final IApiClient _apiClient;

  InfrastructureRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<InfrastructureSitesSnapshot> getSites() async {
    final response = await _apiClient.get('/api/v1/sites');
    // The same response unwrapping SiteRepositoryImpl applies to this
    // endpoint, copied so the sites page can never drift into a second
    // site shape.
    if (response is List) {
      return InfrastructureSitesSnapshot(
          sites: response.map((e) => Site.fromJson(e as Map<String, dynamic>)).toList());
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['sites']) as List? ?? [];
      return InfrastructureSitesSnapshot(
          sites: list.map((e) => Site.fromJson(e as Map<String, dynamic>)).toList());
    }
    throw Exception('Invalid server response for sites endpoint');
  }

  @override
  Future<InfrastructureZonesSnapshot> getZones(String siteId) async {
    final res = await _apiClient.get('/api/v1/zones', queryParams: {'site_id': siteId});
    // The client returns the unwrapped list for collection endpoints; accept the wrapped form too.
    final list = res is List ? res : (res is Map ? (res['data'] ?? res['zones']) : null);
    if (list is! List) throw const FormatException('Unexpected zones response');
    return InfrastructureZonesSnapshot(siteId: siteId, zones: [
      for (final j in list)
        if (SavedZone.tryParse(j) case final z?) z
    ]);
  }

  @override
  Future<void> saveZoneRule(String siteId, String cameraId, ZoneRule rule) async {
    await _apiClient.put('/api/v1/sites/$siteId/cameras/$cameraId/zone', body: rule.toJson());
  }

  @override
  Future<InfrastructureNvrsSnapshot> getNvrs(String siteId) async {
    final res = await _apiClient.get('/api/v1/sites/$siteId/nvrs');
    if (res is List) {
      return InfrastructureNvrsSnapshot(
          siteId: siteId, nvrs: res.map((e) => NvrRecord.fromJson(e)).toList());
    }
    if (res is Map) {
      final list = (res['data'] ?? res['nvrs']) as List? ?? [];
      return InfrastructureNvrsSnapshot(
          siteId: siteId, nvrs: list.map((e) => NvrRecord.fromJson(e)).toList());
    }
    throw const FormatException('Unexpected nvrs response');
  }

  @override
  Future<String> createNvr(
    String siteId, {
    required String name,
    required String vendor,
    required String host,
    required int port,
    required String username,
    required String password,
  }) async {
    final result = await _apiClient.post('/api/v1/sites/$siteId/nvrs', body: {
      'name': name,
      'vendor': vendor,
      'host_ip': host,
      'port': port,
      'username': username,
      'password': password
    });
    return ((result as Map)['nvr'] as Map)['nvr_id'] as String;
  }

  @override
  Future<void> addCamera(
    String siteId, {
    required String cameraId,
    required String nvrId,
    required String name,
    required String rtspUrl,
  }) async {
    await _apiClient.post('/api/v1/sites/$siteId/cameras', body: {
      'camera_id': cameraId,
      'nvr_id': nvrId,
      'name': name,
      'rtsp_url': rtspUrl
    });
  }

  @override
  Future<Map<String, dynamic>> testCameraConnection(String siteId, String rtspUrl) async {
    final result =
        await _apiClient.post('/api/v1/sites/$siteId/cameras/test-connection', body: {'rtsp_url': rtspUrl});
    return result as Map<String, dynamic>;
  }

  @override
  Future<void> deleteNvr(String siteId, String nvrId) async {
    await _apiClient.delete('/api/v1/sites/$siteId/nvrs/$nvrId');
  }
}
