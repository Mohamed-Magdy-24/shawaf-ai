import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/entities/system_snapshots.dart';
import '../../domain/repositories/audit_repository.dart';
import 'audit_state.dart';

export 'audit_state.dart';

class AuditCubit extends Cubit<AuditState> {
  final IAuditRepository _repository;

  /// The filter whose last load failed, and when. A failed filter is not
  /// re-asked inside the cooldown — that keeps an ask from becoming a
  /// retry loop — but once the cooldown passes the ask goes through
  /// again, so a recovered server heals the page without a restart; a
  /// different filter is always tried at once, and an explicit ask (the
  /// Refresh button, a filter tap, Show older) passes [force].
  String? _failedAction;
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  AuditCubit({required IAuditRepository repository})
      : _repository = repository,
        super(const AuditInitial());

  bool _inCooldown(String? action) {
    if (state is! AuditError || _failedAction != action) return false;
    final failedAt = _failedAt;
    return failedAt != null &&
        DateTime.now().difference(failedAt) < _retryCooldown;
  }

  /// The snapshot a load may keep showing while it refreshes: only one
  /// loaded for this same filter. A different filter starts from
  /// nothing, exactly as the page cleared its list on a filter change.
  AuditSnapshot? _priorFor(String? action) {
    final current = state;
    if (current is AuditLoaded && current.snapshot.action == action) {
      return current.snapshot;
    }
    if (current is AuditLoading && current.snapshot?.action == action) {
      return current.snapshot;
    }
    return null;
  }

  /// Loads the newest page for one filter (null shows everything),
  /// replacing whatever was loaded for it before.
  Future<void> load({String? action, bool force = false}) async {
    if (!force && _inCooldown(action)) return;
    emit(AuditLoading(snapshot: _priorFor(action)));
    try {
      final page = await _repository.getAuditPage(action: action);
      _failedAction = null;
      _failedAt = null;
      emit(AuditLoaded(AuditSnapshot(
        action: action,
        entries: page.entries,
        nextBeforeId: page.nextBeforeId,
      )));
    } catch (e) {
      _failedAction = action;
      _failedAt = DateTime.now();
      // The cubit carries the repository's own message, stripped the way
      // SiteCubit, AlertInboxCubit and CameraManagementCubit strip theirs.
      // The page does not display it: a failed read renders the page's
      // own fixed error sentence, exactly as it did before.
      emit(AuditError(e.toString().replaceAll('Exception: ', '')));
    }
  }

  /// Appends the next older page to the loaded one. Does nothing when
  /// nothing is loaded or no older page remains.
  Future<void> loadOlder({bool force = false}) async {
    final current = state;
    final snapshot = current is AuditLoaded ? current.snapshot : null;
    if (snapshot == null || snapshot.nextBeforeId <= 0) return;
    if (!force && _inCooldown(snapshot.action)) return;
    emit(AuditLoading(snapshot: snapshot));
    try {
      final page = await _repository.getAuditPage(
          action: snapshot.action, beforeId: snapshot.nextBeforeId);
      _failedAction = null;
      _failedAt = null;
      emit(AuditLoaded(AuditSnapshot(
        action: snapshot.action,
        entries: [...snapshot.entries, ...page.entries],
        nextBeforeId: page.nextBeforeId,
      )));
    } catch (e) {
      _failedAction = snapshot.action;
      _failedAt = DateTime.now();
      emit(AuditError(e.toString().replaceAll('Exception: ', '')));
    }
  }
}
