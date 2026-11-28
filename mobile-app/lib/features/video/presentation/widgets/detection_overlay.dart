import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';

/// One person the AI worker really detected in the latest inferred frame (0..1 coordinates).
class OverlayPerson {
  final double x1, y1, x2, y2, confidence;
  final int trackId;
  final bool inZone;

  /// Face-match lead, present only while the admin has face matching on.
  final String? employeeId, employeeName, department;
  final double? identityConfidence;

  /// 'worker' (matched to an enrolled employee, a lead to confirm), 'visitor' (looked at, no match, matching on)
  /// or 'person' (the worker cannot tell: matching off, nobody enrolled, or too early).
  final String role;

  /// Seconds this person has been inside the zone; null when outside it.
  final double? dwellSec;
  const OverlayPerson(this.x1, this.y1, this.x2, this.y2, this.confidence,
      this.trackId, this.inZone,
      {this.employeeId,
      this.employeeName,
      this.department,
      this.identityConfidence,
      this.role = 'person',
      this.dwellSec});
}

/// How long the zone has been occupied or empty, measured by the worker from real tracks.
class ZoneTimerState {
  final bool occupied, seenOccupied;
  final int people;
  final double stateSec, watchingSec;
  const ZoneTimerState(
      {required this.occupied,
      required this.seenOccupied,
      required this.people,
      required this.stateSec,
      required this.watchingSec});

  static ZoneTimerState? parse(dynamic j) {
    if (j is! Map) return null;
    double d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;
    return ZoneTimerState(
        occupied: j['occupied'] == true,
        seenOccupied: j['seen_occupied'] == true,
        people: (j['people'] as num?)?.toInt() ?? 0,
        stateSec: d(j['state_sec']),
        watchingSec: d(j['watching_sec']));
  }
}

