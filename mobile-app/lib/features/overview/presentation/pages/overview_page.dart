import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/load_gate.dart';
import '../../../../core/ui/progress_ring.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/widgets/site_error_view.dart';
import '../../../timeline/presentation/widgets/timeline_board.dart';
import '../../domain/entities/overview_snapshot.dart';
import '../cubit/overview_cubit.dart';

/// Overview: hero violation count with an hourly sparkline, stat cards, today's timeline board
/// and a dark "Next up" card. Everything shown is read from the backend through the cubits.
class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key});

  /// The id-and-state signature AlertInboxCubit keeps for its own change
  /// detection. The page compares it with the snapshot it renders so a
  /// changed inbox (the shell polls it every few seconds) refreshes the
  /// overview, exactly as it did when the page read the inbox directly.
  static String _signature(List<SurveillanceEvent> alerts) => alerts.map((e) => '${e.id}:${e.state}').join(',');

  @override
  Widget build(BuildContext context) {
    final siteState = context.watch<SiteCubit>().state;
    if (siteState is SiteError) return SiteErrorView(state: siteState);
    if (siteState is! SiteLoaded) {
      if (siteState is SiteInitial) context.read<SiteCubit>().loadSites();
      return ListView.builder(padding: const EdgeInsets.all(24), itemCount: 3, itemBuilder: (_, __) => const ShimmerSkeletonCard());
    }
    final site = siteState.selectedSite;
    final overviewState = context.watch<OverviewCubit>().state;
    final alertState = context.watch<AlertInboxCubit>().state;
    final auth = context.watch<AuthCubit>().state;

    OverviewSnapshot? snapshot;
    if (overviewState is OverviewLoaded) snapshot = overviewState.snapshot;
    if (overviewState is OverviewLoading) snapshot = overviewState.snapshot;
    final forSite = snapshot != null && snapshot.siteId == site.id;

    // First visit, a site switch and a changed inbox each (re)load the
    // snapshot; a load already in flight is left alone, and after a
    // failure the cubit itself refuses to retry the same site.
    if (overviewState is OverviewInitial ||
        overviewState is OverviewError ||
        (overviewState is! OverviewLoading &&
            (!forSite ||
                (overviewState is OverviewLoaded &&
                    (alertState is AlertInboxLoaded || alertState is AlertInboxDegradedOffline) &&
                    _signature(snapshot.alerts) != _signature(alertState.visibleAlerts))))) {
      context.read<OverviewCubit>().load(site.id);
    }

    // Nothing of the numbers is built until the snapshot for this site has
    // answered, so a refresh never flashes zeros. A failed read answers the
    // way the page always answered one: empty figures, no invented error.
    final ready = overviewState is OverviewError || forSite;
    final cams = forSite ? snapshot.cameras : <Camera>[];
    final alerts = forSite ? snapshot.alerts : <SurveillanceEvent>[];
    final staff = forSite ? snapshot.presence.length : 0;

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final yesterday = today.subtract(const Duration(days: 1));
    bool on(SurveillanceEvent e, DateTime d) {
      final t = e.occurredAt.toLocal();
      return !t.isBefore(d) && t.isBefore(d.add(const Duration(days: 1)));
    }

    final todayEv = alerts.where((e) => on(e, today)).toList();
    final yEv = alerts.where((e) => on(e, yesterday)).length;
    final hourly = List<double>.filled(now.hour + 1, 0);
    for (final e in todayEv) {
      hourly[e.occurredAt.toLocal().hour] += 1;
    }
    final open = alerts.where((e) => e.state.toUpperCase() == 'NEW').toList()..sort((a, b) => b.occurredAt.compareTo(a.occurredAt));
    final streaming = cams.where((c) => c.healthStatus.toUpperCase() == 'STREAMING').length;
    final name = auth is AuthAuthenticated ? auth.username : '';
    final greeting = now.hour < 12 ? 'Good morning' : now.hour < 18 ? 'Good afternoon' : 'Good evening';

    return LoadGate(ready: ready, child: LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= AppBreakpoints.medium;
      final hero = Reveal(index: 1, child: _Hero(total: todayEv.length, yesterday: yEv, hourly: hourly));
      final stats = Reveal(
        index: 2,
        child: Column(children: [
          _Stat(icon: AppIcons.camera, label: 'Cameras streaming', trailing: ProgressRing(value: cams.isEmpty ? null : streaming / cams.length, centerText: cams.isEmpty ? '–' : '${(streaming * 100 / cams.length).round()}%', size: 54), onTap: () => context.go('/cameras'), child: Row(children: [CountUp(value: streaming, style: AppTypography.displayLarge.copyWith(fontSize: 30)), Text(' / ${cams.length}', style: AppTypography.titleLarge.copyWith(color: AppColors.textMuted))])),
          const SizedBox(height: 14),
          _Stat(icon: AppIcons.violations, label: 'Awaiting review', child: CountUp(value: open.length, style: AppTypography.displayLarge.copyWith(fontSize: 30, color: open.isEmpty ? AppColors.ink : AppColors.sev1Red)), onTap: () => context.go('/inbox')),
          const SizedBox(height: 14),
          _Stat(icon: AppIcons.idBadge, label: 'Staff identified', child: CountUp(value: staff, style: AppTypography.displayLarge.copyWith(fontSize: 30)), onTap: () => context.go('/employees/presence')),
        ]),
      );
      final next = Reveal(index: 3, child: _NextUp(event: open.isEmpty ? null : open.first, more: math.max(0, open.length - 1)));
      final board = Reveal(
        index: 4,
        child: SoftCard(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Expanded(child: Text('Today on the floor', style: AppTypography.titleLarge)),
              TextButton(onPressed: () => context.go('/timeline'), child: const Text('Open timeline')),
            ]),
            const SizedBox(height: 6),
            cams.isEmpty
                ? SizedBox(height: 120, child: Center(child: Text('Add a camera to see its violations here.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
                : TimelineBoard(cameras: cams.take(5).toList(), events: todayEv, dayStart: today, showNow: true, rowHeight: 54),
          ]),
        ),
      );

      return ListView(
        padding: EdgeInsets.fromLTRB(wide ? 24 : 14, 8, wide ? 24 : 14, 100),
        children: [
          Reveal(
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('$greeting${name.isEmpty ? '' : ', $name'}', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                  const SizedBox(height: 4),
                  Text('${site.code} · ${DateFormat('EEEE, d MMMM').format(now)}', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                ]),
              ),
            ]),
          ),
          const SizedBox(height: 20),
          if (wide) ...[
            IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [Expanded(flex: 5, child: hero), const SizedBox(width: 16), Expanded(flex: 4, child: stats)])),
            const SizedBox(height: 16),
            Row(crossAxisAlignment: CrossAxisAlignment.start, children: [Expanded(flex: 5, child: board), const SizedBox(width: 16), Expanded(flex: 4, child: next)]),
          ] else ...[
            hero,
            const SizedBox(height: 14),
            stats,
            const SizedBox(height: 14),
            next,
            const SizedBox(height: 14),
            board,
          ],
        ],
      );
    }));
  }
}

