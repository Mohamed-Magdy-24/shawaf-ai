import 'package:equatable/equatable.dart';
import '../../domain/entities/system_snapshots.dart';

abstract class AuditState extends Equatable {
  const AuditState();

  @override
  List<Object?> get props => [];
}

class AuditInitial extends AuditState {
  const AuditInitial();
}

class AuditLoading extends AuditState {
  /// The last loaded snapshot, kept so a refresh does not blank the records it already showed.
  final AuditSnapshot? snapshot;

  const AuditLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class AuditLoaded extends AuditState {
  final AuditSnapshot snapshot;

  const AuditLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class AuditError extends AuditState {
  final String message;

  const AuditError(this.message);

  @override
  List<Object?> get props => [message];
}
