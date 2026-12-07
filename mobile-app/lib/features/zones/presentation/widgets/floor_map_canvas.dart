import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../domain/entities/door.dart';
import '../../domain/entities/floor_point.dart';
import '../../domain/entities/zone.dart';
import 'zone_labels.dart';

/// Default canvas height for the floor map, and the extent shown when a
/// site has no geometry yet (a 20 m × 20 m empty plan to start drawing on).
const double kFloorMapCanvasHeight = 420;
const double kEmptyFloorMapExtentM = 20;

/// The affine view of the floor plan inside the canvas: floor metres ->
/// canvas pixels, with the floor y axis pointing up (plan view).
class FloorMapTransform {
  final double scale;
  final double originX;
  final double originY;

  const FloorMapTransform({
    required this.scale,
    required this.originX,
    required this.originY,
  });

  Offset floorToCanvas(FloorPoint p) =>
      Offset(originX + p.x * scale, originY - p.y * scale);

  FloorPoint canvasToFloor(Offset o) =>
      FloorPoint((o.dx - originX) / scale, (originY - o.dy) / scale);
}

class _Bounds {
  final double minX, minY, maxX, maxY;
  const _Bounds(this.minX, this.minY, this.maxX, this.maxY);
  double get width => math.max(maxX - minX, 1);
  double get height => math.max(maxY - minY, 1);
}

_Bounds _boundsOf({
  required List<Zone> zones,
  required List<Door> doors,
  required List<FloorPoint> extraPoints,
}) {
  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  void eat(FloorPoint p) {
    minX = math.min(minX, p.x);
    minY = math.min(minY, p.y);
    maxX = math.max(maxX, p.x);
    maxY = math.max(maxY, p.y);
  }

  for (final z in zones) {
    z.polygon.forEach(eat);
  }
  for (final d in doors) {
    eat(d.outerLine.a);
    eat(d.outerLine.b);
    eat(d.innerLine.a);
    eat(d.innerLine.b);
    eat(d.insidePoint);
  }
  extraPoints.forEach(eat);
  if (minX == double.infinity) {
    return const _Bounds(0, 0, kEmptyFloorMapExtentM, kEmptyFloorMapExtentM);
  }
  final padX = math.max((maxX - minX) * 0.12, 0.75);
  final padY = math.max((maxY - minY) * 0.12, 0.75);
  return _Bounds(minX - padX, minY - padY, maxX + padX, maxY + padY);
}

FloorMapTransform _transformFor(Size size, _Bounds b) {
  final scale = math.min(size.width / b.width, size.height / b.height);
  final drawnW = b.width * scale;
  final drawnH = b.height * scale;
  final left = (size.width - drawnW) / 2;
  final top = (size.height - drawnH) / 2;
  // Canvas position of floor (minX, maxY) is (left, top); y grows downward.
  return FloorMapTransform(
    scale: scale,
    originX: left - b.minX * scale,
    originY: top + b.maxY * scale,
  );
}

FloorPoint _centroid(List<FloorPoint> polygon) {
  var x = 0.0, y = 0.0;
  for (final p in polygon) {
    x += p.x;
    y += p.y;
  }
  return FloorPoint(x / polygon.length, y / polygon.length);
}

/// The shared floor plan of a site: a metre grid with every zone polygon
/// and door tripwire pair drawn in floor coordinates, plus any draft
/// geometry an editor is working on. Taps are reported back in floor
/// metres through [onTapFloor], so editors draw on the plan itself —
/// never on a camera image.
class FloorMapCanvas extends StatelessWidget {
  final List<Zone> zones;
  final List<Door> doors;

  /// Points being drawn: a polygon outline in the zone editor, or numbered
  /// markers when [draftAsMarkers] is set (calibration floor picks).
  final List<FloorPoint> draftPoints;
  final bool draftAsMarkers;
  final FloorLine? draftOuterLine;
  final FloorLine? draftInnerLine;
  final FloorPoint? draftInsidePoint;
  final String? highlightedZoneId;
  final ValueChanged<FloorPoint>? onTapFloor;
  final double height;

