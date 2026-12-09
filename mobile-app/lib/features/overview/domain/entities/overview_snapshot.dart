import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';

/// Everything the Overview page renders for one site, in one read: the
/// site's violations, its cameras and who is present now.
///
/// There is no overview endpoint on the server. The repository composes the
/// same three reads the page used to take from the alert, camera and
/// employee cubits, so the numbers on the page are the numbers those
/// features show. The selected site itself and the signed-in user are not
/// part of the snapshot: the site stays with SiteCubit (it is global state,
/// switched from the shell) and the greeting stays with AuthCubit.
class OverviewSnapshot extends Equatable {
  final String siteId;
  final List<SurveillanceEvent> alerts;
  final List<Camera> cameras;
  final List<EmployeePresence> presence;

  const OverviewSnapshot({
    required this.siteId,
    required this.alerts,
    required this.cameras,
    required this.presence,
  });

  @override
  List<Object?> get props => [siteId, alerts, cameras, presence];
}
