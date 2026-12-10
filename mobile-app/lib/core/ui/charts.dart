import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import '../theme/app_theme.dart';

String _defaultFmt(double v) => v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(1);

/// Smooth line + area chart with hover read-out. Empty data draws nothing.
class LineAreaChart extends StatefulWidget {
  final List<double> values;
  final List<String> labels;
  final String Function(double)? format;
  final double height;
  const LineAreaChart({super.key, required this.values, required this.labels, this.format, this.height = 260});
  @override
  State<LineAreaChart> createState() => _LineAreaChartState();
}

class _LineAreaChartState extends State<LineAreaChart> with SingleTickerProviderStateMixin {
  // Created in initState, not lazily on first build: a chart inside a lazy
  // sliver can be mounted and unmounted before its LayoutBuilder ever runs,
  // and a lazy field would then first initialize inside dispose(), where
  // createTicker's TickerMode ancestor lookup is unsafe.
  late final AnimationController _c;
  int? _hover;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: AppMotion.countUp)..forward();
  }

  @override
  void didUpdateWidget(LineAreaChart old) {
    super.didUpdateWidget(old);
    // Parents mint a fresh list on every rebuild (e.g. a poll refresh), so an
    // identity check would replay the entrance animation on unchanged data.
    if (!listEquals(old.values, widget.values)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: LayoutBuilder(builder: (context, box) {
        return MouseRegion(
          onHover: (e) {
            if (widget.values.isEmpty) return;
            final plotW = box.maxWidth - _ChartGeom.left;
            final i = ((e.localPosition.dx - _ChartGeom.left) / plotW * (widget.values.length - 1)).round().clamp(0, widget.values.length - 1);
            if (i != _hover) setState(() => _hover = i);
          },
          onExit: (_) => setState(() => _hover = null),
          child: AnimatedBuilder(
            animation: _c,
            builder: (context, _) => CustomPaint(
              size: Size(box.maxWidth, widget.height),
              painter: _LinePainter(widget.values, widget.labels, widget.format ?? _defaultFmt, Curves.easeOutCubic.transform(_c.value), _hover),
            ),
          ),
        );
      }),
    );
  }
}

class _ChartGeom {
  static const double left = 56, bottom = 28, top = 12, right = 8;
}

/// Axis top for [m]. Whole-number data gets whole-number ticks (four equal
/// steps), so a count chart never shows 1.3 or 3.8.
double _niceMax(double m, {bool whole = false}) {
  if (m <= 0) return whole ? 4 : 1;
  if (whole) {
    final raw = (m / 4).ceilToDouble();
    final p = math.pow(10, (math.log(raw) / math.ln10).floor()).toDouble();
    final n = raw / p;
    final step = (n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10) * p;
    return step * 4;
  }
  final p = math.pow(10, (math.log(m) / math.ln10).floor()).toDouble();
  final n = m / p;
  final nice = n <= 1 ? 1 : n <= 2 ? 2 : n <= 5 ? 5 : 10;
  return nice * p;
}

void _paintAxes(Canvas canvas, Size size, double max, String Function(double) fmt, List<String> labels, double Function(int) xOf) {
  final grid = Paint()..color = AppColors.borderline.withValues(alpha: 0.7)..strokeWidth = 1;
  final plotH = size.height - _ChartGeom.top - _ChartGeom.bottom;
  for (var i = 0; i <= 4; i++) {
    final y = _ChartGeom.top + plotH * (1 - i / 4);
    canvas.drawLine(Offset(_ChartGeom.left, y), Offset(size.width - _ChartGeom.right, y), grid);
    final tp = TextPainter(text: TextSpan(text: fmt(max * i / 4), style: AppTypography.labelSmall.copyWith(fontSize: 10.5, color: AppColors.textMuted)), textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, Offset(_ChartGeom.left - 8 - tp.width, y - tp.height / 2));
  }
  if (labels.isEmpty) return;
  final step = math.max(1, (labels.length / 6).ceil());
  for (var i = 0; i < labels.length; i += step) {
    final tp = TextPainter(text: TextSpan(text: labels[i], style: AppTypography.labelSmall.copyWith(fontSize: 10.5, color: AppColors.textMuted)), textDirection: TextDirection.ltr)..layout();
    tp.paint(canvas, Offset(xOf(i) - tp.width / 2, size.height - _ChartGeom.bottom + 8));
  }
}

