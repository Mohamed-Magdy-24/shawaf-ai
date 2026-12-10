import 'package:equatable/equatable.dart';
import '../../domain/entities/timeline_snapshot.dart';

abstract class TimelineState extends Equatable {
  const TimelineState();

  @override
  List<Object?> get props => [];
}

class TimelineInitial extends TimelineState {
  const TimelineInitial();
}

class TimelineLoading extends TimelineState {
  /// The last loaded snapshot, kept so a refresh does not blank the board it already showed.
  final TimelineSnapshot? snapshot;

  const TimelineLoading({this.snapshot});

  @override
  List<Object?> get props => [snapshot];
}

class TimelineLoaded extends TimelineState {
  final TimelineSnapshot snapshot;

  const TimelineLoaded(this.snapshot);

  @override
  List<Object?> get props => [snapshot];
}

class TimelineError extends TimelineState {
  final String message;

  const TimelineError(this.message);

  @override
  List<Object?> get props => [message];
}
