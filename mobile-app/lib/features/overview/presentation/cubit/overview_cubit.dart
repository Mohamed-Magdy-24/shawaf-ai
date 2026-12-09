import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/overview_repository.dart';
import 'overview_state.dart';

export 'overview_state.dart';

class OverviewCubit extends Cubit<OverviewState> {
  final IOverviewRepository _repository;

  /// The site whose last load failed. The page asks again on every build
  /// while it shows its error fallback, so this keeps that ask from
  /// becoming a retry loop; a different site is always tried at once.
  String? _failedSiteId;

  OverviewCubit({required IOverviewRepository repository})
      : _repository = repository,
        super(const OverviewInitial());

  Future<void> load(String siteId) async {
    if (state is OverviewError && _failedSiteId == siteId) return;
    final current = state;
    emit(OverviewLoading(snapshot: current is OverviewLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getOverview(siteId);
      _failedSiteId = null;
      emit(OverviewLoaded(snapshot));
    } catch (e) {
      _failedSiteId = siteId;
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