void _paintTooltip(Canvas canvas, Size size, Offset anchor, String text) {
  final tp = TextPainter(text: TextSpan(text: text, style: AppTypography.labelLarge.copyWith(fontSize: 12, color: AppColors.onInk)), textDirection: TextDirection.ltr)..layout();
  final r = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(anchor.dx.clamp(tp.width / 2 + 18, size.width - tp.width / 2 - 18), anchor.dy - 26), width: tp.width + 22, height: tp.height + 14), const Radius.circular(10));
  canvas.drawRRect(r, Paint()..color = AppColors.fixedInk);
  tp.paint(canvas, Offset(r.center.dx - tp.width / 2, r.center.dy - tp.height / 2));
}

class _LinePainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final String Function(double) fmt;
  final double t;
  final int? hover;
  _LinePainter(this.values, this.labels, this.fmt, this.t, this.hover);

  @override
  void paint(Canvas canvas, Size size) {
    final max = _niceMax(values.isEmpty ? 0 : values.reduce(math.max), whole: values.every((v) => v == v.roundToDouble()));
    final plotW = size.width - _ChartGeom.left - _ChartGeom.right;
    final plotH = size.height - _ChartGeom.top - _ChartGeom.bottom;
    double xOf(int i) => _ChartGeom.left + (values.length <= 1 ? plotW / 2 : plotW * i / (values.length - 1));
    double yOf(double v) => _ChartGeom.top + plotH * (1 - (v / max) * t);
    _paintAxes(canvas, size, max, fmt, labels, xOf);
    if (values.isEmpty) return;
    final path = Path()..moveTo(xOf(0), yOf(values[0]));
    for (var i = 1; i < values.length; i++) {
      final cx = (xOf(i - 1) + xOf(i)) / 2;
      path.cubicTo(cx, yOf(values[i - 1]), cx, yOf(values[i]), xOf(i), yOf(values[i]));
    }
    final area = Path.from(path)..lineTo(xOf(values.length - 1), _ChartGeom.top + plotH)..lineTo(xOf(0), _ChartGeom.top + plotH)..close();
    canvas.drawPath(area, Paint()..shader = LinearGradient(begin: Alignment.topCenter, end: Alignment.bottomCenter, colors: [AppColors.ink.withValues(alpha: 0.09), AppColors.ink.withValues(alpha: 0.05)]).createShader(Rect.fromLTWH(0, _ChartGeom.top, size.width, plotH)));
    canvas.drawPath(path, Paint()..style = PaintingStyle.stroke..strokeWidth = 2.2..strokeCap = StrokeCap.round..color = AppColors.ink);
    if (hover != null && hover! < values.length) {
      final h = hover!;
      canvas.drawLine(Offset(xOf(h), _ChartGeom.top), Offset(xOf(h), _ChartGeom.top + plotH), Paint()..color = AppColors.ink.withValues(alpha: 0.25)..strokeWidth = 1);
      final c = Offset(xOf(h), yOf(values[h]));
      canvas.drawCircle(c, 6, Paint()..color = AppColors.panel);
      canvas.drawCircle(c, 4, Paint()..color = AppColors.ink);
      _paintTooltip(canvas, size, c, fmt(values[h]));
    }
  }

  @override
  bool shouldRepaint(_LinePainter o) => o.t != t || o.hover != hover || o.values != values || o.labels != labels;
}

/// Bar chart; the last bar is emphasised. Hover shows the exact value.
class BarChartWidget extends StatefulWidget {
  final List<double> values;
  final List<String> labels;
  final String Function(double)? format;
  final double height;
  /// Called with the bar index when a bar is clicked. Bars are then shown as clickable.
  final ValueChanged<int>? onTap;
  /// Bars drawn solid (for example the peak days). When null the last bar is solid.
  final Set<int>? highlight;
  const BarChartWidget({super.key, required this.values, required this.labels, this.format, this.height = 260, this.onTap, this.highlight});
  @override
  State<BarChartWidget> createState() => _BarChartWidgetState();
}

class _BarChartWidgetState extends State<BarChartWidget> with SingleTickerProviderStateMixin {
  // See _LineAreaChartState: initState creation, never lazy-in-dispose.
  late final AnimationController _c;
  int? _hover;

