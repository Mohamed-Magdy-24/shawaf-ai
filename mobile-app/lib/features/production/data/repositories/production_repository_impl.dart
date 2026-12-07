import '../../../../core/network/api_client.dart';
import '../../domain/entities/production_summary.dart';
import '../../domain/repositories/production_repository.dart';

class ProductionRepositoryImpl implements IProductionRepository {
  final IApiClient _apiClient;

  ProductionRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<ProductionSummary> getProductionSummary() async {
    final response = await _apiClient.get('/api/v1/production/summary');
    if (response is Map) {
      return ProductionSummary.fromJson(response.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for production summary endpoint');
  }
}
