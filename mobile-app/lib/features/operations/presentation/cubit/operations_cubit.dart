import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/error_message.dart';
import '../../domain/repositories/operations_repository.dart';
import 'operations_state.dart';

export 'operations_state.dart';

class OperationsCubit extends Cubit<OperationsState> {
  final IOperationsRepository _repository;

  /// The site whose last load failed. The pages ask again on every build
  /// while they show their empty state, so this keeps that ask from
  /// becoming a retry loop; a different site is always tried at once, and
  /// an explicit ask (the wall's Refresh action) passes [force].
  String? _failedSiteId;

  OperationsCubit({required IOperationsRepository repository})
      : _repository = repository,
        super(const OperationsInitial());

  Future<void> load(String siteId, {bool force = false}) async {
    if (!force && state is OperationsError && _failedSiteId == siteId) return;
    final current = state;
    emit(OperationsLoading(snapshot: current is OperationsLoaded ? current.snapshot : null));
    try {
      final snapshot = await _repository.getOperations(siteId);
      _failedSiteId = null;
      emit(OperationsLoaded(snapshot));
    } catch (e) {
      _failedSiteId = siteId;
      // No operations-specific error copy exists: neither page ever had
      // one (a failed camera read showed the empty state, and the only
      // error screen is SiteCubit's, which is untouched). The cubit
      // therefore carries the repository's own message, stripped the way
      // SiteCubit, AlertInboxCubit and CameraManagementCubit strip theirs,
      // instead of inventing a new sentence for these pages.
      emit(OperationsError(errorMessage(e)));
    }
  }
}
