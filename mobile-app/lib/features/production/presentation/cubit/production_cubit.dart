import 'package:flutter_bloc/flutter_bloc.dart';
import '../../domain/repositories/production_repository.dart';
import 'production_state.dart';

export 'production_state.dart';

class ProductionCubit extends Cubit<ProductionState> {
  final IProductionRepository _repository;

  ProductionCubit({required IProductionRepository repository})
      : _repository = repository,
        super(const ProductionInitial());

  Future<void> load() async {
    final current = state;
    emit(ProductionLoading(summary: current is ProductionLoaded ? current.summary : null));
    try {
      final summary = await _repository.getProductionSummary();
      emit(ProductionLoaded(summary));
    } catch (_) {
      emit(const ProductionError('Production data could not be loaded. Check the connection and try again.'));
    }
  }
}
