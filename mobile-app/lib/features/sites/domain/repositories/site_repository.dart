import '../../../../models/models.dart';

abstract class ISiteRepository {
  Future<List<Site>> getSites();

  /// Creates a site from values the admin typed. Nothing is defaulted client-side.
  Future<Site> createSite({
    required String name,
    required String code,
    required String timezone,
    String? location,
  });
}