/// mm:ss, or h:mm:ss from one hour.
String formatDwell(double seconds) {
  final s = seconds.isNaN || seconds < 0 ? 0 : seconds.floor();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// Text above a person's box. Unknown person: "Person ID: Unknown · Dept: Unknown". A face-match lead on
/// enrolled data shows the real name (and department when the worker sends it). Then time in the zone.
String overlayLabel(OverlayPerson p) {
  final parts = <String>[];
  if (p.employeeId != null) {
    parts.add('Worker');
    parts.add(p.employeeName ?? p.employeeId!);
    if (p.department != null && p.department!.isNotEmpty) parts.add('Dept: ${p.department}');
    parts.add('lead to confirm');
  } else if (p.role == 'visitor') {
    parts.add('Visitor');
  } else {
    // Nobody enrolled matches: say so, never show the tracker's internal number as if it were an identity.
    parts.add('Person ID: Unknown');
    parts.add('Dept: Unknown');
  }
  if (p.dwellSec != null) parts.add(formatDwell(p.dwellSec!));
  return ' ${parts.join(' · ')} ';
}

/// The zone chip: what the zone is doing and for how long.
String zoneChipText(ZoneTimerState z) {
  if (z.occupied) {
    return 'Zone occupied ${formatDwell(z.stateSec)} · ${z.people} ${z.people == 1 ? 'person' : 'people'}';
  }
  if (z.seenOccupied) return 'Zone empty ${formatDwell(z.stateSec)}';
  return 'Zone empty · nobody seen in ${formatDwell(z.watchingSec)} of watching';
}

/// Worker overlay snapshot. [people] is empty when the worker looked and saw nobody.
class LiveOverlay {
  final int frameWidth, frameHeight, ageMs;
  final List<Offset> polygon;
  final List<OverlayPerson> people;
  final ZoneTimerState? zoneTimer;
  const LiveOverlay(
      this.frameWidth, this.frameHeight, this.ageMs, this.polygon, this.people,
      {this.zoneTimer});

  static LiveOverlay? parse(dynamic json) {
    if (json is! Map) return null;
    final o = json['overlay'];
    if (o is! Map) return null;
    double d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;
    final poly = <Offset>[
      for (final p in (o['polygon'] as List? ?? const []))
        if (p is List && p.length == 2) Offset(d(p[0]), d(p[1]))
    ];
    final people = <OverlayPerson>[
      for (final b in (o['detections'] as List? ?? const []))
        if (b is Map)
          OverlayPerson(
              d(b['x1']),
              d(b['y1']),
              d(b['x2']),
              d(b['y2']),
              d(b['confidence']),
              (b['track_id'] as num?)?.toInt() ?? -1,
              b['in_zone'] == true,
              employeeId: b['employee_id'] as String?,
              employeeName: b['employee_name'] as String?,
              department: b['department'] as String?,
              identityConfidence:
                  (b['identity_confidence'] as num?)?.toDouble(),
              role: (b['role'] as String?) ?? 'person',
              dwellSec: (b['dwell_sec'] as num?)?.toDouble())
    ];
    return LiveOverlay(
        (o['frame_width'] as num?)?.toInt() ?? 0,
        (o['frame_height'] as num?)?.toInt() ?? 0,
        (o['age_ms'] as num?)?.toInt() ?? 1 << 30,
        poly,
        people,
        zoneTimer: ZoneTimerState.parse(o['zone_timer']));
  }
}

/// Where the video really sits inside a box when it is letter-boxed (object-fit: contain).
Rect containedVideoRect(Size box, int frameW, int frameH) {
  if (frameW <= 0 || frameH <= 0) return Offset.zero & box;
  final scale = (box.width / frameW) < (box.height / frameH)
      ? box.width / frameW
      : box.height / frameH;
  final w = frameW * scale, h = frameH * scale;
  return Rect.fromLTWH((box.width - w) / 2, (box.height - h) / 2, w, h);
}

class DetectionOverlayPainter extends CustomPainter {
  final LiveOverlay overlay;

  /// Size of the video as the player really renders it. Detections are normalised to the whole
  /// source image (the worker may analyse a rescaled copy), so the aspect that matters is the player's.
  final Size? videoSize;
  const DetectionOverlayPainter(this.overlay, {this.videoSize});

  @override
  void paint(Canvas canvas, Size size) {
    final vw = videoSize?.width ?? overlay.frameWidth.toDouble(),
        vh = videoSize?.height ?? overlay.frameHeight.toDouble();
    final r = containedVideoRect(size, vw.round(), vh.round());
    Offset map(double x, double y) =>
        Offset(r.left + x * r.width, r.top + y * r.height);
    if (overlay.polygon.length >= 3) {
      final path = Path()
        ..moveTo(map(overlay.polygon[0].dx, overlay.polygon[0].dy).dx,
            map(overlay.polygon[0].dx, overlay.polygon[0].dy).dy);
      for (final p in overlay.polygon.skip(1)) {
        final m = map(p.dx, p.dy);
        path.lineTo(m.dx, m.dy);
      }
      path.close();
      // Over live video the overlay is always white: the zone is a white outline, a person inside it a thicker white box.
      canvas.drawPath(
          path, Paint()..color = Colors.white.withValues(alpha: 0.08));
      canvas.drawPath(
          path,
          Paint()
            ..color = Colors.white
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }
    for (final p in overlay.people) {
      final color =
          p.inZone ? Colors.white : Colors.white.withValues(alpha: 0.6);
      final a = map(p.x1, p.y1), b = map(p.x2, p.y2);
      final rect = Rect.fromPoints(a, b);
      canvas.drawRect(
          rect,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = p.inZone ? 3 : 1.5);
      final tp = TextPainter(
        text: TextSpan(
            text: overlayLabel(p),
            style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.bold,
                backgroundColor: Color(0xCC000000))),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 220);
      tp.paint(canvas,
          Offset(rect.left, (rect.top - tp.height).clamp(0.0, size.height)));
    }
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter old) =>
      old.overlay != overlay || old.videoSize != videoSize;
}

/// Polls the real worker detections for one camera and draws them over the live video.
/// Shows nothing invented: no boxes when nobody was detected or the data is stale, and a
/// visible status chip says why.
class DetectionOverlay extends StatefulWidget {
  final String siteId, cameraId;
  final Duration interval;

  /// Rendered video size reported by the player; null until the first frame decodes.
  final ValueListenable<Size?>? videoSize;
  const DetectionOverlay(
      {super.key,
      required this.siteId,
      required this.cameraId,
      this.videoSize,
      this.interval = const Duration(milliseconds: 400)});

  @override
  State<DetectionOverlay> createState() => _DetectionOverlayState();
}

class _DetectionOverlayState extends State<DetectionOverlay> {
  static const int staleAfterMs = 4000;
  Timer? _timer;
  LiveOverlay? _overlay;
  String _status = 'AI overlay: connecting';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _poll();
    _timer = Timer.periodic(widget.interval, (_) => _poll());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _poll() async {
    if (_busy || !mounted) return;
    _busy = true;
    try {
      final res = await sl<IApiClient>().get(
          '/api/v1/sites/${widget.siteId}/cameras/${widget.cameraId}/detections');
      final o = LiveOverlay.parse(res);
      final reason = (res is Map ? res['reason'] : null) as String?;
      if (!mounted) return;
      setState(() {
        if (o == null) {
          _overlay = null;
          _status = reason == 'inference_not_running'
              ? 'AI overlay: inference not running'
              : reason == 'no_frame_inferred_yet'
                  ? 'AI overlay: waiting for first analysed frame'
                  : 'AI overlay: worker unavailable';
        } else if (o.ageMs > staleAfterMs) {
          _overlay = null;
          _status = 'AI overlay: no recent analysis';
        } else {
          _overlay = o;
          _status = o.people.isEmpty
              ? 'AI overlay: no person detected'
              : 'AI overlay: ${o.people.length} person(s)';
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _overlay = null;
          _status = 'AI overlay: unavailable';
        });
      }
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(fit: StackFit.expand, children: [
      if (_overlay != null)
        IgnorePointer(
          child: ValueListenableBuilder<Size?>(
            valueListenable: widget.videoSize ?? ValueNotifier<Size?>(null),
            builder: (_, size, __) => CustomPaint(
                painter: DetectionOverlayPainter(_overlay!, videoSize: size)),
          ),
        ),
      if (_overlay?.zoneTimer != null)
        Positioned(
          left: 8,
          top: 8,
          child: Container(
            key: const ValueKey('zone-timer-chip'),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            decoration: BoxDecoration(
                color: AppColors.mediaScrim,
                border: Border.all(color: Colors.white54)),
            child: Text(zoneChipText(_overlay!.zoneTimer!),
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.bold)),
          ),
        ),
      Positioned(
        left: 8,
        bottom: 8,
        child: Container(
          key: const ValueKey('ai-overlay-status'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          color: AppColors.mediaScrim,
          child: Text(_status,
              style: const TextStyle(color: Colors.white, fontSize: 10)),
        ),
      ),
    ]);
  }
}
