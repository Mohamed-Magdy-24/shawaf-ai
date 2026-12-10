import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/entities/person_detail.dart';
import '../../domain/repositories/person_repository.dart';
import 'person_detail_state.dart';
import 'person_error_message.dart';

export 'person_detail_state.dart';

/// One registry person's full record: profile, attributed violations and
/// dwell history, read in parallel and shown together.
class PersonDetailCubit extends Cubit<PersonDetailState> {
  final IPersonRepository _repository;
  final String personId;

  PersonDetailCubit({required IPersonRepository repository, required this.personId})
      : _repository = repository,
        super(const PersonDetailInitial());

  Future<void> load(String siteId) async {
    final current = state;
    emit(PersonDetailLoading(
        detail: current is PersonDetailLoaded ? current.detail : null));
    try {
      // The profile comes first: the violations route filters on the
      // person's BUSINESS id (violations.person_id stores business
      // ids), which only the profile knows — the registry id this
      // cubit holds keys the profile and dwell routes instead.
      final person = await _repository.getPerson(siteId, personId);
      final results = await Future.wait<dynamic>([
        _repository.getPersonViolations(siteId, person.businessId),
        _repository.getPersonDwell(siteId, personId),
      ]);
      emit(PersonDetailLoaded(PersonDetail(
        person: person,
        violations: results[0],
        dwell: results[1],
      )));
    } catch (_) {
      emit(const PersonDetailError(
          'This person record could not be loaded. Check the connection and try again.'));
    }
  }

  /// Removes one violation's attribution to this person (the violation
  /// itself stays; it goes back to "unknown person").
  Future<String?> unlinkViolation(String siteId, String violationId) async {
    final current = state;
    if (current is! PersonDetailLoaded) return 'The record is not loaded yet.';
    try {
      await _repository.unassignViolation(siteId, violationId, personId);
      emit(PersonDetailLoaded(current.detail.copyWith(violations: [
        for (final v in current.detail.violations)
          if (v.id != violationId) v,
      ])));
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }
}
