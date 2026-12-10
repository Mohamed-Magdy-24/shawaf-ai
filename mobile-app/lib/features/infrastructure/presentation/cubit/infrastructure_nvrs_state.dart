import 'package:equatable/equatable.dart';
import '../../domain/entities/infrastructure_snapshot.dart';

abstract class InfrastructureNvrsState extends Equatable {
  const InfrastructureNvrsState();

  @override
  List<Object?> get props => [];
}

class InfrastructureNvrsInitial extends InfrastructureNvrsState {
  const InfrastructureNvrsInitial();
}

class InfrastructureNvrsLoading extends InfrastructureNvrsState {
  /// The last loaded snapshot, kept so a refresh does not blank the recorders it already showed.
  final InfrastructureNvrsSnapshot? snapshot;

  const InfrastructureNvrsLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureNvrsLoaded extends InfrastructureNvrsState {
  final InfrastructureNvrsSnapshot snapshot;

  const InfrastructureNvrsLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureNvrsError extends InfrastructureNvrsState {
  final String message;

  const InfrastructureNvrsError(this.message);

  @override
  List<Object?> get props => [message];
}
