import 'package:equatable/equatable.dart';
import '../../domain/entities/sdp_negotiation.dart';

abstract class VideoState extends Equatable {
  const VideoState();

  @override
  List<Object?> get props => [];
}

class VideoInitial extends VideoState {
  const VideoInitial();
}

class VideoLoading extends VideoState {
  /// The last completed negotiation, kept so a re-negotiation does not blank what the previous one established.
  final SdpNegotiation? negotiation;

  const VideoLoading({this.negotiation});

  @override
  List<Object?> get props => [negotiation];
}

class VideoLoaded extends VideoState {
  final SdpNegotiation negotiation;

  const VideoLoaded(this.negotiation);

  @override
  List<Object?> get props => [negotiation];
}

class VideoError extends VideoState {
  final String message;

  const VideoError(this.message);

  @override
  List<Object?> get props => [message];
}
