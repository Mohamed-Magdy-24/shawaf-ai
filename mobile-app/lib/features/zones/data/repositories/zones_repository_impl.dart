import '../../../../core/network/api_client.dart';
import '../../domain/entities/camera_calibration.dart';
import '../../domain/entities/door.dart';
import '../../domain/entities/zone.dart';
import '../../domain/repositories/zones_repository.dart';

/// Zones v2 contracts. The legacy `/api/v1/zones` endpoints model the old
/// per-camera screen polygons and cannot express floor-map zones, so v2
/// gets its own resource tree:
///
///   GET    /api/v2/sites/{site}/zones
///   POST   /api/v2/sites/{site}/zones
///   PUT    /api/v2/sites/{site}/zones/{zoneId}
///   DELETE /api/v2/sites/{site}/zones/{zoneId}
///   (same shape for /doors)
///   GET    /api/v2/sites/{site}/camera-calibrations
///   GET    /api/v2/sites/{site}/cameras/{cameraId}/calibration
///   PUT    /api/v2/sites/{site}/cameras/{cameraId}/calibration
///
/// Until the backend serves them, every call fails and the cubits surface
/// that as an honest error state — nothing here invents data.
class ZonesRepositoryImpl implements IZonesRepository {
  final IApiClient _apiClient;

  ZonesRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  static String _zones(String siteId) => '/api/v2/sites/$siteId/zones';
  static String _doors(String siteId) => '/api/v2/sites/$siteId/doors';
  static String _calibration(String siteId, String cameraId) =>
      '/api/v2/sites/$siteId/cameras/$cameraId/calibration';

  /// Collection endpoints answer with a bare list or a wrapped one.
  List<dynamic> _list(dynamic response, String key) {
    if (response is List) return response;
    if (response is Map) {
      final v = response[key] ?? response['data'];
      if (v is List) return v;
    }
    throw Exception('Invalid server response for zones v2 endpoint');
  }

  Map<String, dynamic> _map(dynamic response) {
    if (response is Map) return response.cast<String, dynamic>();
    throw Exception('Invalid server response for zones v2 endpoint');
  }

  @override
  Future<List<Zone>> getZones(String siteId) async {
    final response = await _apiClient.get(_zones(siteId));
    return [
      for (final j in _list(response, 'zones'))
        Zone.fromJson((j as Map).cast<String, dynamic>())
    ];
  }

  @override
  Future<Zone> createZone(String siteId, Zone zone) async {
    final response =
        await _apiClient.post(_zones(siteId), body: zone.toJson());
    // A server that answers 201 with no body leaves the submitted zone as
    // the saved one; with a body, the server's copy (and its id) wins.
    return response is Map
        ? Zone.fromJson(response.cast<String, dynamic>())
        : zone;
  }

  @override
  Future<Zone> updateZone(String siteId, Zone zone) async {
    final response = await _apiClient.put('${_zones(siteId)}/${zone.id}',
        body: zone.toJson());
    return response is Map
        ? Zone.fromJson(response.cast<String, dynamic>())
        : zone;
  }

  @override
  Future<void> deleteZone(String siteId, String zoneId) =>
      _apiClient.delete('${_zones(siteId)}/$zoneId');

  @override
  Future<List<Door>> getDoors(String siteId) async {
    final response = await _apiClient.get(_doors(siteId));
    return [
      for (final j in _list(response, 'doors'))
        Door.fromJson((j as Map).cast<String, dynamic>())
    ];
  }

  @override
  Future<Door> createDoor(String siteId, Door door) async {
    final response =
        await _apiClient.post(_doors(siteId), body: door.toJson());
    return response is Map
        ? Door.fromJson(response.cast<String, dynamic>())
        : door;
  }

  @override
  Future<Door> updateDoor(String siteId, Door door) async {
    final response = await _apiClient.put('${_doors(siteId)}/${door.id}',
        body: door.toJson());
    return response is Map
        ? Door.fromJson(response.cast<String, dynamic>())
        : door;
  }

  @override
  Future<void> deleteDoor(String siteId, String doorId) =>
      _apiClient.delete('${_doors(siteId)}/$doorId');

  @override
  Future<List<CameraCalibrationStatus>> getCalibrationStatuses(
      String siteId) async {
    final response =
        await _apiClient.get('/api/v2/sites/$siteId/camera-calibrations');
    return [
      for (final j in _list(response, 'cameras'))
        CameraCalibrationStatus.fromJson((j as Map).cast<String, dynamic>())
    ];
  }

  @override
  Future<CameraCalibration> getCalibration(
      String siteId, String cameraId) async {
    final response = await _apiClient.get(_calibration(siteId, cameraId));
    return CameraCalibration.fromJson(_map(response));
  }

  @override
  Future<CameraCalibration> saveCalibration(String siteId, String cameraId,
      List<CalibrationPoint> points) async {
    final response = await _apiClient.put(
      _calibration(siteId, cameraId),
      body: {
        'correspondences': [for (final p in points) p.toJson()],
      },
    );
    // The saved calibration must come back from the server: it carries the
    // computed homography and reprojection error, which the client cannot
    // invent. A bodyless answer is therefore an error, not a success.
    return CameraCalibration.fromJson(_map(response));
  }
}
