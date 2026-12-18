import '../../../../core/network/media_api.dart';
import '../entities/teaching.dart';

abstract class ITeachingRepository {
  Future<List<TeachingClass>> getClasses(String siteId);
  Future<TeachingClass> createClass(String siteId, TeachingClass cls);
  Future<TeachingClass> updateClass(String siteId, TeachingClass cls);
  Future<void> deleteClass(String siteId, String classId);

  Future<List<TeachingExample>> getExamples(String siteId, String classId);

  /// Uploads one photo as an example. [boxesJson] is a JSON array of
  /// normalized {x,y,width,height} boxes, or empty for a whole-image label.
  Future<TeachingExample> uploadExample(
    String siteId,
    String classId,
    UploadFile file, {
    String split = 'unassigned',
    String boxesJson = '',
    String note = '',
  });

  /// Assigns an example its split and verdict (admin on the server).
  Future<TeachingExample> assignExample(
    String siteId,
    String exampleId,
    String split,
    String status,
  );
  Future<int> bulkAssignExamples(
    String siteId,
    List<String> ids,
    String split,
    String status,
  );
  Future<void> deleteExample(String siteId, String exampleId);

  Future<List<ClassAssignment>> getAssignments(String siteId);
  Future<ClassAssignment> putAssignment(String siteId, ClassAssignment a);
  Future<void> deleteAssignment(String siteId, String assignmentId);

  Future<Map<String, ClassReadiness>> getReadiness(String siteId);

  /// Records a retrain request; returns the server's honest note.
  Future<String> requestRetrain(String siteId);
}
