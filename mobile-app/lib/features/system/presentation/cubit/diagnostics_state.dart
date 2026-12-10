import 'package:equatable/equatable.dart';
import '../../domain/entities/system_snapshots.dart';

abstract class DiagnosticsState extends Equatable {
  const DiagnosticsState();

  @override
  List<Object?> get props => [];
}

class DiagnosticsInitial extends DiagnosticsState {
  const DiagnosticsInitial();
}

class DiagnosticsLoading extends DiagnosticsState {
  /// The last loaded snapshot, kept so a refresh does not blank the facts it already showed.
  final DiagnosticsSnapshot? snapshot;

  const DiagnosticsLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class DiagnosticsLoaded extends DiagnosticsState {
  final DiagnosticsSnapshot snapshot;

  const DiagnosticsLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class DiagnosticsError extends DiagnosticsState {
  final String message;

  const DiagnosticsError(this.message);

  @override
  List<Object?> get props => [message];
}
