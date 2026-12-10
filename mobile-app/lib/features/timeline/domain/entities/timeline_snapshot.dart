import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';

/// Everything the timeline page renders for one site, in one composed
/// read: the site's cameras (the board's rows) and the site's violations
/// (the board's pills). The page keeps filtering the violations to the
/// selected day locally, exactly as it filtered the two source cubits'
/// lists before, so switching between today and yesterday never needs a
/// second read.
///
/// There is no timeline endpoint on the server. The repository composes
/// the same two reads the overview snapshot composes — the violations
/// read and the site camera read — so the timeline can never drift into
/// a second event or camera shape. The selected site itself is not part
/// of the snapshot: it stays with SiteCubit (it is global state,
/// switched from the shell), exactly as in the overview snapshot.
class TimelineSnapshot extends Equatable {
  final String siteId;
  final List<Camera> cameras;
  final List<SurveillanceEvent> alerts;

  const TimelineSnapshot({
    required this.siteId,
    required this.cameras,
    required this.alerts,
  });

  @override
  List<Object?> get props => [siteId, cameras, alerts];
}
