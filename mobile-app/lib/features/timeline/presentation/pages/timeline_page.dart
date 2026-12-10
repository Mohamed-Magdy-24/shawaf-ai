import '../../../../core/ui/adaptive_header.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/timeline_snapshot.dart';
import '../cubit/timeline_cubit.dart';
import '../widgets/timeline_board.dart';
import '../../../alerts/presentation/widgets/clean_violations.dart';

enum TimelineDay { today, yesterday }

/// Violations per camera across one day. Every bar is a real stored event; the line is "now".
class TimelinePage extends StatefulWidget {
  const TimelinePage({super.key});
  @override
  State<TimelinePage> createState() => _TimelinePageState();
}

class _TimelinePageState extends State<TimelinePage> {
  TimelineDay _day = TimelineDay.today;

  /// The id-name-active signature of a camera list. The page compares it
  /// with the cameras the cameras feature's own cubit holds so a change
  /// there (an edit or delete from the Cameras page, a registration)
  /// refreshes this page's snapshot, exactly as it did when the page read
  /// that cubit directly.
  static String _cameraSignature(List<Camera> cameras) =>
      cameras.map((c) => '${c.id}:${c.name}:${c.isActive}').join(',');

  /// The id-and-state signature of a violation list, the same signature
  /// the overview page diffs the inbox by. The page compares it with the
  /// violations the alerts feature's own cubit holds so a change there (a
  /// new violation, an acted-on one, a cleaned inbox) refreshes this
  /// page's snapshot, exactly as it did when the page read that cubit
  /// directly.
  static String _alertSignature(List<SurveillanceEvent> alerts) =>
      alerts.map((e) => '${e.id}:${e.state}').join(',');

  @override
  Widget build(BuildContext context) {
    final siteState = context.watch<SiteCubit>().state;
    final site = siteState is SiteLoaded ? siteState.selectedSite : null;
    final alertState = context.watch<AlertInboxCubit>().state;
    final camState = context.watch<CameraStreamCubit>().state;
    final tlState = context.watch<TimelineCubit>().state;

    TimelineSnapshot? snapshot;
    if (tlState is TimelineLoaded) snapshot = tlState.snapshot;
    if (tlState is TimelineLoading) snapshot = tlState.snapshot;
    final forSite =
        site != null && snapshot != null && snapshot.siteId == site.id;

    // The two source lists the page used to read directly, watched now
    // only as change signals: null while a cubit has no settled list to
    // compare against.
    List<Camera>? streamCameras;
    if (camState is CameraStreamLoaded) streamCameras = camState.cameras;
    if (camState is CameraStreamEmpty) streamCameras = const [];
    List<SurveillanceEvent>? inboxAlerts;
    if (alertState is AlertInboxLoaded) inboxAlerts = alertState.alerts;
    if (alertState is AlertInboxDegradedOffline) {
      inboxAlerts = alertState.cachedAlerts;
    }
    if (alertState is AlertInboxEmpty) inboxAlerts = const [];

    // First visit, a site switch and a changed source list each (re)load
    // the snapshot; a load already in flight is left alone, and after a
    // failure the cubit itself refuses to re-ask the same site inside its
    // retry cooldown.
    if (site != null &&
        (tlState is TimelineInitial ||
            tlState is TimelineError ||
            (tlState is! TimelineLoading &&
                (!forSite ||
                    (tlState is TimelineLoaded &&
                        ((streamCameras != null &&
                                _cameraSignature(snapshot.cameras) !=
                                    _cameraSignature(streamCameras)) ||
                            (inboxAlerts != null &&
                                _alertSignature(snapshot.alerts) !=
                                    _alertSignature(inboxAlerts)))))))) {
      context.read<TimelineCubit>().load(site.id);
    }

    // Nothing is derived until the snapshot for this site has answered,
    // so a refresh never flashes an empty board. A failed read answers
    // the way the page always answered one: the empty state, no invented
    // error.
    final cameras = forSite ? snapshot.cameras : <Camera>[];
    final alerts = forSite ? snapshot.alerts : <SurveillanceEvent>[];
    final loading = !forSite &&
        (tlState is TimelineInitial || tlState is TimelineLoading);

    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day).subtract(Duration(days: _day == TimelineDay.yesterday ? 1 : 0));
    final end = start.add(const Duration(days: 1));
    final dayEvents = alerts.where((e) {
      final t = e.occurredAt.toLocal();
      return !t.isBefore(start) && t.isBefore(end);
    }).toList();
    final byCamera = <String, List<SurveillanceEvent>>{};
    for (final e in dayEvents) {
      byCamera.putIfAbsent(e.cameraId, () => []).add(e);
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Reveal(
          child: AdaptiveHeader(
            trailingWidth: isAdminUser(context) ? 340 : 220,
            crossAxisAlignment: CrossAxisAlignment.end,
            lead: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Timeline', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
              const SizedBox(height: 4),
              Wrap(children: [
                CountUp(value: dayEvents.length, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                Text(' violations across ${byCamera.length} of ${cameras.length} cameras', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              ]),
            ]),
            trailing: Row(mainAxisSize: MainAxisSize.min, children: [const CleanViolationsButton(), if (isAdminUser(context)) const SizedBox(width: 10), Segmented<TimelineDay>(options: TimelineDay.values, selected: _day, label: (d) => d == TimelineDay.today ? 'Today' : 'Yesterday', onChanged: (d) => setState(() => _day = d))]),
          ),
        ),
        const SizedBox(height: 20),
        Reveal(
          index: 1,
          child: SoftCard(
            padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
            child: loading && cameras.isEmpty
                ? const SizedBox(height: 200, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                : cameras.isEmpty
                    ? _empty('No cameras yet', 'Add a camera and its violations will be plotted here by time of day.', actionLabel: 'Add camera', onAction: () => context.go('/cameras/add'))
                    : TimelineBoard(cameras: cameras, events: dayEvents, dayStart: start, showNow: _day == TimelineDay.today),
          ),
        ),
        if (cameras.isNotEmpty && dayEvents.isEmpty && !loading)
          Padding(padding: const EdgeInsets.only(top: 14), child: Text('No violations recorded ${_day == TimelineDay.today ? 'today' : 'yesterday'}.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))),
      ],
    );
  }

  Widget _empty(String title, String body, {String? actionLabel, VoidCallback? onAction}) => SizedBox(
        height: 220,
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(AppIcons.timeline, size: 34, color: AppColors.textDisabled),
            const SizedBox(height: 12),
            Text(title, style: AppTypography.titleMedium),
            const SizedBox(height: 4),
            Text(body, textAlign: TextAlign.center, style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted)),
            if (actionLabel != null) Padding(padding: const EdgeInsets.only(top: 14), child: FilledButton(onPressed: onAction, child: Text(actionLabel))),
          ]),
        ),
      );
}
