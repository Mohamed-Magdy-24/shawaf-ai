import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/timeline_repository.dart';
import 'timeline_state.dart';

export 'timeline_state.dart';

class TimelineCubit extends Cubit<TimelineState> {
  final ITimelineRepository _repository;

  /// The site whose last load failed, and when. The page asks again on
  /// every build while it shows its empty state, so a failed site is not
  /// re-asked inside the cooldown — that keeps the ask from becoming a
  /// retry loop — but once the cooldown passes the ask goes through
  /// again, so a recovered server heals the page without a restart; a
  /// different site is always tried at once.
  String? _failedSiteId;
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  TimelineCubit({required ITimelineRepository repository})
      : _repository = repository,
        super(const TimelineInitial());

  Future<void> load(String siteId) async {
    if (state is TimelineError && _failedSiteId == siteId) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(TimelineLoading(snapshot: current is TimelineLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getTimeline(siteId);
      _failedSiteId = null;
      _failedAt = null;
      emit(TimelineLoaded(snapshot));
    } catch (e) {
      _failedSiteId = siteId;
      _failedAt = DateTime.now();
      // No timeline-specific error copy exists: the page never had one
      // (a failed source read degraded to the empty state or a quiet
      // board, and the only error screen is SiteCubit's, which is
      // untouched). The cubit therefore carries the repository's own
      // message, stripped the way SiteCubit, AlertInboxCubit and
      // CameraManagementCubit strip theirs, instead of inventing a new
      // sentence for this page.
      emit(TimelineError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
