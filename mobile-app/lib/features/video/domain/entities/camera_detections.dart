import 'package:equatable/equatable.dart';
import 'live_overlay.dart';

/// One detections read for one camera: the worker's latest overlay
/// snapshot — null when the worker reported none — and the server's
/// reason string when it sent one.
///
/// The overlay widget used to pull both out of the raw response itself;
/// it now turns this pair into its status line exactly as before.
class CameraDetections extends Equatable {
  final LiveOverlay? overlay;
  final String? reason;

  const CameraDetections({this.overlay, this.reason});

  @override
  List<Object?> get props => [overlay, reason];
}