class _Hero extends StatelessWidget {
  final int total, yesterday;
  final List<double> hourly;
  const _Hero({required this.total, required this.yesterday, required this.hourly});

  @override
  Widget build(BuildContext context) {
    final diff = total - yesterday;
    return SoftCard(
      inverted: true,
      padding: const EdgeInsets.all(26),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Violations today', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk70)),
        const SizedBox(height: 10),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          CountUp(value: total, style: AppTypography.displayLarge.copyWith(fontSize: 64, color: AppColors.onInk, height: 1)),
          const SizedBox(width: 14),
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(color: AppColors.onDarkFaint, borderRadius: AppRadius.pillAll),
              child: Text(diff == 0 ? 'same as yesterday' : '${diff > 0 ? '+' : ''}$diff vs yesterday', style: AppTypography.labelSmall.copyWith(color: AppColors.onInk, fontSize: 11.5)),
            ),
          ),
        ]),
        const SizedBox(height: 22),
        SizedBox(height: 110, width: double.infinity, child: CustomPaint(painter: _SparkPainter(hourly))),
        const SizedBox(height: 6),
        Text('Per hour since midnight', style: AppTypography.labelSmall.copyWith(color: AppColors.onInk54)),
      ]),
    );
  }
}

class _SparkPainter extends CustomPainter {
  final List<double> v;
  _SparkPainter(this.v);
  @override
  void paint(Canvas canvas, Size size) {
    final base = Paint()..color = AppColors.onDarkLine..strokeWidth = 1;
    canvas.drawLine(Offset(0, size.height - 1), Offset(size.width, size.height - 1), base);
    if (v.length < 2) return;
    final m = math.max(1.0, v.reduce(math.max));
    Offset p(int i) => Offset(size.width * i / (v.length - 1), (size.height - 8) * (1 - v[i] / m) + 4);
    final path = Path()..moveTo(p(0).dx, p(0).dy);
    for (var i = 1; i < v.length; i++) {
      final c = (p(i - 1).dx + p(i).dx) / 2;
      path.cubicTo(c, p(i - 1).dy, c, p(i).dy, p(i).dx, p(i).dy);
    }
    final area = Path.from(path)..lineTo(size.width, size.height)..lineTo(0, size.height)..close();
    canvas.drawPath(area, Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [AppColors.onDarkFaint, AppColors.transparent]).createShader(Offset.zero & size));
    canvas.drawPath(path, Paint()..style = PaintingStyle.stroke..strokeWidth = 2.4..strokeCap = StrokeCap.round..color = AppColors.onInk);
    canvas.drawCircle(p(v.length - 1), 4.5, Paint()..color = AppColors.onInk);
  }

  @override
  bool shouldRepaint(_SparkPainter o) => o.v != v;
}

