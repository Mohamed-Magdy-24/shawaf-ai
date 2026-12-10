import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';
import 'nvr_record.dart';
import 'saved_zone.dart';

/// Everything the sites page renders: the sites on this server. The read
/// is the sites feature's own read, taken again here the way the
/// operations snapshot takes the cameras read again — the selected site
/// itself is not part of the snapshot: it stays with SiteCubit, which is
/// global shell state.
class InfrastructureSitesSnapshot extends Equatable {
  final List<Site> sites;

  const InfrastructureSitesSnapshot({required this.sites});

  @override
  List<Object?> get props => [sites];
}

/// Everything the saved-zones page renders for one site: every zone saved
/// on the site's cameras, with its name and rules.
class InfrastructureZonesSnapshot extends Equatable {
  final String siteId;
  final List<SavedZone> zones;

  const InfrastructureZonesSnapshot({
    required this.siteId,
    required this.zones,
  });

  @override
  List<Object?> get props => [siteId, zones];
}

/// Everything the NVR page's inventory card renders for one site: the
/// registered recorders. The add-a-recorder form below it is local page
/// state and is not part of the snapshot.
class InfrastructureNvrsSnapshot extends Equatable {
  final String siteId;
  final List<NvrRecord> nvrs;

  const InfrastructureNvrsSnapshot({
    required this.siteId,
    required this.nvrs,
  });

  @override
  List<Object?> get props => [siteId, nvrs];
}
