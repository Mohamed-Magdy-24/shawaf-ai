import '../../../../core/network/api_client.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/site_repository.dart';

class SiteRepositoryImpl implements ISiteRepository {
  final IApiClient _apiClient;

  SiteRepositoryImpl({required IApiClient apiClient}) : _apiClient = apiClient;

  @override
  Future<List<Site>> getSites() async {
    final response = await _apiClient.get('/api/v1/sites');
    if (response is List) {
      return response.map((e) => Site.fromJson(e as Map<String, dynamic>)).toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['sites']) as List? ?? [];
      return list.map((e) => Site.fromJson(e as Map<String, dynamic>)).toList();
    }
    throw Exception('Invalid server response for sites endpoint');
  }

  @override
  Future<Site> createSite({
    required String name,
    required String code,
    required String timezone,
    String? location,
  }) async {
    final response = await _apiClient.post('/api/v1/sites', body: {
      'name': name,
      'code': code,
      'timezone': timezone,
      if (location != null && location.isNotEmpty) 'location': location,
    });
    if (response is Map<String, dynamic> && response['data'] is Map<String, dynamic>) {
      return Site.fromJson(response['data'] as Map<String, dynamic>);
    }
    throw Exception('Invalid server response when creating a site');
  }
}