class _Stat extends StatelessWidget {
  final IconData icon;
  final String label;
  final Widget child;
  final Widget? trailing;
  final VoidCallback onTap;
  const _Stat({required this.icon, required this.label, required this.child, required this.onTap, this.trailing});

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      onTap: onTap,
      padding: const EdgeInsets.fromLTRB(22, 18, 22, 18),
      child: Row(children: [
        Container(width: 40, height: 40, decoration: BoxDecoration(color: AppColors.pillInactiveBg, shape: BoxShape.circle), child: Icon(icon, size: 19, color: AppColors.ink)),
        const SizedBox(width: 16),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [Text(label, style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)), const SizedBox(height: 2), child])),
        if (trailing != null) trailing!,
      ]),
    );
  }
}

class _NextUp extends StatelessWidget {
  final SurveillanceEvent? event;
  final int more;
  const _NextUp({required this.event, required this.more});

  @override
  Widget build(BuildContext context) {
    final e = event;
    return SoftCard(
      inverted: true,
      padding: const EdgeInsets.all(24),
      child: e == null
          ? Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Next up', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk70)),
              const SizedBox(height: 22),
              Icon(AppIcons.success, color: AppColors.onInk, size: 30),
              const SizedBox(height: 12),
              Text('All clear', style: AppTypography.headlineMedium.copyWith(color: AppColors.onInk)),
              const SizedBox(height: 4),
              Text('No violations are waiting for review.', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk60)),
            ])
          : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Text('Next up', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk70)),
                const Spacer(),
                if (more > 0) Text('+$more more', style: AppTypography.labelSmall.copyWith(color: AppColors.onInk60)),
              ]),
              const SizedBox(height: 18),
              Text(e.label, style: AppTypography.headlineMedium.copyWith(color: AppColors.onInk, fontSize: 24)),
              const SizedBox(height: 6),
              Text('${e.cameraName ?? e.cameraId} · ${DateFormat('HH:mm, d MMM').format(e.occurredAt.toLocal())}', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk60)),
              const SizedBox(height: 22),
              GestureDetector(
                onTap: () => context.push('/alerts/${e.id}', extra: e),
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: Container(
                    key: const Key('next-up-review'),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    decoration: BoxDecoration(color: AppColors.onInk, borderRadius: AppRadius.pillAll),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [Text('Review', style: AppTypography.labelLarge.copyWith(color: AppColors.fixedInk)), const SizedBox(width: 6), Icon(AppIcons.forwardRounded, size: 16, color: AppColors.fixedInk)]),
                  ),
                ),
              ),
            ]),
    );
  }
}
