import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../domain/entities/zone.dart';
import 'zone_labels.dart';

/// Form defaults for a freshly added schedule window (08:00–17:00).
const int kDefaultWindowStartMin = 8 * 60;
const int kDefaultWindowEndMin = 17 * 60;

/// Editor for a zone's active windows. An empty list means the zone is
/// always active; each window picks its days (or every day) and a start/end
/// wall-clock time, and a window whose end is not after its start wraps
/// past midnight — the same semantics as `zones.py` `ScheduleWindow`.
class ScheduleEditor extends StatelessWidget {
  final List<ScheduleWindow> windows;
  final ValueChanged<List<ScheduleWindow>> onChanged;

  const ScheduleEditor({
    super.key,
    required this.windows,
    required this.onChanged,
  });

  void _replace(int index, ScheduleWindow window) {
    final next = [...windows];
    next[index] = window;
    onChanged(next);
  }

  void _remove(int index) {
    final next = [...windows]..removeAt(index);
    onChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('جدول التفعيل', style: AppTypography.titleSmall),
      const SizedBox(height: AppSpacing.xs),
      Text(
        windows.isEmpty
            ? 'لا توجد نوافذ زمنية — المنطقة نشطة دائمًا.'
            : 'المنطقة نشطة داخل هذه النوافذ فقط.',
        style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
      ),
      const SizedBox(height: AppSpacing.sm),
      for (var i = 0; i < windows.length; i++) ...[
        _ScheduleWindowRow(
          key: ValueKey('schedule-window-$i'),
          window: windows[i],
          onChanged: (w) => _replace(i, w),
          onRemove: () => _remove(i),
        ),
        const SizedBox(height: AppSpacing.sm),
      ],
      OutlinedButton.icon(
        onPressed: () => onChanged([
          ...windows,
          const ScheduleWindow(
              startMin: kDefaultWindowStartMin, endMin: kDefaultWindowEndMin),
        ]),
        icon: const Icon(Icons.add),
        label: const Text('إضافة نافذة زمنية'),
      ),
    ]);
  }
}

class _ScheduleWindowRow extends StatefulWidget {
  final ScheduleWindow window;
  final ValueChanged<ScheduleWindow> onChanged;
  final VoidCallback onRemove;

  const _ScheduleWindowRow({
    super.key,
    required this.window,
    required this.onChanged,
    required this.onRemove,
  });

  @override
  State<_ScheduleWindowRow> createState() => _ScheduleWindowRowState();
}

class _ScheduleWindowRowState extends State<_ScheduleWindowRow> {
  late final TextEditingController _start;
  late final TextEditingController _end;

  @override
  void initState() {
    super.initState();
    _start =
        TextEditingController(text: formatMinutesOfDay(widget.window.startMin));
    _end = TextEditingController(text: formatMinutesOfDay(widget.window.endMin));
  }

  @override
  void dispose() {
    _start.dispose();
    _end.dispose();
    super.dispose();
  }

  void _emitTime() {
    final start = parseMinutesOfDay(_start.text);
    final end = parseMinutesOfDay(_end.text);
    if (start != null && end != null) {
      widget.onChanged(
          widget.window.copyWith(startMin: start, endMin: end));
    }
  }

  @override
  Widget build(BuildContext context) {
    final window = widget.window;
    final everyDay = window.days == null;
    return Container(
      padding: AppSpacing.p12,
      decoration: BoxDecoration(
        color: AppColors.elevated,
        borderRadius: AppSpacing.roundedMd,
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text('نافذة زمنية', style: AppTypography.titleSmall),
          ),
          IconButton(
            tooltip: 'حذف النافذة',
            onPressed: widget.onRemove,
            icon: const Icon(Icons.delete_outline),
          ),
        ]),
        Row(children: [
          Text('كل الأيام', style: AppTypography.bodyMedium),
          const SizedBox(width: AppSpacing.sm),
          Switch(
            value: everyDay,
            onChanged: (v) => widget.onChanged(
                v ? window.copyWith(everyDay: true) : window.copyWith(days: {})),
          ),
        ]),
        if (!everyDay)
          Wrap(spacing: AppSpacing.xs, runSpacing: AppSpacing.xs, children: [
            for (var d = 0; d < 7; d++)
              FilterChip(
                label: Text(kWeekdayShortLabels[d]),
                selected: window.days!.contains(d),
                onSelected: (selected) {
                  final days = {...window.days!};
                  if (selected) {
                    days.add(d);
                  } else {
                    days.remove(d);
                  }
                  widget.onChanged(window.copyWith(days: days));
                },
              ),
          ]),
        const SizedBox(height: AppSpacing.sm),
        Row(children: [
          Expanded(
            child: TextField(
              controller: _start,
              keyboardType: TextInputType.datetime,
              decoration:
                  const InputDecoration(labelText: 'من (HH:MM)', isDense: true),
              onChanged: (_) => _emitTime(),
            ),
          ),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: TextField(
              controller: _end,
              keyboardType: TextInputType.datetime,
              decoration:
                  const InputDecoration(labelText: 'إلى (HH:MM)', isDense: true),
              onChanged: (_) => _emitTime(),
            ),
          ),
        ]),
        if (window.wrapsMidnight) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            'يمتد لما بعد منتصف الليل — الجزء الصباحي يتبع يوم البدء.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ],
      ]),
    );
  }
}
