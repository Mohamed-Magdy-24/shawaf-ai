import 'dart:math' as math;
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

/// Circular progress with the value in the middle. [value] is 0..1; null draws an empty ring.
class ProgressRing extends StatelessWidget {
  final double? value;
  final String centerText;
  final double size;
  final Color? color;
  final Color? trackColor;
  final double stroke;
  const ProgressRing({super.key, required this.value, required this.centerText, this.size = 64, this.color, this.trackColor, this.stroke = 5});

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: (value ?? 0).clamp(0.0, 1.0)),
      duration: AppMotion.countUp,
      curve: AppMotion.emphasized,
      builder: (context, v, _) => SizedBox(
        width: size,
        height: size,
        child: CustomPaint(
          painter: _RingPainter(v, color ?? AppColors.ink, trackColor ?? AppColors.borderline, stroke),
          child: Center(child: Text(centerText, style: AppTypography.titleMedium.copyWith(fontSize: size * 0.28, color: color ?? AppColors.ink))),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  final double v;
  final Color color;
  final Color track;
  final double stroke;
  _RingPainter(this.v, this.color, this.track, this.stroke);

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(stroke / 2, stroke / 2, size.width - stroke, size.height - stroke);
    final base = Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..color = track;
    canvas.drawArc(rect, 0, math.pi * 2, false, base);
    if (v > 0) {
      final p = Paint()..style = PaintingStyle.stroke..strokeWidth = stroke..strokeCap = StrokeCap.round..color = color;
      canvas.drawArc(rect, -math.pi / 2, math.pi * 2 * v, false, p);
    }
  }

  @override
  bool shouldRepaint(_RingPainter o) => o.v != v || o.color != color || o.track != track;
}
