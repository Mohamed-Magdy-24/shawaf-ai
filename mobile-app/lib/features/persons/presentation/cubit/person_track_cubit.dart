import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/person_repository.dart';
import 'person_track_state.dart';

export 'person_track_state.dart';

/// Designated-person tracking for one registry person. The cubit works
/// from coordinator snapshots ([IPersonRepository.getTrackSession]): it
/// never simulates movement between reads. When the server connects its
/// live position feed, the session will say so
/// (`TrackSession.liveFeedAvailable`) and this cubit can subscribe to
/// `IPersonRepository.watchTrack` — until then the screen refreshes on
/// demand and says exactly that.
class PersonTrackCubit extends Cubit<PersonTrackState> {
  final IPersonRepository _repository;
  final String personId;

  PersonTrackCubit({required IPersonRepository repository, required this.personId})
      : _repository = repository,
        super(const PersonTrackInitial());

  Future<void> load(String siteId) async {
    final current = state;
    emit(PersonTrackLoading(
        session: current is PersonTrackLoaded ? current.session : null));
    try {
      emit(PersonTrackLoaded(await _repository.getTrackSession(siteId, personId)));
    } catch (_) {
      emit(const PersonTrackError(
          'Tracking status could not be loaded. Check the connection and try again.'));
    }
  }

  /// Designates the person for tracking. Returns null on success or the
  /// message to show.
  Future<String?> start(String siteId) async {
    try {
      emit(PersonTrackLoaded(await _repository.startTracking(siteId, personId)));
      return null;
    } catch (e) {
      return e.toString().replaceAll('Exception: ', '');
    }
  }

  /// Ends the designation early. Returns null on success or the message
  /// to show.
  Future<String?> stop(String siteId) async {
    try {
      await _repository.stopTracking(siteId, personId);
      emit(PersonTrackLoaded(await _repository.getTrackSession(siteId, personId)));
      return null;
    } catch (e) {
      return e.toString().replaceAll('Exception: ', '');
    }
  }
}
