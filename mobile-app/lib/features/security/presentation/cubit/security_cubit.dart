import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/security_repository.dart';
import 'security_state.dart';

export 'security_state.dart';

class SecurityCubit extends Cubit<SecurityState> {
  final ISecurityRepository _repository;

  SecurityCubit({required ISecurityRepository repository})
      : _repository = repository,
        super(const SecurityInitial());

  Future<void> load() async {
    final current = state;
    emit(SecurityLoading(summary: current is SecurityLoaded ? current.summary : null));
    try {
      final summary = await _repository.getSecuritySummary();
      emit(SecurityLoaded(summary));
    } catch (_) {
      emit(const SecurityError('Security data could not be loaded. Only the IT admin can read it. Check the connection and try again.'));
    }
  }
}
