import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/infrastructure_repository.dart';
import 'infrastructure_sites_state.dart';

export 'infrastructure_sites_state.dart';

class InfrastructureSitesCubit extends Cubit<InfrastructureSitesState> {
  final IInfrastructureRepository _repository;

  /// When the last load failed. The page asks again on every build while
  /// it shows its fallback, so a failure is not re-asked inside the
  /// cooldown — that keeps the ask from becoming a retry loop — but once
  /// the cooldown passes the ask goes through again, so a recovered
  /// server heals the page without a restart. An explicit ask passes
  /// [force]. The guard only engages after a failure: the page's
  /// change-signal reloads of a loaded snapshot are never blocked by it.
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  InfrastructureSitesCubit({required IInfrastructureRepository repository})
      : _repository = repository,
        super(const InfrastructureSitesInitial());

  Future<void> load({bool force = false}) async {
    if (!force && state is InfrastructureSitesError) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(InfrastructureSitesLoading(
        snapshot: current is InfrastructureSitesLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getSites();
      _failedAt = null;
      emit(InfrastructureSitesLoaded(snapshot));
    } catch (e) {
      _failedAt = DateTime.now();
      // No sites-page error copy exists: the page never had one (it
      // rendered SiteCubit's list, and a failed shell load is SiteCubit's
      // error screen, which is untouched). The cubit therefore carries
      // the repository's own message, stripped the way SiteCubit,
      // AlertInboxCubit and CameraManagementCubit strip theirs, instead of
      // inventing a new sentence for this page. The page does not
      // display the message; it renders its empty list, as it did when
      // SiteCubit held no sites.
      emit(InfrastructureSitesError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
