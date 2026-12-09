import 'package:equatable/equatable.dart';
import '../../domain/entities/overview_snapshot.dart';

abstract class OverviewState extends Equatable {
  const OverviewState();

  @override
  List<Object?> get props => [];
}

class OverviewInitial extends OverviewState {
  const OverviewInitial();
}

class OverviewLoading extends OverviewState {
  /// The last loaded snapshot, kept so a refresh does not blank the figures it already showed.
  final OverviewSnapshot? snapshot;

  const OverviewLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class OverviewLoaded extends OverviewState {
  final OverviewSnapshot snapshot;

  const OverviewLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class OverviewError extends OverviewState {
  final String message;

  const OverviewError(this.message);

  @override
  List<Object?> get props => [message];
}
