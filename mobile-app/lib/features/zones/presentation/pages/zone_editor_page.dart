import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/floor_point.dart';
import '../../domain/entities/zone.dart';
import '../cubit/zones_cubit.dart';
import '../widgets/floor_map_canvas.dart';
import '../widgets/floor_point_row.dart';
import '../widgets/schedule_editor.dart';
import '../widgets/zone_labels.dart';

/// Creates or edits one zone ON THE FLOOR MAP: the operator taps the plan
/// to drop polygon vertices in metres, picks the type, schedule and the
/// hysteresis/dwell the engine applies. Nothing is drawn on camera images.
class ZoneEditorPage extends StatefulWidget {
  final String? zoneId;

  const ZoneEditorPage({super.key, this.zoneId});

  bool get isNew => zoneId == null;

  @override
  State<ZoneEditorPage> createState() => _ZoneEditorPageState();
}

class _ZoneEditorPageState extends State<ZoneEditorPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _hysteresis =
      TextEditingController(text: '$kDefaultZoneHysteresisM');
  final TextEditingController _dwell =
      TextEditingController(text: '$kDefaultZoneMinDwellSec');
  ZoneType _type = ZoneType.smokingForbidden;
  List<FloorPoint> _points = [];
  List<ScheduleWindow> _windows = [];
  String? _populatedKey;
  bool _notFound = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _hysteresis.dispose();
    _dwell.dispose();
    super.dispose();
  }

  void _populate(ZonesState state) {
    final key = widget.zoneId ?? 'new';
    if (_populatedKey == key) return;
    if (widget.isNew) {
      _populatedKey = key;
      return;
    }
    if (state is! ZonesLoaded) return;
    _populatedKey = key;
    for (final zone in state.data.zones) {
      if (zone.id == widget.zoneId) {
        _name.text = zone.name;
        _type = zone.type;
        _points = [...zone.polygon];
        _windows = [...zone.schedule.windows];
        _hysteresis.text = '${zone.hysteresisM}';
        _dwell.text = '${zone.minDwellSec}';
        return;
      }
    }
    _notFound = true;
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final hysteresis = double.tryParse(_hysteresis.text.trim());
    final dwell = double.tryParse(_dwell.text.trim());
    String? error;
    if (name.isEmpty) {
      error = 'أعطِ المنطقة اسمًا.';
    } else if (_points.length < 3) {
      error = 'المضلع يحتاج ٣ رؤوس على الأقل على الخريطة.';
    } else if (hysteresis == null || hysteresis < 0) {
      error = 'هامش الحدود يجب أن يكون رقمًا صفرًا أو أكثر (بالمتر).';
    } else if (dwell == null || dwell < 0) {
      error = 'زمن البقاء يجب أن يكون رقمًا صفرًا أو أكثر (بالثانية).';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final zone = Zone(
      id: widget.zoneId ?? '',
      name: name,
      type: _type,
      polygon: [..._points],
      schedule: ZoneSchedule(_windows),
      hysteresisM: hysteresis!,
      minDwellSec: dwell!,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    final message = await context
        .read<ZonesCubit>()
        .saveZone(zone, isNew: widget.isNew);
    if (!mounted) return;
    if (message != null) {
      setState(() {
        _saving = false;
        _error = message;
      });
      return;
    }
    AppToast.show(context, 'حُفظت المنطقة «$name».',
        icon: AppIcons.success);
    context.go('/zones-v2');
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<ZonesCubit, ZonesState>(
      listener: (context, state) => setState(() => _populate(state)),
      child: BlocBuilder<ZonesCubit, ZonesState>(
        builder: (context, state) {
          _populate(state);
          final data = state is ZonesLoaded
              ? state.data
              : (state is ZonesLoading ? state.data : null);
          if (!widget.isNew && _populatedKey != widget.zoneId) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_notFound) {
            return Center(
              child: Text('هذه المنطقة غير موجودة على خريطة الموقع الحالي.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary)),
            );
          }
          final contextZones = [
            for (final z in data?.zones ?? const <Zone>[])
              if (z.id != widget.zoneId) z
          ];
          return ListView(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
            children: [
              Row(children: [
                IconButton(
                  tooltip: 'عودة إلى الخريطة',
                  onPressed: () => context.go('/zones-v2'),
                  icon: const Icon(AppIcons.back),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    widget.isNew ? 'منطقة جديدة' : 'تعديل منطقة',
                    style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize),
                  ),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              SoftCard(
                padding: AppSpacing.p16,
                child: Text(
                  'تُرسم المنطقة على خريطة أرضية المصنع بالمتر، فتسري بنفس الشكل على كل كاميرا ترى هذا الجزء من الأرض مهما اختلفت زاويتها. موضع الشخص هو موضع قدميه على الأرض — لا مركز صورته على الشاشة.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary),
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'اسم المنطقة'),
              ),
              const SizedBox(height: 16),
              Text('نوع المنطقة', style: AppTypography.titleSmall),
              const SizedBox(height: AppSpacing.sm),
              Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
                for (final type in ZoneType.values)
                  ChoiceChip(
                    avatar: Icon(zoneTypeIcon(type), size: AppSpacing.lg),
                    label: Text(zoneTypeLabel(type)),
                    selected: _type == type,
                    onSelected: (_) => setState(() => _type = type),
                  ),
              ]),
              const SizedBox(height: 16),
              Text('رؤوس المضلع على الخريطة', style: AppTypography.titleSmall),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'اضغط على الخريطة لإضافة رأس، أو عدّل الإحداثيات يدويًا (بالمتر).',
                style: AppTypography.bodySmall
                    .copyWith(color: AppColors.textMuted),
              ),
              const SizedBox(height: AppSpacing.sm),
              SoftCard(
                padding: AppSpacing.p16,
                child: FloorMapCanvas(
                  zones: contextZones,
                  draftPoints: _points,
                  onTapFloor: (p) => setState(() => _points = [..._points, p]),
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Row(children: [
                OutlinedButton.icon(
                  onPressed: _points.isEmpty
                      ? null
                      : () => setState(
                          () => _points = [..._points]..removeLast()),
                  icon: const Icon(AppIcons.undo),
                  label: const Text('تراجع عن آخر رأس'),
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton.icon(
                  onPressed: _points.isEmpty
                      ? null
                      : () => setState(() => _points = []),
                  icon: const Icon(AppIcons.clear),
                  label: const Text('مسح الكل'),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              for (var i = 0; i < _points.length; i++) ...[
                FloorPointRow(
                  key: ValueKey('zone-point-$i'),
                  label: 'الرأس ${i + 1}',
                  point: _points[i],
                  onChanged: (p) => setState(() {
                    final next = [..._points];
                    next[i] = p;
                    _points = next;
                  }),
                  onRemove: () => setState(() {
                    final next = [..._points]..removeAt(i);
                    _points = next;
                  }),
                ),
                const SizedBox(height: AppSpacing.xs),
              ],
              const SizedBox(height: 16),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _hysteresis,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'هامش الحدود (م)',
                        helperText:
                            'لا يُحتسب العبور إلا بعد تجاوز الحد بهذا العمق'),
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: TextField(
                    controller: _dwell,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'زمن البقاء الأدنى (ث)',
                        helperText:
                            'المدة التي يجب أن يبقى فيها الشخص داخلًا قبل تأكيد الدخول'),
                  ),
                ),
              ]),
              const SizedBox(height: 16),
              ScheduleEditor(
                windows: _windows,
                onChanged: (w) => setState(() => _windows = w),
              ),
              if (_error != null) ...[
                const SizedBox(height: 16),
                Row(children: [
                  Icon(AppIcons.info, color: AppColors.crimson),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(_error!,
                        style: AppTypography.bodyMedium
                            .copyWith(color: AppColors.crimson)),
                  ),
                ]),
              ],
              const SizedBox(height: 24),
              Row(children: [
                FilledButton.icon(
                  key: const Key('zone-editor-save'),
                  onPressed: _saving ? null : _save,
                  icon: const Icon(AppIcons.save),
                  label: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ المنطقة'),
                ),
                const SizedBox(width: AppSpacing.sm),
                OutlinedButton(
                  onPressed: () => context.go('/zones-v2'),
                  child: const Text('إلغاء'),
                ),
              ]),
            ],
          );
        },
      ),
    );
  }
}