  const FloorMapCanvas({
    super.key,
    this.zones = const [],
    this.doors = const [],
    this.draftPoints = const [],
    this.draftAsMarkers = false,
    this.draftOuterLine,
    this.draftInnerLine,
    this.draftInsidePoint,
    this.highlightedZoneId,
    this.onTapFloor,
    this.height = kFloorMapCanvasHeight,
  });

  List<FloorPoint> get _draftGeometryPoints => [
        ...draftPoints,
        if (draftOuterLine != null) ...[draftOuterLine!.a, draftOuterLine!.b],
        if (draftInnerLine != null) ...[draftInnerLine!.a, draftInnerLine!.b],
        if (draftInsidePoint != null) draftInsidePoint!,
      ];

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = Size(constraints.maxWidth, height);
      final bounds = _boundsOf(
          zones: zones, doors: doors, extraPoints: _draftGeometryPoints);
      final transform = _transformFor(size, bounds);
      return SizedBox(
        height: height,
        child: Stack(children: [
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTapUp: onTapFloor == null
                  ? null
                  : (details) =>
                      onTapFloor!(transform.canvasToFloor(details.localPosition)),
              child: CustomPaint(
                size: size,
                painter: _FloorMapPainter(
                  zones: zones,
                  doors: doors,
                  draftPoints: draftPoints,
                  draftAsMarkers: draftAsMarkers,
                  draftOuterLine: draftOuterLine,
                  draftInnerLine: draftInnerLine,
                  draftInsidePoint: draftInsidePoint,
                  highlightedZoneId: highlightedZoneId,
                  transform: transform,
                  bounds: bounds,
                ),
              ),
            ),
          ),
          for (final zone in zones)
            if (zone.polygon.isNotEmpty)
              Positioned(
                left: transform.floorToCanvas(_centroid(zone.polygon)).dx,
                top: transform.floorToCanvas(_centroid(zone.polygon)).dy,
                child: FractionalTranslation(
                  translation: const Offset(-0.5, -0.5),
                  child: _ZoneChip(zone: zone),
                ),
              ),
          for (final door in doors)
            Positioned(
              left: transform.floorToCanvas(door.outerLine.midpoint).dx,
              top: transform.floorToCanvas(door.outerLine.midpoint).dy,
              child: FractionalTranslation(
                translation: const Offset(-0.5, -1.6),
                child: _DoorChip(door: door),
              ),
            ),
        ]),
      );
    });
  }
}

class _ZoneChip extends StatelessWidget {
  final Zone zone;
  const _ZoneChip({required this.zone});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
      decoration: BoxDecoration(
        color: AppColors.pillInactiveBg,
        borderRadius: AppSpacing.roundedFull,
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(zoneTypeIcon(zone.type),
            size: AppSpacing.lg, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          zone.name.isEmpty ? zoneTypeLabel(zone.type) : zone.name,
          style: AppTypography.labelSmall
              .copyWith(color: AppColors.textPrimary),
        ),
      ]),
    );
  }
}

class _DoorChip extends StatelessWidget {
  final Door door;
  const _DoorChip({required this.door});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm, vertical: AppSpacing.xs),
      decoration: BoxDecoration(
        color: AppColors.pillInactiveBg,
        borderRadius: AppSpacing.roundedFull,
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(Icons.sensor_door_outlined,
            size: AppSpacing.lg, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.xs),
        Text(
          door.name.isEmpty ? 'باب' : door.name,
          style: AppTypography.labelSmall
              .copyWith(color: AppColors.textPrimary),
        ),
      ]),
    );
  }
}

class _FloorMapPainter extends CustomPainter {
  final List<Zone> zones;
  final List<Door> doors;
  final List<FloorPoint> draftPoints;
  final bool draftAsMarkers;
  final FloorLine? draftOuterLine;
  final FloorLine? draftInnerLine;
  final FloorPoint? draftInsidePoint;
  final String? highlightedZoneId;
  final FloorMapTransform transform;
  final _Bounds bounds;

