import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../models/models.dart';

/// Camera rows over a 24 h axis. Each pill is a stored violation or a count of nearby violations; [showNow] draws the now-line.
class TimelineBoard extends StatelessWidget {
  final List<Camera> cameras;
  final List<SurveillanceEvent> events;
  final DateTime dayStart;
  final bool showNow;
  final double rowHeight;
  const TimelineBoard({super.key, required this.cameras, required this.events, required this.dayStart, required this.showNow, this.rowHeight = 64});

  static const double _labelW = 188;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final byCamera = <String, List<SurveillanceEvent>>{};
    for (final e in events) {
      byCamera.putIfAbsent(e.cameraId, () => []).add(e);
    }
    return LayoutBuilder(builder: (context, outer) {
      if (outer.maxWidth < _minW) {
        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(width: _minW, child: _board(context, _minW, now, byCamera)),
        );
      }
      return _board(context, outer.maxWidth, now, byCamera);
    });
  }

  static const double _minW = 600;

  Widget _board(BuildContext context, double width, DateTime now, Map<String, List<SurveillanceEvent>> byCamera) {
    return LayoutBuilder(builder: (context, box) {
      final trackW = (width - _labelW).clamp(240.0, 4000.0);
      final nowX = (now.hour * 60 + now.minute) / 1440 * trackW;
      return Column(children: [
        Row(children: [
          const SizedBox(width: _labelW),
          SizedBox(
            width: trackW,
            child: Stack(children: [
              const SizedBox(height: 22),
              for (var h = 0; h < 24; h += 3) Positioned(left: h / 24 * trackW, child: Text('${h.toString().padLeft(2, '0')}:00', style: AppTypography.labelSmall.copyWith(fontSize: 10.5, color: AppColors.textMuted))),
            ]),
          ),
        ]),
        Stack(children: [
          Column(children: [for (final c in cameras) _row(context, c, byCamera[c.id] ?? const [], trackW, dayStart)]),
          if (showNow)
            Positioned(
              left: _labelW + nowX,
              top: 0,
              bottom: 0,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                FractionalTranslation(translation: Offset(nowX > trackW - 48 ? -1 : 0, 0), child: Container(key: const Key('now-line-head'), padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2), decoration: BoxDecoration(color: AppColors.ink, borderRadius: AppRadius.pillAll), child: Text('${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}', style: TextStyle(color: AppColors.canvas, fontSize: 9.5, fontWeight: FontWeight.w700)))),
                Expanded(child: Container(key: const Key('now-line'), width: 1.5, color: AppColors.ink)),
              ]),
            ),
        ]),
      ]);
    });
  }

  Widget _row(BuildContext context, Camera cam, List<SurveillanceEvent> evs, double trackW, DateTime dayStart) {
    return SizedBox(
      height: rowHeight,
      child: Row(children: [
        SizedBox(
          width: _labelW,
          child: Row(children: [
            Container(width: 8, height: 8, decoration: BoxDecoration(shape: BoxShape.circle, color: cam.isActive ? AppColors.emerald : AppColors.textDisabled)),
            const SizedBox(width: 10),
            Expanded(child: Text(cam.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.titleSmall)),
          ]),
        ),
        SizedBox(
          width: trackW,
          height: rowHeight,
          child: Stack(alignment: Alignment.centerLeft, children: [
            Container(height: 1, color: AppColors.borderline),
            for (var h = 0; h < 24; h += 3) Positioned(left: h / 24 * trackW, top: 6, bottom: 6, child: Container(width: 1, color: AppColors.borderline.withValues(alpha: 0.55))),
            for (final g in _clusters(evs, trackW, dayStart)) _pill(context, g, trackW, dayStart),
          ]),
        ),
      ]),
    );
  }

  /// Events whose pills would overlap are drawn as one pill with a count, newest open event first.
  List<List<SurveillanceEvent>> _clusters(List<SurveillanceEvent> evs, double trackW, DateTime dayStart) {
    double x(SurveillanceEvent e) => (e.occurredAt.toLocal().difference(dayStart).inMinutes.clamp(0, 1439) / 1440 * trackW).clamp(0.0, trackW - 96);
    final sorted = [...evs]..sort((a, b) => a.occurredAt.compareTo(b.occurredAt));
    final out = <List<SurveillanceEvent>>[];
    for (final e in sorted) {
      if (out.isNotEmpty && x(e) - x(out.last.first) < 100) {
        out.last.add(e);
      } else {
        out.add([e]);
      }
    }
    for (final g in out) {
      g.sort((a, b) {
        final an = a.state.toUpperCase() == 'NEW' ? 0 : 1, bn = b.state.toUpperCase() == 'NEW' ? 0 : 1;
        return an != bn ? an - bn : b.occurredAt.compareTo(a.occurredAt);
      });
    }
    return out;
  }

  Widget _pill(BuildContext context, List<SurveillanceEvent> group, double trackW, DateTime dayStart) {
    final e = group.first;
    final more = group.length - 1;
    final mins = e.occurredAt.toLocal().difference(dayStart).inMinutes.clamp(0, 1439);
    const w = 96.0;
    final left = (mins / 1440 * trackW).clamp(0.0, trackW - w);
    final isNew = group.any((g) => g.state.toUpperCase() == 'NEW');
    final bg = isNew ? AppColors.ink : AppColors.pillInactiveBg;
    final fg = isNew ? AppColors.onInk : AppColors.textSecondary;
    String hm(SurveillanceEvent v) => '${v.occurredAt.toLocal().hour.toString().padLeft(2, '0')}:${v.occurredAt.toLocal().minute.toString().padLeft(2, '0')}';
    return Positioned(
      left: left,
      child: Tooltip(
        message: more > 0 ? '${group.length} violations. Open all records to review them.' : '${e.label} · ${e.state.toLowerCase()} · ${hm(e)}',
        child: GestureDetector(
          onTap: () => more > 0 ? context.go('/inbox') : context.push('/alerts/${e.id}', extra: e),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            child: Container(
              key: Key('timeline-pill-${e.id}'),
              width: w,
              height: 30,
              alignment: Alignment.center,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(color: bg, borderRadius: AppRadius.pillAll, border: isNew ? null : Border.all(color: AppColors.borderline)),
              child: Row(children: [Expanded(child: Text(e.label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w600, color: fg))), if (more > 0) Text(' +$more', style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.w700, color: fg))]),
            ),
          ),
        ),
      ),
    );
  }
}
