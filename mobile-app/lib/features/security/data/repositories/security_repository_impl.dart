import '../../../../core/network/api_client.dart';
import '../../domain/entities/security_summary.dart';
import '../../domain/repositories/security_repository.dart';

class SecurityRepositoryImpl implements ISecurityRepository {
  final IApiClient _apiClient;

  SecurityRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<SecuritySummary> getSecuritySummary() async {
    final response = await _apiClient.get('/api/v1/security/summary');
    if (response is Map) {
      return SecuritySummary.fromJson(response.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for security summary endpoint');
  }
}
