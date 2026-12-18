import '../../../../core/network/api_client.dart';
import '../../../../core/network/media_api.dart';
import '../../domain/entities/teaching.dart';
import '../../domain/repositories/teaching_repository.dart';

class TeachingRepositoryImpl implements ITeachingRepository {
  final IApiClient _api;
  final MediaApi _media;

  TeachingRepositoryImpl({
    required IApiClient apiClient,
    required MediaApi media,
  }) : _api = apiClient,
       _media = media;

  static String _base(String siteId) => '/api/v1/sites/$siteId/teaching';

  static List<Map<String, dynamic>> _rows(dynamic response, String key) {
    if (response is Map && response[key] is List) {
      return [
        for (final r in response[key] as List)
          if (r is Map) r.cast<String, dynamic>(),
      ];
    }
    throw Exception('Invalid server response for teaching $key');
  }

  static Map<String, dynamic> _one(dynamic response) {
    if (response is Map) return response.cast<String, dynamic>();
    throw Exception('Invalid server response for teaching');
  }

  @override
  Future<List<TeachingClass>> getClasses(String siteId) async => [
    for (final r in _rows(
      await _api.get('${_base(siteId)}/classes'),
      'classes',
    ))
      TeachingClass.fromJson(r),
  ];

  @override
  Future<TeachingClass> createClass(String siteId, TeachingClass cls) async =>
      TeachingClass.fromJson(
        _one(await _api.post('${_base(siteId)}/classes', body: cls.toJson())),
      );

  @override
  Future<TeachingClass> updateClass(String siteId, TeachingClass cls) async =>
      TeachingClass.fromJson(
        _one(
          await _api.patch(
            '${_base(siteId)}/classes/${cls.id}',
            body: cls.toJson(),
          ),
        ),
      );

  @override
  Future<void> deleteClass(String siteId, String classId) =>
      _api.delete('${_base(siteId)}/classes/$classId');

  @override
  Future<List<TeachingExample>> getExamples(
    String siteId,
    String classId,
  ) async => [
    for (final r in _rows(
      await _api.get('${_base(siteId)}/classes/$classId/examples'),
      'examples',
    ))
      TeachingExample.fromJson(r),
  ];

  @override
  Future<TeachingExample> uploadExample(
    String siteId,
    String classId,
    UploadFile file, {
    String split = 'unassigned',
    String boxesJson = '',
    String note = '',
  }) async {
    final body = await _media.postFiles(
      '${_base(siteId)}/classes/$classId/examples',
      field: 'file',
      files: [file],
      fields: {
        'split': split,
        if (boxesJson.isNotEmpty) 'boxes': boxesJson,
        if (note.isNotEmpty) 'note': note,
      },
    );
    return TeachingExample.fromJson(body);
  }

  @override
  Future<TeachingExample> assignExample(
    String siteId,
    String exampleId,
    String split,
    String status,
  ) async => TeachingExample.fromJson(
    _one(
      await _api.patch(
        '${_base(siteId)}/examples/$exampleId',
        body: {'split': split, 'status': status},
      ),
    ),
  );

  @override
  Future<int> bulkAssignExamples(
    String siteId,
    List<String> ids,
    String split,
    String status,
  ) async {
    final body = _one(
      await _api.post(
        '${_base(siteId)}/examples/bulk',
        body: {'ids': ids, 'split': split, 'status': status},
      ),
    );
    return (body['updated'] as num?)?.toInt() ?? 0;
  }

  @override
  Future<void> deleteExample(String siteId, String exampleId) =>
      _api.delete('${_base(siteId)}/examples/$exampleId');

  @override
  Future<List<ClassAssignment>> getAssignments(String siteId) async => [
    for (final r in _rows(
      await _api.get('${_base(siteId)}/assignments'),
      'assignments',
    ))
      ClassAssignment.fromJson(r),
  ];

  @override
  Future<ClassAssignment> putAssignment(
    String siteId,
    ClassAssignment a,
  ) async => ClassAssignment.fromJson(
    _one(
      await _api.put(
        '${_base(siteId)}/assignments',
        body: {
          'class_id': a.classId,
          'target_kind': a.targetKind,
          'target_id': a.targetId,
          'action': a.action,
          'severity': a.severity,
          'enabled': a.enabled,
        },
      ),
    ),
  );

  @override
  Future<void> deleteAssignment(String siteId, String assignmentId) =>
      _api.delete('${_base(siteId)}/assignments/$assignmentId');

  @override
  Future<Map<String, ClassReadiness>> getReadiness(String siteId) async => {
    for (final r in _rows(
      await _api.get('${_base(siteId)}/readiness'),
      'classes',
    ))
      '${r['class_id']}': ClassReadiness.fromJson(r),
  };

  @override
  Future<String> requestRetrain(String siteId) async {
    final body = _one(await _api.post('${_base(siteId)}/retrain-request'));
    final open = (body['open_jobs'] as List? ?? const []).length;
    final note = '${body['note'] ?? ''}';
    return open > 0 ? 'A retrain job is open. $note' : note;
  }
}
