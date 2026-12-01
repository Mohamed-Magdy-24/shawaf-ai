import '../../../../core/errors/exceptions.dart';
import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/camera_repository.dart';

class CameraRepositoryImpl implements ICameraRepository {
  final IApiClient _apiClient;

  CameraRepositoryImpl({required IApiClient apiClient})
      : _apiClient = apiClient;

  @override
  Future<List<Camera>> getCameras(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/cameras');
    if (response is List) {
      return response
          .map((e) => Camera.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['cameras']) as List? ?? [];
      return list
          .map((e) => Camera.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    return [];
  }

  @override
  Future<Camera> registerCamera(
    String siteId, {
    required String name,
    required String rtspUrl,
    required int fpsTarget,
    String? nvrId,
    String? onvifHost,
    List<Map<String, dynamic>>? zones,
  }) async {
    final payload = {
      'name': name,
      'rtsp_url': rtspUrl,
      'fps_target': fpsTarget,
      if (nvrId != null && nvrId.isNotEmpty) 'nvr_id': nvrId,
      if (onvifHost != null && onvifHost.isNotEmpty) 'onvif_host': onvifHost,
      if (zones != null) 'zones': zones,
    };
    final response =
        await _apiClient.post('/api/v1/sites/$siteId/cameras', body: payload);
    if (response is Map<String, dynamic>) {
      final data = (response['camera'] ?? response['data'] ?? response)
          as Map<String, dynamic>;
      final inference = response['inference'] as Map<String, dynamic>? ?? {};
      return Camera.fromJson({
        ...data,
        'inference_status': inference['status'],
        'inference_message': inference['error'] ?? inference['note']
      });
    }
    throw Exception('Failed to register camera');
  }

  @override
  Future<List<Zone>> getZones(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/zones');
    if (response is List) {
      return response
          .map((e) => Zone.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['zones']) as List? ?? [];
      return list.map((e) => Zone.fromJson(e as Map<String, dynamic>)).toList();
    }
    return [];
  }

  @override
  Future<Map<String, dynamic>> requestWebRTCSdp(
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
  Future<Map<String, dynamic>> testCameraConnection(
    String siteId,
    Map<String, dynamic> probePayload,
  ) async {
    final response = await _apiClient.post(
      '/api/v1/sites/$siteId/cameras/test-connection',
      body: probePayload,
    );
    if (response is Map<String, dynamic>) {
      return (response['data'] ?? response) as Map<String, dynamic>;
    }
    throw Exception('Failed to test camera RTSP connection');
  }

  @override
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload) async {
    final response = await _apiClient.post('/api/v1/sites/$siteId/cameras/onvif-discover', body: payload);
    if (response is Map<String, dynamic>) return (response['data'] ?? response) as Map<String, dynamic>;
    throw Exception('Failed to read the camera over ONVIF');
  }

  @override
  Future<List<NVR>> getNVRs(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/nvrs');
    if (response is List) {
      return response
          .map((e) => NVR.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    throw Exception('Invalid server response for NVRs');
  }

  @override
  Future<NVR> registerNVR(
      String siteId, Map<String, dynamic> nvrPayload) async {
    final response =
        await _apiClient.post('/api/v1/sites/$siteId/nvrs', body: nvrPayload);
    if (response is Map<String, dynamic>) {
      return NVR.fromJson(response);
    }
    throw Exception('Failed to register NVR');
  }
}
