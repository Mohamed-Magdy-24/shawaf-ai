import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';

/// Everything the two operations pages render for one site, in one read:
/// the site's cameras, which the camera wall grids and the live control
/// room switches between.
///
/// There is no operations endpoint on the server. The repository takes the
/// same camera read the cameras feature takes, so the wall and the control
/// room show the numbers the Cameras page shows. The selected site itself
/// is not part of the snapshot: it stays with SiteCubit (it is global
/// state, switched from the shell), exactly as in the overview snapshot.
class OperationsSnapshot extends Equatable {
  final String siteId;
  final List<Camera> cameras;

  const OperationsSnapshot({
    required this.siteId,
    required this.cameras,
  });

  @override
  List<Object?> get props => [siteId, cameras];
}
