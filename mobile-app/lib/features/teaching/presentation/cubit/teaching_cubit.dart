import 'package:equatable/equatable.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../../core/errors/error_message.dart';
import '../../../../core/network/media_api.dart';
import '../../../zones/domain/entities/zone.dart';
import '../../../zones/domain/repositories/zones_repository.dart';
import '../../domain/entities/teaching.dart';
import '../../domain/repositories/teaching_repository.dart';

class TeachingState extends Equatable {
  final bool loading;
  final String? error;
  final String? notice;
  final List<TeachingClass> classes;
  final Map<String, ClassReadiness> readiness;
  final List<ClassAssignment> assignments;
  final List<Zone> zones;
  final Map<String, List<TeachingExample>> examples;

  const TeachingState({
    this.loading = false,
    this.error,
    this.notice,
    this.classes = const [],
    this.readiness = const {},
    this.assignments = const [],
    this.zones = const [],
    this.examples = const {},
  });

  TeachingState copyWith({
    bool? loading,
    String? error,
    String? notice,
    List<TeachingClass>? classes,
    Map<String, ClassReadiness>? readiness,
    List<ClassAssignment>? assignments,
    List<Zone>? zones,
    Map<String, List<TeachingExample>>? examples,
  }) => TeachingState(
    loading: loading ?? this.loading,
    error: error,
    notice: notice,
    classes: classes ?? this.classes,
    readiness: readiness ?? this.readiness,
    assignments: assignments ?? this.assignments,
    zones: zones ?? this.zones,
    examples: examples ?? this.examples,
  );

  @override
  List<Object?> get props => [
    loading,
    error,
    notice,
    classes,
    readiness,
    assignments,
    zones,
    examples,
  ];
}

/// Teaching page state: classes, readiness, assignments and per-class
/// examples. Every mutation reloads from the server so the page never
/// shows evidence counts the server did not confirm.
class TeachingCubit extends Cubit<TeachingState> {
  final ITeachingRepository _repo;
  final IZonesRepository? _zonesRepo;
  String _siteId = '';

  TeachingCubit({
    required ITeachingRepository repository,
    IZonesRepository? zonesRepository,
  }) : _repo = repository,
       _zonesRepo = zonesRepository,
       super(const TeachingState());

  Future<void> load(String siteId) async {
    _siteId = siteId;
    emit(state.copyWith(loading: true));
    try {
      final classes = await _repo.getClasses(siteId);
      final readiness = await _repo.getReadiness(siteId);
      final assignments = await _repo.getAssignments(siteId);
      var zones = state.zones;
      if (_zonesRepo != null) {
        try {
          zones = await _zonesRepo!.getZones(siteId);
        } catch (_) {
          // Zone picker is an aid; assignments still work by camera/site.
        }
      }
      emit(
        state.copyWith(
          loading: false,
          classes: classes,
          readiness: readiness,
          assignments: assignments,
          zones: zones,
        ),
      );
    } catch (e) {
      emit(state.copyWith(loading: false, error: errorMessage(e)));
    }
  }

  Future<void> _run(Future<void> Function() op, String notice) async {
    emit(state.copyWith(loading: true));
    try {
      await op();
      await load(_siteId);
      emit(state.copyWith(notice: notice));
    } catch (e) {
      emit(state.copyWith(loading: false, error: errorMessage(e)));
    }
  }

  Future<void> saveClass(TeachingClass cls) => _run(() async {
    if (cls.id.isEmpty) {
      await _repo.createClass(_siteId, cls);
    } else {
      await _repo.updateClass(_siteId, cls);
    }
  }, 'Class saved.');

  Future<void> deleteClass(String classId) =>
      _run(() => _repo.deleteClass(_siteId, classId), 'Class deleted.');

  Future<void> loadExamples(String classId) async {
    try {
      final examples = await _repo.getExamples(_siteId, classId);
      emit(state.copyWith(examples: {...state.examples, classId: examples}));
    } catch (e) {
      emit(state.copyWith(error: errorMessage(e)));
    }
  }

  Future<void> uploadExamples(
    String classId,
    List<UploadFile> files,
    String split,
  ) => _run(() async {
    for (final f in files) {
      await _repo.uploadExample(_siteId, classId, f, split: split);
    }
    await loadExamples(classId);
  }, 'Examples uploaded.');

  Future<void> assignExample(
    String classId,
    TeachingExample ex,
    String split,
    String status,
  ) => _run(() async {
    await _repo.assignExample(_siteId, ex.id, split, status);
    await loadExamples(classId);
  }, 'Example assigned to $split / $status.');

  Future<void> bulkAssign(String classId, String split, String status) =>
      _run(() async {
        final ids = [for (final e in state.examples[classId] ?? const <TeachingExample>[]) e.id];
        await _repo.bulkAssignExamples(_siteId, ids, split, status);
        await loadExamples(classId);
      }, 'Examples assigned to $split / $status.');

  Future<void> deleteExample(String classId, String exampleId) =>
      _run(() async {
        await _repo.deleteExample(_siteId, exampleId);
        await loadExamples(classId);
      }, 'Example deleted.');

  Future<void> putAssignment(ClassAssignment a) =>
      _run(() => _repo.putAssignment(_siteId, a), 'Assignment saved.');

  Future<void> deleteAssignment(String id) =>
      _run(() => _repo.deleteAssignment(_siteId, id), 'Assignment deleted.');

  Future<void> requestRetrain() async {
    emit(state.copyWith(loading: true));
    try {
      final note = await _repo.requestRetrain(_siteId);
      await load(_siteId);
      emit(state.copyWith(notice: note));
    } catch (e) {
      emit(state.copyWith(loading: false, error: errorMessage(e)));
    }
  }
}
