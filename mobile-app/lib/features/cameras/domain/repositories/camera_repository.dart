import '../../../../models/models.dart';

abstract class ICameraRepository {
  Future<List<Camera>> getCameras(String siteId);
  Future<Camera> registerCamera(
    String siteId, {
    required String name,
    required String rtspUrl,
    required int fpsTarget,
    String? nvrId,
    String? onvifHost,
    List<Map<String, dynamic>>? zones,
  });
  Future<List<Zone>> getZones(String siteId);
  Future<Map<String, dynamic>> requestWebRTCSdp(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  });
  Future<Map<String, dynamic>> testCameraConnection(
    String siteId,
    Map<String, dynamic> probePayload,
  );
  /// Asks the camera at the given address which streams it offers (ONVIF). Throws when it cannot.
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload);
  Future<List<NVR>> getNVRs(String siteId);
  Future<NVR> registerNVR(String siteId, Map<String, dynamic> nvrPayload);
}
