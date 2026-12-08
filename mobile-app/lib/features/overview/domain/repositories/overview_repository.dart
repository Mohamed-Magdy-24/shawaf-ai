import '../entities/overview_snapshot.dart';

abstract class IOverviewRepository {
  /// The violations, cameras and presence of one site, read from the server.
  Future<OverviewSnapshot> getOverview(String siteId);
}
