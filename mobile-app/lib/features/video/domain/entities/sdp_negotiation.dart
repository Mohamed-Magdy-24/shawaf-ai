import 'package:equatable/equatable.dart';

/// One completed WebRTC SDP negotiation for one camera: the offer was
/// answered by the edged proxy and [answerSdp] is the answer to hand to
/// the peer connection.
///
/// The live viewport used to read the answer out of the raw response map
/// itself (and throw on an empty one). The repository now makes that
/// guarantee, so a negotiation that reaches the viewport always carries
/// a usable answer.
class SdpNegotiation extends Equatable {
  final String siteId;
  final String cameraId;
  final String streamProfile;
  final String answerSdp;

  const SdpNegotiation({
    required this.siteId,
    required this.cameraId,
    required this.streamProfile,
    required this.answerSdp,
  });

  @override
  List<Object?> get props => [siteId, cameraId, streamProfile, answerSdp];
}
