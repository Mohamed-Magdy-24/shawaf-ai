import '../entities/camera_calibration.dart';
import '../entities/door.dart';
import '../entities/zone.dart';

/// Floor-map zones, doors and camera calibrations for one site, as the
/// zones v2 engine defines them (polygons and tripwires in floor metres).
abstract class IZonesRepository {
  Future<List<Zone>> getZones(String siteId);
  Future<Zone> createZone(String siteId, Zone zone);
  Future<Zone> updateZone(String siteId, Zone zone);
  Future<void> deleteZone(String siteId, String zoneId);

  Future<List<Door>> getDoors(String siteId);
  Future<Door> createDoor(String siteId, Door door);
  Future<Door> updateDoor(String siteId, Door door);
  Future<void> deleteDoor(String siteId, String doorId);

  /// Calibration summary for every camera of the site.
  Future<List<CameraCalibrationStatus>> getCalibrationStatuses(String siteId);

  /// One camera's correspondences, homography and reprojection numbers.
  Future<CameraCalibration> getCalibration(String siteId, String cameraId);

  /// Stores the correspondences; the server computes the homography with
  /// the same DLT as `zones_v2.geometry.estimate_homography` and returns it
  /// with its reprojection error, which is what this future resolves to.
  Future<CameraCalibration> saveCalibration(
      String siteId, String cameraId, List<CalibrationPoint> points);
}