  @override
  void initState() {
    super.initState();
    _c = AnimationController(vsync: this, duration: AppMotion.countUp)..forward();
  }

  @override
  void didUpdateWidget(BarChartWidget old) {
    super.didUpdateWidget(old);
    // See LineAreaChart: compare values, not list identity.
    if (!listEquals(old.values, widget.values)) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: widget.height,
      child: LayoutBuilder(builder: (context, box) {
        int? indexAt(double dx) {
          if (widget.values.isEmpty) return null;
          final plotW = box.maxWidth - _ChartGeom.left - _ChartGeom.right;
          final i = ((dx - _ChartGeom.left) / plotW * widget.values.length).floor();
          return i < 0 || i >= widget.values.length ? null : i;
        }
        return MouseRegion(
          cursor: widget.onTap != null && _hover != null ? SystemMouseCursors.click : MouseCursor.defer,
          onHover: (e) {
            final n = indexAt(e.localPosition.dx);
            if (n != _hover) setState(() => _hover = n);
          },
          onExit: (_) => setState(() => _hover = null),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: widget.onTap == null ? null : (d) {
              final i = indexAt(d.localPosition.dx);
              if (i != null) widget.onTap!(i);
            },
            child: Stack(children: [
              AnimatedBuilder(
                animation: _c,
                builder: (context, _) => CustomPaint(
                  size: Size(box.maxWidth, widget.height),
                  painter: _BarPainter(widget.values, widget.labels, widget.format ?? _defaultFmt, Curves.easeOutCubic.transform(_c.value), _hover, widget.highlight),
                ),
              ),
              // One accessible button per bar, so keyboard and screen-reader users reach each one.
              if (widget.onTap != null)
                Positioned(
                  left: _ChartGeom.left,
                  right: _ChartGeom.right,
                  top: _ChartGeom.top,
                  bottom: _ChartGeom.bottom,
                  child: Row(children: [
                    for (var i = 0; i < widget.values.length; i++)
                      Expanded(child: Semantics(button: true, label: '${widget.labels[i]}: ${(widget.format ?? _defaultFmt)(widget.values[i])}', onTap: () => widget.onTap!(i), child: const SizedBox.expand())),
                  ]),
                ),
            ]),
          ),
        );
      }),
    );
  }
}

class _BarPainter extends CustomPainter {
  final List<double> values;
  final List<String> labels;
  final String Function(double) fmt;
  final double t;
  final int? hover;
  final Set<int>? highlight;
  _BarPainter(this.values, this.labels, this.fmt, this.t, this.hover, [this.highlight]);

  @override
  void paint(Canvas canvas, Size size) {
    final max = _niceMax(values.isEmpty ? 0 : values.reduce(math.max), whole: values.every((v) => v == v.roundToDouble()));
    final plotW = size.width - _ChartGeom.left - _ChartGeom.right;
    final plotH = size.height - _ChartGeom.top - _ChartGeom.bottom;
    final slot = values.isEmpty ? plotW : plotW / values.length;
    double xCenter(int i) => _ChartGeom.left + slot * (i + 0.5);
    _paintAxes(canvas, size, max, fmt, labels, xCenter);
    for (var i = 0; i < values.length; i++) {
      final h = plotH * (values[i] / max) * t;
      final w = math.min(26.0, slot * 0.62);
      final r = RRect.fromRectAndCorners(Rect.fromLTWH(xCenter(i) - w / 2, _ChartGeom.top + plotH - h, w, h), topLeft: const Radius.circular(6), topRight: const Radius.circular(6));
      final solid = highlight != null ? highlight!.contains(i) : i == values.length - 1;
      canvas.drawRRect(r, Paint()..color = (hover == i || (hover == null && solid)) ? AppColors.ink : AppColors.ink.withValues(alpha: 0.38));
    }
    if (hover != null && hover! < values.length) {
      final h = hover!;
      _paintTooltip(canvas, size, Offset(xCenter(h), _ChartGeom.top + plotH - plotH * (values[h] / max) * t), fmt(values[h]));
    }
  }

  @override
  bool shouldRepaint(_BarPainter o) => o.t != t || o.hover != hover || o.values != values || o.highlight != highlight;
}
