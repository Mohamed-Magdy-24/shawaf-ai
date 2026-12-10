import 'package:equatable/equatable.dart';
import '../../domain/entities/system_snapshots.dart';

abstract class AccountsState extends Equatable {
  const AccountsState();

  @override
  List<Object?> get props => [];
}

class AccountsInitial extends AccountsState {
  const AccountsInitial();
}

class AccountsLoading extends AccountsState {
  /// The last loaded snapshot, kept so a refresh does not blank the accounts it already showed.
  final AccountsSnapshot? snapshot;

  const AccountsLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class AccountsLoaded extends AccountsState {
  final AccountsSnapshot snapshot;

  const AccountsLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class AccountsError extends AccountsState {
  final String message;

  const AccountsError(this.message);

  @override
  List<Object?> get props => [message];
}