  _FloorMapPainter({
    required this.zones,
    required this.doors,
    required this.draftPoints,
    required this.draftAsMarkers,
    required this.draftOuterLine,
    required this.draftInnerLine,
    required this.draftInsidePoint,
    required this.highlightedZoneId,
    required this.transform,
    required this.bounds,
  });

  void _dashed(Canvas canvas, Path path, Paint paint, double dash, double gap) {
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final next = math.min(distance + dash, metric.length);
        canvas.drawPath(metric.extractPath(distance, next), paint);
        distance = next + gap;
      }
    }
  }

  Path _linePath(FloorPoint a, FloorPoint b) => Path()
    ..moveTo(transform.floorToCanvas(a).dx, transform.floorToCanvas(a).dy)
    ..lineTo(transform.floorToCanvas(b).dx, transform.floorToCanvas(b).dy);

  void _drawDoorLines(Canvas canvas, FloorLine outer, FloorLine inner,
      FloorPoint inside, Paint solid, Paint dashed) {
    canvas.drawPath(_linePath(outer.a, outer.b), solid);
    _dashed(canvas, _linePath(inner.a, inner.b), dashed, 6, 4);
    // Direction arrow: approach side -> inside, across both tripwires.
    final from = transform.floorToCanvas(outer.midpoint);
    final to = transform.floorToCanvas(inner.midpoint);
    final arrow = Paint()
      ..color = AppColors.ink
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    canvas.drawLine(from, to, arrow);
    final dir = (to - from);
    final len = dir.distance;
    if (len > 0) {
      final unit = dir / len;
      final normal = Offset(-unit.dy, unit.dx);
      final headBase = to - unit * 7;
      canvas.drawLine(to, headBase + normal * 3.5, arrow);
      canvas.drawLine(to, headBase - normal * 3.5, arrow);
    }
    final ip = transform.floorToCanvas(inside);
    canvas.drawCircle(
        ip,
        4,
        Paint()
          ..color = AppColors.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5);
    canvas.drawCircle(ip, 1.5, Paint()..color = AppColors.ink);
  }

  void _drawVertex(Canvas canvas, FloorPoint p, String? label) {
    final o = transform.floorToCanvas(p);
    canvas.drawCircle(o, 5, Paint()..color = AppColors.panel);
    canvas.drawCircle(
        o,
        5,
        Paint()
          ..color = AppColors.ink
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
    if (label != null) {
      final tp = TextPainter(
        text: TextSpan(
            text: label,
            style: AppTypography.labelSmall
                .copyWith(color: AppColors.textPrimary)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, o + const Offset(7, -7));
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    // Metre grid.
    final gridMinor = Paint()
      ..color = AppColors.borderSubtle
      ..strokeWidth = 1;
    final gridMajor = Paint()
      ..color = AppColors.borderline
      ..strokeWidth = 1;
    for (var gx = bounds.minX.floor(); gx <= bounds.maxX.ceil(); gx++) {
      final x = transform.floorToCanvas(FloorPoint(gx.toDouble(), 0)).dx;
      canvas.drawLine(Offset(x, 0), Offset(x, size.height),
          gx % 5 == 0 ? gridMajor : gridMinor);
    }
    for (var gy = bounds.minY.floor(); gy <= bounds.maxY.ceil(); gy++) {
      final y = transform.floorToCanvas(FloorPoint(0, gy.toDouble())).dy;
      canvas.drawLine(Offset(0, y), Offset(size.width, y),
          gy % 5 == 0 ? gridMajor : gridMinor);
    }

    // Scale bar: one metre, bottom-left, with its label.
    final barY = size.height - AppSpacing.lg;
    final barFrom = Offset(AppSpacing.lg, barY);
    final barTo = Offset(AppSpacing.lg + transform.scale, barY);
    final barPaint = Paint()
      ..color = AppColors.textMuted
      ..strokeWidth = 2;
    canvas.drawLine(barFrom, barTo, barPaint);
    canvas.drawLine(barFrom, barFrom + const Offset(0, -4), barPaint);
    canvas.drawLine(barTo, barTo + const Offset(0, -4), barPaint);
    final barLabel = TextPainter(
      text: TextSpan(
          text: '1 m',
          style: AppTypography.metadata
              .copyWith(color: AppColors.textMuted)),
      textDirection: TextDirection.ltr,
    )..layout();
    barLabel.paint(canvas, barFrom + const Offset(0, -18));

    // Zones.
    for (final zone in zones) {
      if (zone.polygon.length < 2) continue;
      final path = Path();
      for (var i = 0; i < zone.polygon.length; i++) {
        final o = transform.floorToCanvas(zone.polygon[i]);
        if (i == 0) {
          path.moveTo(o.dx, o.dy);
        } else {
          path.lineTo(o.dx, o.dy);
        }
      }
      if (zone.polygon.length >= 3) path.close();
      final highlighted = zone.id == highlightedZoneId;
      canvas.drawPath(
          path,
          Paint()
            ..color =
                AppColors.ink.withValues(alpha: highlighted ? 0.16 : 0.07)
            ..style = PaintingStyle.fill);
      final stroke = Paint()
        ..color = AppColors.ink
        ..style = PaintingStyle.stroke
        ..strokeWidth = highlighted ? 2 : 1.25;
      if (zone.type == ZoneType.smokingForbidden) {
        _dashed(canvas, path, stroke, 7, 4);
      } else {
        canvas.drawPath(path, stroke);
      }
    }

    // Doors (saved).
    final doorSolid = Paint()
      ..color = AppColors.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;
    final doorDashed = Paint()
      ..color = AppColors.ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    for (final door in doors) {
      _drawDoorLines(canvas, door.outerLine, door.innerLine,
          door.insidePoint, doorSolid, doorDashed);
    }

    // Draft door geometry.
    if (draftOuterLine != null && draftInnerLine != null) {
      _drawDoorLines(canvas, draftOuterLine!, draftInnerLine!,
          draftInsidePoint ?? draftInnerLine!.midpoint, doorSolid, doorDashed);
    } else {
      if (draftOuterLine != null) {
        canvas.drawPath(
            _linePath(draftOuterLine!.a, draftOuterLine!.b), doorSolid);
      }
      if (draftInnerLine != null) {
        _dashed(canvas, _linePath(draftInnerLine!.a, draftInnerLine!.b),
            doorDashed, 6, 4);
      }
      if (draftInsidePoint != null) {
        final ip = transform.floorToCanvas(draftInsidePoint!);
        canvas.drawCircle(
            ip,
            4,
            Paint()
              ..color = AppColors.ink
              ..style = PaintingStyle.stroke
              ..strokeWidth = 1.5);
        canvas.drawCircle(ip, 1.5, Paint()..color = AppColors.ink);
      }
    }

    // Draft points: polygon outline or numbered markers.
    if (draftPoints.isNotEmpty && !draftAsMarkers && draftPoints.length > 1) {
      final draftPath = Path();
      for (var i = 0; i < draftPoints.length; i++) {
        final o = transform.floorToCanvas(draftPoints[i]);
        if (i == 0) {
          draftPath.moveTo(o.dx, o.dy);
        } else {
          draftPath.lineTo(o.dx, o.dy);
        }
      }
      canvas.drawPath(
          draftPath,
          Paint()
            ..color = AppColors.ink
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5);
    }
    for (var i = 0; i < draftPoints.length; i++) {
      _drawVertex(canvas, draftPoints[i], '${i + 1}');
    }
  }

  @override
  bool shouldRepaint(covariant _FloorMapPainter old) =>
      old.zones != zones ||
      old.doors != doors ||
      old.draftPoints != draftPoints ||
      old.draftAsMarkers != draftAsMarkers ||
      old.draftOuterLine != draftOuterLine ||
      old.draftInnerLine != draftInnerLine ||
      old.draftInsidePoint != draftInsidePoint ||
      old.highlightedZoneId != highlightedZoneId ||
      old.bounds.minX != bounds.minX ||
      old.bounds.maxX != bounds.maxX ||
      old.bounds.minY != bounds.minY ||
      old.bounds.maxY != bounds.maxY;
}
