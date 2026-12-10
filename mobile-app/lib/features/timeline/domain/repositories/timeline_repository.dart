import '../entities/timeline_snapshot.dart';

abstract class ITimelineRepository {
  /// The cameras and violations of one site, read from the server.
  Future<TimelineSnapshot> getTimeline(String siteId);
}
