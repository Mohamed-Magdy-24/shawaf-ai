import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../domain/entities/operations_snapshot.dart';
import '../../domain/repositories/operations_repository.dart';

class OperationsRepositoryImpl implements IOperationsRepository {
  final IApiClient _apiClient;

  OperationsRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<OperationsSnapshot> getOperations(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/cameras');
    return OperationsSnapshot(siteId: siteId, cameras: _camerasOf(response));
  }

  /// The same response unwrapping CameraRepositoryImpl applies to this
  /// endpoint: the client already returns a bare list for most resources,
  /// a map wraps its list under `data` or the resource's own key. Copied
  /// so the operations pages can never drift into a second camera shape.
  List<Camera> _camerasOf(dynamic response) {
    if (response is List) {
      return response.map((e) => Camera.fromJson(e as Map<String, dynamic>)).toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['cameras']) as List? ?? [];
      return list.map((e) => Camera.fromJson(e as Map<String, dynamic>)).toList();
    }
    return [];
  }
}
