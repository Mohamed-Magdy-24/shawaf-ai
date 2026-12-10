import '../entities/camera_detections.dart';
import '../entities/sdp_negotiation.dart';

abstract class IVideoRepository {
  /// Negotiates one WebRTC offer for one camera through the edged proxy
  /// and returns the answer. Throws a ForbiddenException when the
  /// account cannot view the camera.
  Future<SdpNegotiation> negotiateSdp(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  });

  /// The worker's latest detections overlay for one camera.
  Future<CameraDetections> getDetections(String siteId, String cameraId);
}
