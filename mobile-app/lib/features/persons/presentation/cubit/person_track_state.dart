import 'package:equatable/equatable.dart';
import '../../domain/entities/track_session.dart';

abstract class PersonTrackState extends Equatable {
  const PersonTrackState();

  @override
  List<Object?> get props => [];
}

class PersonTrackInitial extends PersonTrackState {
  const PersonTrackInitial();
}

class PersonTrackLoading extends PersonTrackState {
  /// The last known session, kept so a refresh does not blank the trail
  /// it already showed.
  final TrackSession? session;

  const PersonTrackLoading({this.session});

  @override
  List<Object?> get props => [session];
}

class PersonTrackLoaded extends PersonTrackState {
  final TrackSession session;

  const PersonTrackLoaded(this.session);

  @override
  List<Object?> get props => [session];
}

class PersonTrackError extends PersonTrackState {
  final String message;

  const PersonTrackError(this.message);

  @override
  List<Object?> get props => [message];
}
