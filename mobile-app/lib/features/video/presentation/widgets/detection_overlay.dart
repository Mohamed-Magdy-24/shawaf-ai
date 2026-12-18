import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../domain/entities/live_overlay.dart';
import '../../domain/repositories/video_repository.dart';

/// The overlay snapshot types live with the video feature's entities
/// now; they are re-exported so the existing readers of this file (the
/// zone editor, the overlay tests) keep resolving them from here.
export '../../domain/entities/live_overlay.dart';

/// mm:ss, or h:mm:ss from one hour.
String formatDwell(double seconds) {
  final s = seconds.isNaN || seconds < 0 ? 0 : seconds.floor();
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  return h > 0 ? '$h:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// The only text drawn on live video, above each person: "ID: Unknown" until the face match gives an
/// enrolled employee ID. Names, departments, zones and timers stay in violations, incidents and exports.
String overlayLabel(OverlayPerson p) {
  final id = p.employeeId;
  return 'ID: ${id != null && id.isNotEmpty ? id : 'Unknown'}';
}

/// The zone chip: what the zone is doing and for how long.
String zoneChipText(ZoneTimerState z) {
  if (z.occupied) {
    return 'Zone occupied ${formatDwell(z.stateSec)} · ${z.people} ${z.people == 1 ? 'person' : 'people'}';
  }
  if (z.seenOccupied) return 'Zone empty ${formatDwell(z.stateSec)}';
  return 'Zone empty · nobody seen in ${formatDwell(z.watchingSec)} of watching';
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
          path, Paint()..color = AppColors.mediaForeground.withValues(alpha: 0.08));
      canvas.drawPath(
          path,
          Paint()
            ..color = AppColors.mediaForeground
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2);
    }
    for (final p in overlay.people) {
      final color = p.violating
          ? AppColors.violationMark
          : p.inZone
              ? AppColors.mediaForeground
              : AppColors.mediaForeground.withValues(alpha: 0.6);
      final a = map(p.x1, p.y1), b = map(p.x2, p.y2);
      final rect = Rect.fromPoints(a, b);
      canvas.drawRect(
          rect,
          Paint()
            ..color = color
            ..style = PaintingStyle.stroke
            ..strokeWidth = p.inZone || p.violating ? 3 : 1.5);
      final tp = TextPainter(
        text: TextSpan(
            text: overlayLabel(p),
            style: p.violating
                ? AppTypography.overlayTag.copyWith(color: AppColors.mediaForeground)
                : AppTypography.overlayTag),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: math.max(r.width * 0.5, 40));
      const padX = 4.0, padY = 2.0;
      final tagW = tp.width + padX * 2, tagH = tp.height + padY * 2;
      // Sits on the top edge of the box; kept inside the video when the person is at the top or side.
      final left = rect.left.clamp(r.left, math.max(r.left, r.right - tagW)).toDouble();
      final top =
          (rect.top - tagH).clamp(r.top, math.max(r.top, r.bottom - tagH)).toDouble();
      canvas.drawRect(Rect.fromLTWH(left, top, tagW, tagH),
          Paint()..color = p.violating ? AppColors.violationMark : AppColors.mediaScrim);
      tp.paint(canvas, Offset(left + padX, top + padY));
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
      final result = await sl<IVideoRepository>().getDetections(widget.siteId, widget.cameraId);
      final o = result.overlay;
      final reason = result.reason;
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
      // Nothing but the ID tags while analysis works. A status line appears only when it does not.
      if (_overlay == null)
        Positioned(
          left: 8,
          bottom: 8,
          child: Container(
            key: const ValueKey('ai-overlay-status'),
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            color: AppColors.mediaScrim,
            child: Text(_status,
                style: AppTypography.overlayTag),
          ),
        ),
    ]);
  }
}
