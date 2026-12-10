import '../../../../core/errors/exceptions.dart';
import '../../../../core/network/api_client.dart';
import '../../domain/entities/camera_detections.dart';
import '../../domain/entities/live_overlay.dart';
import '../../domain/entities/sdp_negotiation.dart';
import '../../domain/repositories/video_repository.dart';

class VideoRepositoryImpl implements IVideoRepository {
  final IApiClient _apiClient;

  VideoRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<SdpNegotiation> negotiateSdp(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  }) async {
    final response = await _negotiateRaw(siteId, cameraId, offerSdp, streamProfile: streamProfile);
    final answerSdp = response['sdp'] as String?;
    if (answerSdp == null || answerSdp.isEmpty) {
      // The viewport threw this itself when it read the raw map; the
      // message and the generic Exception type are unchanged, so the
      // session machine downstream cannot tell the difference.
      throw Exception('Empty SDP answer from edged proxy');
    }
    return SdpNegotiation(
      siteId: siteId,
      cameraId: cameraId,
      streamProfile: streamProfile,
      answerSdp: answerSdp,
    );
  }

  /// The negotiation sequence exactly as CameraRepositoryImpl runs it
  /// for the cameras feature: the per-camera route first, the root
  /// route as the graceful fallback, a refusal rethrown at once.
  Future<Map<String, dynamic>> _negotiateRaw(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  }) async {
    try {
      final response = await _apiClient.post(
        '/api/v1/sites/$siteId/cameras/$cameraId/webrtc',
        body: {
          'sdp': offerSdp,
          'stream': streamProfile,
        },
      );
      if (response is Map<String, dynamic>) {
        return response;
      }
    } on ForbiddenException {
      rethrow;
    } catch (_) {
      // Graceful fallback to root webrtc sdp route
    }
    final response = await _apiClient.post('/api/v1/webrtc/sdp', body: {
      'site_id': siteId,
      'camera_id': cameraId,
      'sdp': offerSdp,
      'stream': streamProfile,
    });
    if (response is Map<String, dynamic>) {
      return response;
    }
    throw Exception('Invalid SDP negotiation response');
  }

  @override
  Future<CameraDetections> getDetections(String siteId, String cameraId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/cameras/$cameraId/detections');
    return CameraDetections(
      overlay: LiveOverlay.parse(response),
      reason: (response is Map ? response['reason'] : null) as String?,
    );
  }
}
