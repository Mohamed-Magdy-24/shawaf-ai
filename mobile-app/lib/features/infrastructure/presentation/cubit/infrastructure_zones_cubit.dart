import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/infrastructure_repository.dart';
import 'infrastructure_zones_state.dart';

export 'infrastructure_zones_state.dart';

class InfrastructureZonesCubit extends Cubit<InfrastructureZonesState> {
  final IInfrastructureRepository _repository;

  /// The site whose last load failed, and when. The page asks again on
  /// every build while it shows its error state, so a failed site is not
  /// re-asked inside the cooldown — that keeps the ask from becoming a
  /// retry loop — but once the cooldown passes the ask goes through
  /// again, so a recovered server heals the page without a restart; a
  /// different site is always tried at once, and an explicit ask (the
  /// Reload action, Try again, a saved edit) passes [force].
  String? _failedSiteId;
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  InfrastructureZonesCubit({required IInfrastructureRepository repository})
      : _repository = repository,
        super(const InfrastructureZonesInitial());

  Future<void> load(String siteId, {bool force = false}) async {
    if (!force && state is InfrastructureZonesError && _failedSiteId == siteId) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(InfrastructureZonesLoading(
        snapshot: current is InfrastructureZonesLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getZones(siteId);
      _failedSiteId = null;
      _failedAt = null;
      emit(InfrastructureZonesLoaded(snapshot));
    } catch (e) {
      _failedSiteId = siteId;
      _failedAt = DateTime.now();
      // The cubit carries the repository's own message, stripped the way
      // SiteCubit, AlertInboxCubit and CameraManagementCubit strip theirs.
      // The page does not display it: a failed read renders the page's
      // own fixed error state, exactly as the future it replaces did.
      emit(InfrastructureZonesError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
