import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/overview_repository.dart';
import 'overview_state.dart';

export 'overview_state.dart';

class OverviewCubit extends Cubit<OverviewState> {
  final IOverviewRepository _repository;

  /// The site whose last load failed, and when. The page asks again on
  /// every build while it shows its error fallback, so a failed site is
  /// not re-asked inside the cooldown — that keeps the ask from becoming
  /// a retry loop — but once the cooldown passes the ask goes through
  /// again, so a recovered server heals the page without a restart; a
  /// different site is always tried at once.
  String? _failedSiteId;
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  OverviewCubit({required IOverviewRepository repository})
      : _repository = repository,
        super(const OverviewInitial());

  Future<void> load(String siteId) async {
    if (state is OverviewError && _failedSiteId == siteId) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(OverviewLoading(snapshot: current is OverviewLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getOverview(siteId);
      _failedSiteId = null;
      _failedAt = null;
      emit(OverviewLoaded(snapshot));
    } catch (e) {
      _failedSiteId = siteId;
      _failedAt = DateTime.now();
      // No overview-specific error copy exists: the page never had one (a
      // failed source read showed empty figures, and the only error screen
      // is SiteCubit's, which is untouched). The cubit therefore carries
      // the repository's own message, stripped the way SiteCubit,
      // AlertInboxCubit and CameraStreamCubit strip theirs, instead of
      // inventing a new sentence for this page.
      emit(OverviewError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
