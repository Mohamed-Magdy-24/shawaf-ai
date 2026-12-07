import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../domain/entities/floor_point.dart';

/// One editable floor point (metres): two numeric fields kept in sync with
/// the value, used by the zone, door and calibration editors so a point can
/// be tapped on the map and then fine-tuned by hand.
class FloorPointRow extends StatefulWidget {
  final FloorPoint point;
  final ValueChanged<FloorPoint> onChanged;
  final VoidCallback? onRemove;
  final String? label;

  const FloorPointRow({
    super.key,
    required this.point,
    required this.onChanged,
    this.onRemove,
    this.label,
  });

  @override
  State<FloorPointRow> createState() => _FloorPointRowState();
}

class _FloorPointRowState extends State<FloorPointRow> {
  late final TextEditingController _x;
  late final TextEditingController _y;

  @override
  void initState() {
    super.initState();
    _x = TextEditingController(text: _fmt(widget.point.x));
    _y = TextEditingController(text: _fmt(widget.point.y));
  }

  @override
  void didUpdateWidget(FloorPointRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A tap on the map changed the point under this row: follow it, unless
    // the operator is typing in that very field right now.
    if (oldWidget.point != widget.point) {
      if (double.tryParse(_x.text) != widget.point.x) {
        _x.text = _fmt(widget.point.x);
      }
      if (double.tryParse(_y.text) != widget.point.y) {
        _y.text = _fmt(widget.point.y);
      }
    }
  }

  @override
  void dispose() {
    _x.dispose();
    _y.dispose();
    super.dispose();
  }

  static String _fmt(double v) =>
      v.toStringAsFixed(2).replaceFirst(RegExp(r'\.?0+$'), '');

  void _emit() {
    final x = double.tryParse(_x.text);
    final y = double.tryParse(_y.text);
    if (x != null && y != null) widget.onChanged(FloorPoint(x, y));
  }

  @override
  Widget build(BuildContext context) {
    return Row(children: [
      if (widget.label != null) ...[
        SizedBox(
          width: 88,
          child: Text(widget.label!,
              style: AppTypography.bodySmall
                  .copyWith(color: AppColors.textSecondary)),
        ),
      ],
      Expanded(
        child: TextField(
          controller: _x,
          keyboardType: const TextInputType.numberWithOptions(
              decimal: true, signed: true),
          decoration: const InputDecoration(labelText: 'س (م)', isDense: true),
          onChanged: (_) => _emit(),
        ),
      ),
      const SizedBox(width: AppSpacing.sm),
      Expanded(
        child: TextField(
          controller: _y,
          keyboardType: const TextInputType.numberWithOptions(
              decimal: true, signed: true),
          decoration: const InputDecoration(labelText: 'ص (م)', isDense: true),
          onChanged: (_) => _emit(),
        ),
      ),
      if (widget.onRemove != null)
        IconButton(
          tooltip: 'حذف النقطة',
          onPressed: widget.onRemove,
          icon: const Icon(Icons.remove_circle_outline),
        ),
    ]);
  }
}
