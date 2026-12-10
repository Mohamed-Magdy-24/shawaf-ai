import 'package:equatable/equatable.dart';
import '../../domain/entities/infrastructure_snapshot.dart';

abstract class InfrastructureZonesState extends Equatable {
  const InfrastructureZonesState();

  @override
  List<Object?> get props => [];
}

class InfrastructureZonesInitial extends InfrastructureZonesState {
  const InfrastructureZonesInitial();
}

class InfrastructureZonesLoading extends InfrastructureZonesState {
  /// The last loaded snapshot, kept so a refresh does not blank the zones it already showed.
  final InfrastructureZonesSnapshot? snapshot;

  const InfrastructureZonesLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureZonesLoaded extends InfrastructureZonesState {
  final InfrastructureZonesSnapshot snapshot;

  const InfrastructureZonesLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureZonesError extends InfrastructureZonesState {
  final String message;

  const InfrastructureZonesError(this.message);

  @override
  List<Object?> get props => [message];
}
