import 'dart:typed_data';
import '../../../../core/network/media_api.dart';
import '../../../../models/models.dart';
import '../entities/employee_profile.dart';

abstract class IEmployeeRepository {
  Future<List<Employee>> getEmployees(String siteId);
  Future<Employee> registerEmployee(String siteId, Map<String, dynamic> empPayload);
  Future<int> importEmployees(String siteId, String csvOrJson);
  Future<List<EmployeePresence>> getEmployeePresence(String siteId);
}

/// Full record, photos and removal of one employee. Photos and the access log are administrator-only on the server.
abstract class IEmployeeProfileRepository {
  Future<EmployeeProfile> getProfile(String siteId, String employeeId);
  Future<Uint8List> getPhoto(String siteId, String employeeId, String photoId);
  Future<List<PhotoVerdict>> addPhotos(String siteId, String employeeId, List<UploadFile> files);
  Future<void> deletePhoto(String siteId, String employeeId, String photoId);
  Future<void> deleteEmployee(String siteId, String employeeId);
  /// Saves a new name and department (administrator only). Throws on failure.
  Future<void> updateEmployee(String siteId, String employeeId, {required String fullName, required String department});
}
