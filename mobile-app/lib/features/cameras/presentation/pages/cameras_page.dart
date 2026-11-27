import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/progress_ring.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/side_drawer.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/widgets/site_error_view.dart';
import '../cubit/camera_stream_cubit.dart';
import '../widgets/camera_admin_actions.dart';

enum _Filter { all, streaming, other }

/// Cameras: project-style cards with a health ring and a right-hand detail drawer.
/// Cards show only stored values: worker FPS against the configured target, health, violations.
class CamerasPage extends StatefulWidget {
  const CamerasPage({super.key});
  @override
  State<CamerasPage> createState() => _CamerasPageState();
}

class _CamerasPageState extends State<CamerasPage> {
  _Filter _filter = _Filter.all;

  @override
  Widget build(BuildContext context) {
    final siteState = context.watch<SiteCubit>().state;
    if (siteState is SiteInitial) {
      context.read<SiteCubit>().loadSites();
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (siteState is SiteError) return SiteErrorView(state: siteState);
    if (siteState is! SiteLoaded) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    final site = siteState.selectedSite;
    final camState = context.watch<CameraStreamCubit>().state;
    final alertState = context.watch<AlertInboxCubit>().state;
    final alerts = alertState is AlertInboxLoaded ? alertState.alerts : alertState is AlertInboxDegradedOffline ? alertState.cachedAlerts : <SurveillanceEvent>[];
    final cams = camState is CameraStreamLoaded ? camState.cameras : <Camera>[];
    final streaming = cams.where((c) => c.healthStatus.toUpperCase() == 'STREAMING').toList();
    final shown = switch (_filter) { _Filter.all => cams, _Filter.streaming => streaming, _Filter.other => cams.where((c) => !streaming.contains(c)).toList() };

    return LayoutBuilder(builder: (context, box) {
      final cols = box.maxWidth >= AppBreakpoints.wide ? 4 : box.maxWidth >= AppBreakpoints.medium ? 3 : box.maxWidth >= AppBreakpoints.compact ? 2 : 1;
      return ListView(
        padding: EdgeInsets.fromLTRB(box.maxWidth >= AppBreakpoints.compact ? 24 : 14, 8, box.maxWidth >= AppBreakpoints.compact ? 24 : 14, 100),
        children: [
          Reveal(
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Cameras', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
                  const SizedBox(height: 4),
                  Row(children: [
                    CountUp(value: streaming.length, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                    Text(' of ${cams.length} streaming at ${site.code}', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                  ]),
                ]),
              ),
              FilledButton.icon(key: const Key('add-camera'), onPressed: () => context.push('/cameras/add'), icon: const Icon(Icons.add_rounded, size: 18), label: const Text('Add camera')),
            ]),
          ),
          const SizedBox(height: 16),
          Reveal(
            index: 1,
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              FilterPill(label: 'All', count: cams.length, active: _filter == _Filter.all, onTap: () => setState(() => _filter = _Filter.all)),
              FilterPill(label: 'Streaming', count: streaming.length, active: _filter == _Filter.streaming, onTap: () => setState(() => _filter = _Filter.streaming)),
              FilterPill(label: 'No signal', count: cams.length - streaming.length, active: _filter == _Filter.other, onTap: () => setState(() => _filter = _Filter.other)),
            ]),
          ),
          const SizedBox(height: 18),
          if (camState is CameraStreamInitial || (camState is CameraStreamLoading && cams.isEmpty))
            const ShimmerSkeletonCard()
          else if (camState is CameraStreamError)
            ErrorStateView(errorMessage: camState.message, onRetry: () => context.read<CameraStreamCubit>().loadCameras(site.id))
          else if (cams.isEmpty)
            _Empty(onAdd: () => context.push('/cameras/add'), code: site.code)
          else if (shown.isEmpty)
            Padding(padding: const EdgeInsets.all(40), child: Center(child: Text('No cameras match this filter.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
          else
            Wrap(spacing: 16, runSpacing: 16, children: [
              for (var i = 0; i < shown.length; i++)
                SizedBox(
                  width: (box.maxWidth - (box.maxWidth >= AppBreakpoints.compact ? 48 : 28) - 16 * (cols - 1)) / cols,
                  child: Reveal(index: i + 2, child: _CameraCard(camera: shown[i], alerts: alerts.where((a) => a.cameraId == shown[i].id).toList(), onOpen: () => _openDrawer(context, shown[i], alerts.where((a) => a.cameraId == shown[i].id).toList()))),
                ),
            ]),
        ],
      );
    });
  }

  void _openDrawer(BuildContext context, Camera cam, List<SurveillanceEvent> evs) {
    showSideDrawer<void>(
      context,
      title: cam.name,
      subtitle: cam.healthLabel,
      builder: (ctx) => _CameraDetail(camera: cam, events: evs),
    );
  }
}

class _Empty extends StatelessWidget {
  final VoidCallback onAdd;
  final String code;
  const _Empty({required this.onAdd, required this.code});
  @override
  Widget build(BuildContext context) => SoftCard(
        padding: const EdgeInsets.all(40),
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.videocam_off_outlined, size: 38, color: AppColors.textDisabled),
            const SizedBox(height: 12),
            Text('No cameras at $code yet', style: AppTypography.titleMedium),
            const SizedBox(height: 4),
            Text('Add a camera by its RTSP address or through an NVR.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted)),
            const SizedBox(height: 16),
            FilledButton(onPressed: onAdd, child: const Text('Add camera')),
          ]),
        ),
      );
}

