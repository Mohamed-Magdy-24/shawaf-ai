import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/exceptions.dart';
import '../../domain/repositories/settings_repository.dart';
import 'accounts_state.dart';

export 'accounts_state.dart';

class AccountsCubit extends Cubit<AccountsState> {
  final ISettingsRepository _repository;

  /// When the last load failed. The read is a single one (the accounts
  /// on this server), so the cooldown needs no key: a failed load is
  /// not re-asked inside the cooldown — that keeps an ask from
  /// becoming a retry loop — but once the cooldown passes the ask goes
  /// through again, so a recovered server heals the tab without a
  /// restart, and an explicit ask (Refresh, Retry, the reload after an
  /// account change) passes [force].
  DateTime? _failedAt;

  static const Duration _retryCooldown = Duration(seconds: 30);

  AccountsCubit({required ISettingsRepository repository})
      : _repository = repository,
        super(const AccountsInitial());

  Future<void> load({bool force = false}) async {
    if (!force && state is AccountsError) {
      final failedAt = _failedAt;
      if (failedAt != null &&
          DateTime.now().difference(failedAt) < _retryCooldown) {
        return;
      }
    }
    final current = state;
    emit(AccountsLoading(
        snapshot: current is AccountsLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getAccounts();
      _failedAt = null;
      emit(AccountsLoaded(snapshot));
    } catch (e) {
      _failedAt = DateTime.now();
      // The tab's error surface is these two fixed sentences, chosen by
      // the failure kind exactly as the page chose them before: a
      // refusal names the IT admin's rights, anything else names the
      // connection. The raw repository message is never shown here.
      emit(AccountsError(e is ForbiddenException
          ? 'Only the IT admin can manage accounts.'
          : 'Cannot load accounts. Check the server and try again.'));
    }
  }
}
