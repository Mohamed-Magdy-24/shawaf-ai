import 'package:equatable/equatable.dart';
import '../../domain/entities/infrastructure_snapshot.dart';

abstract class InfrastructureSitesState extends Equatable {
  const InfrastructureSitesState();

  @override
  List<Object?> get props => [];
}

class InfrastructureSitesInitial extends InfrastructureSitesState {
  const InfrastructureSitesInitial();
}

class InfrastructureSitesLoading extends InfrastructureSitesState {
  /// The last loaded snapshot, kept so a refresh does not blank the sites it already showed.
  final InfrastructureSitesSnapshot? snapshot;

  const InfrastructureSitesLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureSitesLoaded extends InfrastructureSitesState {
  final InfrastructureSitesSnapshot snapshot;

  const InfrastructureSitesLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class InfrastructureSitesError extends InfrastructureSitesState {
  final String message;

  const InfrastructureSitesError(this.message);

  @override
  List<Object?> get props => [message];
}
