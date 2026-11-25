import 'dart:typed_data';
import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../../../models/models.dart';
import '../../domain/entities/employee_profile.dart';
import '../../domain/repositories/employee_repository.dart';

class EmployeeRepositoryImpl implements IEmployeeRepository, IEmployeeProfileRepository {
  final IApiClient _apiClient;
  final MediaApi _media;

  EmployeeRepositoryImpl({required IApiClient apiClient, required MediaApi media})
      : _apiClient = apiClient,
        _media = media;

  @override
  Future<List<Employee>> getEmployees(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/employees');
    if (response is List) {
      return response
          .map((e) => Employee.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['employees']) as List? ?? [];
      return list
          .map((e) => Employee.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    return [];
  }

  @override
  Future<Employee> registerEmployee(
      String siteId, Map<String, dynamic> empPayload) async {
    final response = await _apiClient.post('/api/v1/sites/$siteId/employees',
        body: empPayload);
    if (response is Map<String, dynamic>) {
      final data = response.containsKey('data')
          ? response['data'] as Map<String, dynamic>
          : response;
      return Employee.fromJson((data['employee'] ?? data) as Map<String, dynamic>);
    }
    throw Exception('Failed to register employee');
  }

  @override
  Future<int> importEmployees(String siteId, String csvOrJson) async {
    final response = await _apiClient
        .post('/api/v1/sites/$siteId/employees/import', body: csvOrJson);
    if (response is Map<String, dynamic>) {
      return (response['imported'] ?? response['created'] ?? response['count'] ?? 0) as int;
    }
    throw Exception('Failed to bulk import employees');
  }

  @override
  Future<List<EmployeePresence>> getEmployeePresence(String siteId) async {
    final response = await _apiClient.get('/api/v1/sites/$siteId/presence');
    if (response is List) {
      return response
          .map((e) => EmployeePresence.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    if (response is Map<String, dynamic>) {
      final list = (response['data'] ?? response['presence']) as List? ?? [];
      return list
          .map((e) => EmployeePresence.fromJson(e as Map<String, dynamic>))
          .toList();
    }
    return [];
  }

  String _emp(String siteId, String id) => '/api/v1/sites/$siteId/employees/${Uri.encodeComponent(id)}';

  @override
  Future<EmployeeProfile> getProfile(String siteId, String employeeId) async {
    final r = await _apiClient.get(_emp(siteId, employeeId));
    if (r is Map<String, dynamic>) return EmployeeProfile.fromJson(r);
    throw Exception('Unexpected profile response');
  }

  @override
  Future<Uint8List> getPhoto(String siteId, String employeeId, String photoId) =>
      _media.getBytes('${_emp(siteId, employeeId)}/photos/$photoId');

  @override
  Future<List<PhotoVerdict>> addPhotos(String siteId, String employeeId, List<UploadFile> files) async {
    final r = await _media.postFiles('${_emp(siteId, employeeId)}/photos', field: 'photos', files: files);
    return [for (final v in (r['results'] as List? ?? const [])) PhotoVerdict.fromJson(v as Map<String, dynamic>)];
  }

  @override
  Future<void> deletePhoto(String siteId, String employeeId, String photoId) async {
    await _apiClient.delete('${_emp(siteId, employeeId)}/photos/$photoId');
  }

  @override
  Future<void> deleteEmployee(String siteId, String employeeId) async {
    await _apiClient.delete(_emp(siteId, employeeId));
  }

  @override
  Future<void> updateEmployee(String siteId, String employeeId, {required String fullName, required String department}) async {
    await _apiClient.put(_emp(siteId, employeeId), body: {'full_name': fullName, 'department': department});
  }
}