double? _ringValue(Camera c) => (c.fpsTarget > 0 && c.hasLiveHealthSignal) ? (c.currentFPS / c.fpsTarget).clamp(0.0, 1.0) : null;

class _CameraCard extends StatelessWidget {
  final Camera camera;
  final List<SurveillanceEvent> alerts;
  final VoidCallback onOpen;
  const _CameraCard({required this.camera, required this.alerts, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final streaming = camera.healthStatus.toUpperCase() == 'STREAMING';
    final open = alerts.where((a) => a.state.toUpperCase() == 'NEW').length;
    final ring = _ringValue(camera);
    return SoftCard(
      key: Key('camera-card-${camera.id}'),
      onTap: onOpen,
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(camera.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.titleMedium),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(color: streaming ? AppColors.pillActiveBg : AppColors.pillInactiveBg, borderRadius: AppRadius.pillAll),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Container(width: 6, height: 6, decoration: BoxDecoration(shape: BoxShape.circle, color: streaming ? AppColors.mintOnDark : AppColors.dim)),
                  const SizedBox(width: 6),
                  Text(camera.healthLabel.toLowerCase(), style: AppTypography.labelSmall.copyWith(color: streaming ? AppColors.pillActiveFg : AppColors.pillInactiveFg, fontSize: 11)),
                ]),
              ),
            ]),
          ),
          ProgressRing(value: ring, centerText: ring == null ? '–' : '${(ring * 100).round()}%', size: 60),
        ]),
        const SizedBox(height: 18),
        Row(children: [
          Expanded(child: _Fact(label: 'FPS now', value: camera.hasLiveHealthSignal ? camera.currentFPS.toStringAsFixed(1) : '–')),
          Expanded(child: _Fact(label: 'Target', value: camera.fpsTargetLabel)),
          Expanded(child: _Fact(label: 'To review', value: '$open')),
        ]),
        const SizedBox(height: 16),
        Row(children: [
          Expanded(
            child: OutlinedButton.icon(key: Key('live-${camera.id}'), onPressed: () => context.push('/cameras/${camera.id}', extra: camera), icon: const Icon(Icons.play_arrow_rounded, size: 18), label: const Text('Live view')),
          ),
        ]),
      ]),
    );
  }
}

class _Fact extends StatelessWidget {
  final String label, value;
  const _Fact({required this.label, required this.value});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: AppTypography.labelSmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 2),
        Text(value, style: AppTypography.titleMedium),
      ]);
}

class _CameraDetail extends StatelessWidget {
  final Camera camera;
  final List<SurveillanceEvent> events;
  const _CameraDetail({required this.camera, required this.events});

  @override
  Widget build(BuildContext context) {
    final sorted = [...events]..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    String hb = 'No heartbeat received';
    final raw = camera.lastHeartbeat;
    if (raw != null && raw.isNotEmpty) {
      final t = DateTime.tryParse(raw);
      if (t != null) hb = DateFormat('d MMM, HH:mm:ss').format(t.toLocal());
    }
    return ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 28), children: [
      SoftCard(
        color: AppColors.elevated,
        shadow: false,
        padding: const EdgeInsets.all(16),
        child: Column(children: [
          _Row('Health', camera.healthLabel.toLowerCase()),
          _Row('Last heartbeat', hb),
          _Row('FPS now / target', '${camera.hasLiveHealthSignal ? camera.currentFPS.toStringAsFixed(1) : '–'} / ${camera.fpsTargetLabel}'),
          if (camera.inferenceStatus != null && camera.inferenceStatus!.isNotEmpty) _Row('Inference', camera.inferenceStatus!.toLowerCase()),
          if (camera.inferenceMessage != null && camera.inferenceMessage!.isNotEmpty) _Row('Note', camera.inferenceMessage!),
        ]),
      ),
      const SizedBox(height: 14),
      Row(children: [
        Expanded(child: FilledButton.icon(key: const Key('drawer-live'), onPressed: () { Navigator.of(context).pop(); context.push('/cameras/${camera.id}', extra: camera); }, icon: const Icon(Icons.play_arrow_rounded, size: 18), label: const Text('Live view'))),
      ]),
      const SizedBox(height: 14),
      CameraAdminActions(camera: camera, onDeleted: () => Navigator.of(context).pop()),
      const SizedBox(height: 22),
      Text('Recent violations', style: AppTypography.titleMedium),
      const SizedBox(height: 10),
      if (sorted.isEmpty)
        Text('No violations recorded for this camera.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
      else
        for (final e in sorted.take(8))
          ListTile(
            contentPadding: EdgeInsets.zero,
            dense: true,
            title: Text(e.label, style: AppTypography.titleSmall),
            subtitle: Text('${DateFormat('d MMM, HH:mm').format(e.occurredAt.toLocal())} · ${e.state.toLowerCase()}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            trailing: const Icon(Icons.chevron_right_rounded),
            onTap: () { Navigator.of(context).pop(); context.push('/alerts/${e.id}', extra: e); },
          ),
    ]);
  }
}

class _Row extends StatelessWidget {
  final String k, v;
  const _Row(this.k, this.v);
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Text(k, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))),
          const SizedBox(width: 12),
          Flexible(child: Text(v, textAlign: TextAlign.right, style: AppTypography.bodyMedium)),
        ]),
      );
}
