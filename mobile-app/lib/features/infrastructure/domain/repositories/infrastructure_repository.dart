import '../../../cameras/domain/zone_rule.dart';
import '../entities/infrastructure_snapshot.dart';

abstract class IInfrastructureRepository {
  /// The sites on this server, read from the server.
  Future<InfrastructureSitesSnapshot> getSites();

  /// Every zone saved on one site's cameras.
  Future<InfrastructureZonesSnapshot> getZones(String siteId);

  /// Replaces one camera's saved zone rule with the operator's edit.
  Future<void> saveZoneRule(String siteId, String cameraId, ZoneRule rule);

  /// The recorders registered for one site.
  Future<InfrastructureNvrsSnapshot> getNvrs(String siteId);

  /// Saves a recorder from the values the operator typed and returns its
  /// server id. Nothing is defaulted client-side beyond what the page
  /// itself already supplied.
  Future<String> createNvr(
    String siteId, {
    required String name,
    required String vendor,
    required String host,
    required int port,
    required String username,
    required String password,
  });

  /// Saves one camera row for a recorder channel.
  Future<void> addCamera(
    String siteId, {
    required String cameraId,
    required String nvrId,
    required String name,
    required String rtspUrl,
  });

  /// Probes one channel address and returns the server's stage report.
  Future<Map<String, dynamic>> testCameraConnection(String siteId, String rtspUrl);

  /// Removes a saved recorder. Cameras already added from it are not touched.
  Future<void> deleteNvr(String siteId, String nvrId);
}
