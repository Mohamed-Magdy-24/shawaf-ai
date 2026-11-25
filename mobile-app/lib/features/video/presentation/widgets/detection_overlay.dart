import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_colors.dart';

/// One person the AI worker really detected in the latest inferred frame (0..1 coordinates).
class OverlayPerson {
  final double x1, y1, x2, y2, confidence;
  final int trackId;
  final bool inZone;
  /// Face-match lead, present only while the admin has face matching on.
  final String? employeeId, employeeName;
  final double? identityConfidence;
  const OverlayPerson(this.x1, this.y1, this.x2, this.y2, this.confidence, this.trackId, this.inZone, {this.employeeId, this.employeeName, this.identityConfidence});
}

/// Worker overlay snapshot. [people] is empty when the worker looked and saw nobody.
class LiveOverlay {
  final int frameWidth, frameHeight, ageMs;
  final List<Offset> polygon;
  final List<OverlayPerson> people;
  const LiveOverlay(this.frameWidth, this.frameHeight, this.ageMs, this.polygon, this.people);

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
          OverlayPerson(d(b['x1']), d(b['y1']), d(b['x2']), d(b['y2']), d(b['confidence']),
              (b['track_id'] as num?)?.toInt() ?? -1, b['in_zone'] == true,
              employeeId: b['employee_id'] as String?, employeeName: b['employee_name'] as String?, identityConfidence: (b['identity_confidence'] as num?)?.toDouble())
    ];
    return LiveOverlay((o['frame_width'] as num?)?.toInt() ?? 0, (o['frame_height'] as num?)?.toInt() ?? 0,
        (o['age_ms'] as num?)?.toInt() ?? 1 << 30, poly, people);
  }
}

/// Where the video really sits inside a box when it is letter-boxed (object-fit: contain).
Rect containedVideoRect(Size box, int frameW, int frameH) {
  if (frameW <= 0 || frameH <= 0) return Offset.zero & box;
  final scale = (box.width / frameW) < (box.height / frameH) ? box.width / frameW : box.height / frameH;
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
    final vw = videoSize?.width ?? overlay.frameWidth.toDouble(), vh = videoSize?.height ?? overlay.frameHeight.toDouble();
    final r = containedVideoRect(size, vw.round(), vh.round());
    Offset map(double x, double y) => Offset(r.left + x * r.width, r.top + y * r.height);
    if (overlay.polygon.length >= 3) {
      final path = Path()..moveTo(map(overlay.polygon[0].dx, overlay.polygon[0].dy).dx, map(overlay.polygon[0].dx, overlay.polygon[0].dy).dy);
      for (final p in overlay.polygon.skip(1)) {
        final m = map(p.dx, p.dy);
        path.lineTo(m.dx, m.dy);
      }
      path.close();
      // Over live video the overlay is always white: the zone is a white outline, a person inside it a thicker white box.
      canvas.drawPath(path, Paint()..color = Colors.white.withValues(alpha: 0.08));
      canvas.drawPath(path, Paint()..color = Colors.white..style = PaintingStyle.stroke..strokeWidth = 2);
    }
    for (final p in overlay.people) {
      final color = p.inZone ? Colors.white : Colors.white.withValues(alpha: 0.6);
      final a = map(p.x1, p.y1), b = map(p.x2, p.y2);
      final rect = Rect.fromPoints(a, b);
      canvas.drawRect(rect, Paint()..color = color..style = PaintingStyle.stroke..strokeWidth = p.inZone ? 3 : 1.5);
      final tp = TextPainter(
        text: TextSpan(
            text: p.employeeId != null
                ? ' ${p.employeeName ?? p.employeeId} · ${((p.identityConfidence ?? 0) * 100).round()}% · lead to confirm${p.inZone ? ' · IN ZONE' : ''} '
                : ' ID ${p.trackId} · ${(p.confidence * 100).round()}%${p.inZone ? ' · IN ZONE' : ''} ',
            style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.bold, backgroundColor: Color(0xCC000000))),
        textDirection: TextDirection.ltr,
      )..layout(maxWidth: 220);
      tp.paint(canvas, Offset(rect.left, (rect.top - tp.height).clamp(0.0, size.height)));
    }
  }

  @override
  bool shouldRepaint(covariant DetectionOverlayPainter old) => old.overlay != overlay || old.videoSize != videoSize;
}

/// Polls the real worker detections for one camera and draws them over the live video.
/// Shows nothing invented: no boxes when nobody was detected or the data is stale, and a
/// visible status chip says why.
class DetectionOverlay extends StatefulWidget {
  final String siteId, cameraId;
  final Duration interval;
  /// Rendered video size reported by the player; null until the first frame decodes.
  final ValueListenable<Size?>? videoSize;
  const DetectionOverlay({super.key, required this.siteId, required this.cameraId, this.videoSize, this.interval = const Duration(milliseconds: 400)});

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
      final res = await sl<IApiClient>().get('/api/v1/sites/${widget.siteId}/cameras/${widget.cameraId}/detections');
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
          _status = o.people.isEmpty ? 'AI overlay: no person detected' : 'AI overlay: ${o.people.length} person(s)';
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
            builder: (_, size, __) => CustomPaint(painter: DetectionOverlayPainter(_overlay!, videoSize: size)),
          ),
        ),
      Positioned(
        left: 8,
        bottom: 8,
        child: Container(
          key: const ValueKey('ai-overlay-status'),
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
          color: AppColors.mediaScrim,
          child: Text(_status, style: const TextStyle(color: Colors.white, fontSize: 10)),
        ),
      ),
    ]);
  }
}
