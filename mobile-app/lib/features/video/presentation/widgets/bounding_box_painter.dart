import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../models/models.dart';

class BoundingBoxPainter extends CustomPainter {
  final List<BoundingBox> bboxes;
  final bool showLabels;
  final bool showConfidence;

  const BoundingBoxPainter({
    required this.bboxes,
    this.showLabels = true,
    this.showConfidence = true,
  });

  Color _resolveBoxColor(String label) {
    final lower = label.toLowerCase();
    if (lower.contains('fire') || lower.contains('smoke') || lower.contains('restricted') || lower.contains('danger')) {
      return AppColors.mediaForeground;
    } else if (lower.contains('no_helmet') ||
        lower.contains('no_vest') ||
        lower.contains('fall') ||
        lower.contains('worker_down')) {
      return AppColors.mediaForeground.withValues(alpha: 0.75);
    } else {
      return AppColors.mediaForeground.withValues(alpha: 0.55);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (bboxes.isEmpty) return;

    for (final box in bboxes) {
      final color = _resolveBoxColor(box.label);

      final left = (box.x1 * size.width).clamp(0.0, size.width);
      final top = (box.y1 * size.height).clamp(0.0, size.height);
      final right = (box.x2 * size.width).clamp(0.0, size.width);
      final bottom = (box.y2 * size.height).clamp(0.0, size.height);
      final rect = Rect.fromLTRB(left, top, right, bottom);

      // Draw bounding box outline
      final boxPaint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.0;
      canvas.drawRect(rect, boxPaint);

      // Corner accent brackets for industrial HUD look
      final bracketPaint = Paint()
        ..color = AppColors.mediaForeground
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.5;

      const bracketLen = 10.0;
      // Top-Left
      canvas.drawLine(Offset(left, top), Offset(left + bracketLen, top), bracketPaint);
      canvas.drawLine(Offset(left, top), Offset(left, top + bracketLen), bracketPaint);
      // Top-Right
      canvas.drawLine(Offset(right, top), Offset(right - bracketLen, top), bracketPaint);
      canvas.drawLine(Offset(right, top), Offset(right, top + bracketLen), bracketPaint);
      // Bottom-Left
      canvas.drawLine(Offset(left, bottom), Offset(left + bracketLen, bottom), bracketPaint);
      canvas.drawLine(Offset(left, bottom), Offset(left, bottom - bracketLen), bracketPaint);
      // Bottom-Right
      canvas.drawLine(Offset(right, bottom), Offset(right - bracketLen, bottom), bracketPaint);
      canvas.drawLine(Offset(right, bottom), Offset(right, bottom - bracketLen), bracketPaint);

      // Label & Confidence Tag
      if (showLabels) {
        final trackStr = box.trackId != null ? ' #${box.trackId}' : '';
        final confStr = showConfidence ? ' ${(box.confidence * 100).toStringAsFixed(0)}%' : '';
        final labelText = '${box.label.toUpperCase()}$trackStr$confStr';

        final textSpan = TextSpan(
          text: labelText,
          style: const TextStyle(
            color: AppColors.mediaForeground,
            fontSize: 9.0,
            fontWeight: FontWeight.bold,
            fontFamily: AppTypography.fontFamily,
          ),
        );

        final textPainter = TextPainter(
          text: textSpan,
          textDirection: TextDirection.ltr,
        )..layout();

        final labelBgRect = Rect.fromLTWH(
          left,
          (top - 16.0).clamp(0.0, size.height),
          textPainter.width + 6.0,
          14.0,
        );

        final labelBgPaint = Paint()..color = color.withValues(alpha: 0.85);
        canvas.drawRect(labelBgRect, labelBgPaint);

        textPainter.paint(
          canvas,
          Offset(left + 3.0, (top - 15.0).clamp(0.0, size.height)),
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant BoundingBoxPainter oldDelegate) {
    return oldDelegate.bboxes != bboxes;
  }
}
