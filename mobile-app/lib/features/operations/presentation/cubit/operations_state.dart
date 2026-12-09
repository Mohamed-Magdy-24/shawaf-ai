import 'package:equatable/equatable.dart';
import '../../domain/entities/operations_snapshot.dart';

abstract class OperationsState extends Equatable {
  const OperationsState();

  @override
  List<Object?> get props => [];
}

class OperationsInitial extends OperationsState {
  const OperationsInitial();
}

class OperationsLoading extends OperationsState {
  /// The last loaded snapshot, kept so a refresh does not blank the cameras it already showed.
  final OperationsSnapshot? snapshot;

  const OperationsLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class OperationsLoaded extends OperationsState {
  final OperationsSnapshot snapshot;

  const OperationsLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class OperationsError extends OperationsState {
  final String message;

  const OperationsError(this.message);

  @override
  List<Object?> get props => [message];
}
