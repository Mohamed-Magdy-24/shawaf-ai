import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/entities/system_snapshots.dart';
import '../../domain/repositories/diagnostics_repository.dart';
import 'diagnostics_state.dart';

export 'diagnostics_state.dart';

class DiagnosticsCubit extends Cubit<DiagnosticsState> {
  final IDiagnosticsRepository _repository;

  /// When the last load failed. The read is a single one (the backend
  /// health document), so the cooldown needs no key: a failed load is
  /// not re-asked inside the cooldown — that keeps an ask from
  /// becoming a retry loop — but once the cooldown passes the ask goes
  /// through again, and an explicit ask (the Refresh action) passes
  /// [force].
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  DiagnosticsCubit({required IDiagnosticsRepository repository})
      : _repository = repository,
        super(const DiagnosticsInitial());

  Future<void> load({bool force = false}) async {
    if (!force && state is DiagnosticsError) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(DiagnosticsLoading(
        snapshot: current is DiagnosticsLoaded ? current.snapshot : null));
    try {
      final health = await _repository.getHealth();
      _failedAt = null;
      emit(DiagnosticsLoaded(DiagnosticsSnapshot(health: health)));
    } catch (e) {
      _failedAt = DateTime.now();
      // The cubit carries the failure's own message, stripped the way
      // SiteCubit, AlertInboxCubit and CameraManagementCubit strip theirs.
      // The page does not display it: a failed read renders the page's
      // own fixed sentence, exactly as it did before.
      emit(DiagnosticsError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
