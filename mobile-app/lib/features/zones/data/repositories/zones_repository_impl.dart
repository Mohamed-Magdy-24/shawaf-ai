import '../../../../core/network/api_client.dart';
import '../../domain/entities/camera_calibration.dart';
import '../../domain/entities/door.dart';
import '../../domain/entities/zone.dart';
import '../../domain/repositories/zones_repository.dart';

/// Zones v2 contracts, aligned with the backend merged in PR #17
/// (`backend/internal/presentation/httpapi/zone_v2_handlers.go`). The
/// legacy `/api/v1/zones` endpoints model the old per-camera screen
/// polygons and cannot express floor-map zones, so the floor plan lives
/// in the site subtree:
///
///   GET    /api/v1/sites/{siteId}/zones-v2            -> {"zones": [zone]}
///   POST   /api/v1/sites/{siteId}/zones-v2            -> 201 {"zone": zone}
///   GET    /api/v1/sites/{siteId}/zones-v2/{zoneId}   -> {"zone": zone}
///   PUT    /api/v1/sites/{siteId}/zones-v2/{zoneId}   -> {"zone": zone}
///   DELETE /api/v1/sites/{siteId}/zones-v2/{zoneId}   -> {"deleted": true}
///   (same shape for /api/v1/sites/{siteId}/doors[/{doorId}],
///    with "doors"/"door" wrappers)
///   GET    /api/v1/sites/{siteId}/cameras/{cameraId}/calibration
///          -> {"calibration": calibration | null}
///   PUT    /api/v1/sites/{siteId}/cameras/{cameraId}/calibration
///          -> {"calibration": calibration}
///   DELETE /api/v1/sites/{siteId}/cameras/{cameraId}/calibration
///          -> {"calibration": null}
///
/// Writes are admin-only (403 for operators). A duplicate id on create is
/// a 409 (ZONE_EXISTS / DOOR_EXISTS); an unknown camera on calibration
/// PUT is a 404. Errors arrive as
/// {"error": {"code": ..., "message": ..., "details": {...}}} and the
/// ApiClient surfaces the message as a ServerException. When the
/// floor-plan store is not wired on the server, the zone/door/calibration
/// handlers answer 503 UNAVAILABLE and the cubits show their error state.
///
/// The backend has no bulk calibration-status endpoint, so
/// [getCalibrationStatuses] composes one from two real routes: the site
/// camera list (`GET /api/v1/sites/{siteId}/cameras` -> {"cameras": [...]})
/// plus one calibration GET per camera.
class ZonesRepositoryImpl implements IZonesRepository {
  final IApiClient _apiClient;

  ZonesRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  static String _zones(String siteId) => '/api/v1/sites/$siteId/zones-v2';
  static String _doors(String siteId) => '/api/v1/sites/$siteId/doors';
  static String _siteCameras(String siteId) => '/api/v1/sites/$siteId/cameras';
  static String _calibration(String siteId, String cameraId) =>
      '/api/v1/sites/$siteId/cameras/$cameraId/calibration';

  /// Collection endpoints answer wrapped: {"zones": [...]}, {"doors": [...]},
  /// {"cameras": [...]} (a bare list is also accepted).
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

  /// Unwraps a single-resource envelope ({"zone": {...}} and friends). A
  /// missing/null envelope value leaves [fallback] as the result, matching
  /// the previous behaviour for bodyless answers.
  Map<String, dynamic>? _unwrap(dynamic response, String key) {
    final map = _map(response);
    final v = map[key];
    if (v == null) return null;
    return (v as Map).cast<String, dynamic>();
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
    // 201 {"zone": {...}}: the server's copy wins — it carries the tuning
    // defaults the engine applied. A bodyless answer leaves the submitted
    // zone as the saved one.
    final saved = _unwrap(response, 'zone');
    return saved == null ? zone : Zone.fromJson(saved);
  }

  @override
  Future<Zone> updateZone(String siteId, Zone zone) async {
    final response = await _apiClient.put('${_zones(siteId)}/${zone.id}',
        body: zone.toJson());
    final saved = _unwrap(response, 'zone');
    return saved == null ? zone : Zone.fromJson(saved);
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
    final saved = _unwrap(response, 'door');
    return saved == null ? door : Door.fromJson(saved);
  }

  @override
  Future<Door> updateDoor(String siteId, Door door) async {
    final response = await _apiClient.put('${_doors(siteId)}/${door.id}',
        body: door.toJson());
    final saved = _unwrap(response, 'door');
    return saved == null ? door : Door.fromJson(saved);
  }

  @override
  Future<void> deleteDoor(String siteId, String doorId) =>
      _apiClient.delete('${_doors(siteId)}/$doorId');

  @override
  Future<List<CameraCalibrationStatus>> getCalibrationStatuses(
      String siteId) async {
    // No bulk status endpoint exists on the backend: enumerate the site's
    // cameras from the real camera-list route, then read each camera's
    // calibration. A camera counts as calibrated once it stores the 4
    // correspondences the engine needs to compute its homography; the
    // backend returns the correspondences only (no homography or
    // reprojection numbers), so reprojection stays null.
    final response = await _apiClient.get(_siteCameras(siteId));
    final statuses = <CameraCalibrationStatus>[];
    for (final j in _list(response, 'cameras')) {
      final row = (j as Map).cast<String, dynamic>();
      final cameraId = '${row['camera_id'] ?? row['id'] ?? ''}';
      if (cameraId.isEmpty) continue;
      final calibration = await _fetchCalibration(siteId, cameraId);
      final pointCount = calibration?.points.length ?? 0;
      statuses.add(CameraCalibrationStatus(
        cameraId: cameraId,
        cameraName: row['name'] as String? ?? '',
        pointCount: pointCount,
        hasHomography: pointCount >= 4,
      ));
    }
    return statuses;
  }

  /// The calibration stored for one camera, or null when the server
  /// answers {"calibration": null} (nothing stored yet).
  Future<CameraCalibration?> _fetchCalibration(
      String siteId, String cameraId) async {
    final response = await _apiClient.get(_calibration(siteId, cameraId));
    final saved = _unwrap(response, 'calibration');
    if (saved == null) return null;
    return CameraCalibration.fromJson(saved);
  }

  @override
  Future<CameraCalibration> getCalibration(
      String siteId, String cameraId) async {
    final calibration = await _fetchCalibration(siteId, cameraId);
    // An unset calibration is a normal state, not an error: the flow
    // opens on an empty correspondence set for this camera.
    return calibration ??
        CameraCalibration(cameraId: cameraId, cameraName: '');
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
    // The saved calibration must come back from the server ({"calibration":
    // {...}}): it is the stored copy the operator just wrote. A bodyless
    // or null answer is a contract violation, not a success.
    final saved = _unwrap(response, 'calibration');
    if (saved == null) {
      throw Exception('Invalid server response for calibration endpoint');
    }
    return CameraCalibration.fromJson(saved);
  }
}
