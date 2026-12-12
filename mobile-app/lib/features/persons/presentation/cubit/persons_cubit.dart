import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/network/media_api.dart';
import '../../domain/entities/person.dart';
import '../../domain/repositories/person_repository.dart';
import 'person_error_message.dart';
import 'persons_state.dart';

export 'persons_state.dart';

/// The outcome of an enrollment that starts from a violation: the created
/// person on success, or the message to show on the form.
typedef EnrollOutcome = ({Person? person, String? error});

/// A photo the operator picked, carried as bytes until it is uploaded.
typedef PickedPhoto = ({String name, Uint8List bytes});

/// The site's person registry: the enrolled people and the mutations an
/// operator makes on it. Loads follow the security feature's shape;
/// mutations return null on success or the message to show, the
/// `ZonesCubit` idiom, and update the loaded list in place so the screen
/// never reloads to reflect its own change.
class PersonsCubit extends Cubit<PersonsState> {
  final IPersonRepository _repository;

  PersonsCubit({required IPersonRepository repository})
      : _repository = repository,
        super(const PersonsInitial());

  String? get _loadedSiteId {
    final s = state;
    if (s is PersonsLoaded) return s.siteId;
    if (s is PersonsLoading) return s.siteId;
    return null;
  }

  List<Person> get _currentPersons {
    final s = state;
    if (s is PersonsLoaded) return s.persons;
    if (s is PersonsLoading) return s.persons;
    return const [];
  }

  Future<void> load(String siteId) async {
    final keep = _loadedSiteId == siteId ? _currentPersons : const <Person>[];
    emit(PersonsLoading(siteId: siteId, persons: keep));
    try {
      final persons = await _repository.getPersons(siteId);
      emit(PersonsLoaded(siteId, persons));
    } catch (_) {
      emit(const PersonsError(
          'The person registry could not be loaded. Check the connection and try again.'));
    }
  }

  String _message(Object e) => personErrorMessage(e);

  void _replace(Person saved) {
    final siteId = _loadedSiteId;
    if (siteId == null) return;
    emit(PersonsLoaded(siteId, [
      for (final p in _currentPersons)
        if (p.id != saved.id) p,
      saved,
    ]));
  }

  /// Creates the person, then uploads [photo] when the operator picked
  /// one. A photo failure does not lose the enrollment: the person exists
  /// and the message says the photo still needs adding.
  Future<String?> createPerson(
    String siteId, {
    required String businessId,
    required String fullName,
    String? roleId,
    PickedPhoto? photo,
  }) async {
    try {
      var person = await _repository.createPerson(siteId, businessId: businessId, fullName: fullName, roleId: roleId);
      if (photo != null) {
        try {
          person = await _repository.uploadPhoto(siteId, person.id, UploadFile(photo.name, photo.bytes));
        } catch (_) {
          _replace(person);
          return 'The person was enrolled, but the photo could not be uploaded. Open the record and add the photo again.';
        }
      }
      _replace(person);
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  Future<String?> updatePerson(
    String siteId,
    String personId, {
    required String businessId,
    required String fullName,
    String? roleId,
    PickedPhoto? photo,
  }) async {
    try {
      var person = await _repository.updatePerson(siteId, personId, businessId: businessId, fullName: fullName, roleId: roleId);
      if (photo != null) {
        try {
          person = await _repository.uploadPhoto(siteId, personId, UploadFile(photo.name, photo.bytes));
        } catch (_) {
          _replace(person);
          return 'The changes were saved, but the photo could not be uploaded. Try the photo again.';
        }
      }
      _replace(person);
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  Future<String?> deletePerson(String siteId, String personId) async {
    try {
      await _repository.deletePerson(siteId, personId);
      final site = _loadedSiteId;
      if (site != null) {
        emit(PersonsLoaded(site, [
          for (final p in _currentPersons)
            if (p.id != personId) p,
        ]));
      }
      return null;
    } catch (e) {
      return _message(e);
    }
  }

  /// Enrolls from a violation: the server takes the photo from the
  /// violation's snapshot and attributes the violation to the new person.
  Future<EnrollOutcome> enrollFromViolation(
    String siteId,
    String violationId, {
    required String businessId,
    required String fullName,
    String? roleId,
  }) async {
    try {
      final person = await _repository.enrollFromViolation(
        siteId,
        violationId,
        businessId: businessId,
        fullName: fullName,
        roleId: roleId,
      );
      _replace(person);
      return (person: person, error: null);
    } catch (e) {
      return (person: null, error: _message(e));
    }
  }

  /// Attributes a violation to an existing person. The registry list does
  /// not change; the caller refreshes the violation it came from.
  Future<String?> assignViolation(String siteId, String violationId, String personId) async {
    try {
      await _repository.assignViolationToPerson(siteId, violationId, personId);
      return null;
    } catch (e) {
      return _message(e);
    }
  }
}
