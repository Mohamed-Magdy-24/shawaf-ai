import 'package:equatable/equatable.dart';
import '../../domain/entities/production_summary.dart';

abstract class ProductionState extends Equatable {
  const ProductionState();

  @override
  List<Object?> get props => [];
}

class ProductionInitial extends ProductionState {
  const ProductionInitial();
}

class ProductionLoading extends ProductionState {
  /// The last loaded summary, kept so a refresh does not blank the figures it already showed.
  final ProductionSummary? summary;

  const ProductionLoading({this.summary});

  @override
  List<Object?> get props => [summary];
}

class ProductionLoaded extends ProductionState {
  final ProductionSummary summary;

  const ProductionLoaded(this.summary);

  @override
  List<Object?> get props => [summary];
}

class ProductionError extends ProductionState {
  final String message;

  const ProductionError(this.message);

  @override
  List<Object?> get props => [message];
}
