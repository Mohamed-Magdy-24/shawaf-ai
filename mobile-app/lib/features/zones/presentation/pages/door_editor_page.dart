import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/door.dart';
import '../../domain/entities/floor_point.dart';
import '../../domain/entities/zone.dart';
import '../cubit/zones_cubit.dart';
import '../widgets/floor_map_canvas.dart';
import '../widgets/floor_point_row.dart';

enum _DoorPart { outer, inner, inside }

/// Creates or edits one door: two tripwire lines on the floor plan (outer =
/// approach side, inner = inside) plus a point that is known to be inside.
/// The operator picks which part is being placed, then taps the plan or
/// types the coordinates.
class DoorEditorPage extends StatefulWidget {
  final String? doorId;

  const DoorEditorPage({super.key, this.doorId});

  bool get isNew => doorId == null;

  @override
  State<DoorEditorPage> createState() => _DoorEditorPageState();
}

class _DoorEditorPageState extends State<DoorEditorPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _loiter =
      TextEditingController(text: '$kDefaultDoorLoiterSec');
  final TextEditingController _tailgate =
      TextEditingController(text: '$kDefaultDoorTailgateWindowSec');
  final TextEditingController _dwellMin = TextEditingController();
  _DoorPart _part = _DoorPart.outer;
  FloorPoint? _outerA;
  FloorPoint? _outerB;
  FloorPoint? _innerA;
  FloorPoint? _innerB;
  FloorPoint? _inside;
  bool _badgeControlled = false;
  DoorKind _kind = DoorKind.entrance;
  bool _dwellAlert = false;
  String? _populatedKey;
  bool _notFound = false;
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _loiter.dispose();
    _tailgate.dispose();
    _dwellMin.dispose();
    super.dispose();
  }

  void _populate(ZonesState state) {
    final key = widget.doorId ?? 'new';
    if (_populatedKey == key) return;
    if (widget.isNew) {
      _populatedKey = key;
      return;
    }
    if (state is! ZonesLoaded) return;
    _populatedKey = key;
    for (final door in state.data.doors) {
      if (door.id == widget.doorId) {
        _name.text = door.name;
        _outerA = door.outerLine.a;
        _outerB = door.outerLine.b;
        _innerA = door.innerLine.a;
        _innerB = door.innerLine.b;
        _inside = door.insidePoint;
        _badgeControlled = door.badgeControlled;
        _loiter.text = '${door.loiterSec}';
        _tailgate.text = '${door.tailgateWindowSec}';
        _kind = door.kind;
        _dwellAlert = door.dwellAlertInbox;
        _dwellMin.text =
            door.dwellThresholdMin == null ? '' : '${door.dwellThresholdMin}';
        return;
      }
    }
    _notFound = true;
  }

  FloorLine? get _outerLine =>
      (_outerA != null && _outerB != null) ? FloorLine(_outerA!, _outerB!) : null;
  FloorLine? get _innerLine =>
      (_innerA != null && _innerB != null) ? FloorLine(_innerA!, _innerB!) : null;

  List<FloorPoint> get _loosePoints => [
        if (_outerLine == null) ...[
          if (_outerA != null) _outerA!,
          if (_outerB != null) _outerB!,
        ],
        if (_innerLine == null) ...[
          if (_innerA != null) _innerA!,
          if (_innerB != null) _innerB!,
        ],
      ];

  void _onTapFloor(FloorPoint p) {
    setState(() {
      switch (_part) {
        case _DoorPart.outer:
          if (_outerA == null || (_outerA != null && _outerB != null)) {
            _outerA = p;
            _outerB = null;
          } else {
            _outerB = p;
          }
        case _DoorPart.inner:
          if (_innerA == null || (_innerA != null && _innerB != null)) {
            _innerA = p;
            _innerB = null;
          } else {
            _innerB = p;
          }
        case _DoorPart.inside:
          _inside = p;
      }
    });
  }

  Widget _pointSlot(String label, FloorPoint? point,
      ValueChanged<FloorPoint> onChanged) {
    if (point == null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
        child: Text('$label: لم يُضبط بعد — اختره من القائمة أعلاه ثم اضغط على الخريطة.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
      );
    }
    return FloorPointRow(
      label: label,
      point: point,
      onChanged: onChanged,
    );
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final loiter = double.tryParse(_loiter.text.trim());
    final tailgate = double.tryParse(_tailgate.text.trim());
    final dwellMin = int.tryParse(_dwellMin.text.trim());
    String? error;
    if (name.isEmpty) {
      error = 'أعطِ الباب اسمًا.';
    } else if (_outerLine == null || _innerLine == null || _inside == null) {
      error = 'الباب يحتاج الخط الخارجي (نقطتان) والخط الداخلي (نقطتان) ونقطة الداخل.';
    } else if (loiter == null || loiter < 0) {
      error = 'زمن التوقف يجب أن يكون رقمًا صفرًا أو أكثر (بالثانية).';
    } else if (tailgate == null || tailgate < 0) {
      error = 'نافذة التتابع يجب أن تكون رقمًا صفرًا أو أكثر (بالثانية).';
    } else if (_kind == DoorKind.dwell && (dwellMin == null || dwellMin <= 0)) {
      error = 'باب المكوث يحتاج حدّ مكوث أكبر من صفر (بالدقائق).';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    final door = Door(
      id: widget.doorId ?? '',
      name: name,
      outerLine: _outerLine!,
      innerLine: _innerLine!,
      insidePoint: _inside!,
      loiterSec: loiter!,
      tailgateWindowSec: tailgate!,
      badgeControlled: _badgeControlled,
      kind: _kind,
      dwellThresholdMin: _kind == DoorKind.dwell ? dwellMin : null,
      dwellAlertInbox: _kind == DoorKind.dwell && _dwellAlert,
    );
    setState(() {
      _saving = true;
      _error = null;
    });
    final message =
        await context.read<ZonesCubit>().saveDoor(door, isNew: widget.isNew);
    if (!mounted) return;
    if (message != null) {
      setState(() {
        _saving = false;
        _error = message;
      });
      return;
    }
    AppToast.show(context, 'حُفظ الباب «$name».',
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
          if (!widget.isNew && _populatedKey != widget.doorId) {
            return const Center(child: CircularProgressIndicator());
          }
          if (_notFound) {
            return Center(
              child: Text('هذا الباب غير موجود على خريطة الموقع الحالي.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary)),
            );
          }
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
                    widget.isNew ? 'باب جديد' : 'تعديل باب',
                    style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize),
                  ),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              SoftCard(
                padding: AppSpacing.p16,
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(children: [
                        Icon(AppIcons.info,
                            color: AppColors.textSecondary),
                        const SizedBox(width: AppSpacing.sm),
                        Text('كيف يعمل الباب؟',
                            style: AppTypography.titleSmall),
                      ]),
                      const SizedBox(height: AppSpacing.sm),
                      Text(
                        'الباب خطّان على الأرض: خط خارجي (جهة الاقتراب) وخط داخلي (جهة الداخل)، بينهما نحو متر. الاقتراب من الباب لا يُحتسب دخولًا أبدًا: من يعبر الخط الخارجي ثم يعود أدراجه يُسجَّل «اقتراب» فقط. لا يُسجَّل الدخول إلا بعبور الخطين بالترتيب (خارجي ثم داخلي)، والخروج بعبورهما بالعكس. والوقوف بين الخطين أطول من زمن التوقف يُسجَّل «توقّف عند الباب» بدرجة أقل من الدخول.',
                        style: AppTypography.bodyMedium
                            .copyWith(color: AppColors.textSecondary),
                      ),
                    ]),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _name,
                decoration: const InputDecoration(labelText: 'اسم الباب'),
              ),
              const SizedBox(height: 16),
              Text('ما الذي تضبطه الآن على الخريطة؟',
                  style: AppTypography.titleSmall),
              const SizedBox(height: AppSpacing.sm),
              Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
                ChoiceChip(
                  label: const Text('الخط الخارجي (جهة الاقتراب)'),
                  selected: _part == _DoorPart.outer,
                  onSelected: (_) => setState(() => _part = _DoorPart.outer),
                ),
                ChoiceChip(
                  label: const Text('الخط الداخلي (جهة الداخل)'),
                  selected: _part == _DoorPart.inner,
                  onSelected: (_) => setState(() => _part = _DoorPart.inner),
                ),
                ChoiceChip(
                  label: const Text('نقطة الداخل'),
                  selected: _part == _DoorPart.inside,
                  onSelected: (_) => setState(() => _part = _DoorPart.inside),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              SoftCard(
                padding: AppSpacing.p16,
                child: FloorMapCanvas(
                  zones: data?.zones ?? const <Zone>[],
                  doors: [
                    for (final d in data?.doors ?? const <Door>[])
                      if (d.id != widget.doorId) d
                  ],
                  draftPoints: _loosePoints,
                  draftOuterLine: _outerLine,
                  draftInnerLine: _innerLine,
                  draftInsidePoint: _inside,
                  onTapFloor: _onTapFloor,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Text(
                '«نقطة الداخل» هي أي موضع معروف أنه داخل المبنى بعد الخط الداخلي — بها يعرف النظام أيّ جهة هي الداخل دون الاعتماد على ترتيب رسم الخطوط.',
                style: AppTypography.bodySmall
                    .copyWith(color: AppColors.textMuted),
              ),
              const SizedBox(height: 16),
              _pointSlot('الخارجي — أ', _outerA,
                  (p) => setState(() => _outerA = p)),
              _pointSlot('الخارجي — ب', _outerB,
                  (p) => setState(() => _outerB = p)),
              _pointSlot('الداخلي — أ', _innerA,
                  (p) => setState(() => _innerA = p)),
              _pointSlot('الداخلي — ب', _innerB,
                  (p) => setState(() => _innerB = p)),
              _pointSlot(
                  'نقطة الداخل', _inside, (p) => setState(() => _inside = p)),
              const SizedBox(height: 16),
              Row(children: [
                Expanded(
                  child: TextField(
                    controller: _loiter,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'زمن التوقف بين الخطين (ث)',
                        helperText:
                            'البقاء بين الخطين أطول من هذا يُسجَّل توقّفًا عند الباب'),
                  ),
                ),
                const SizedBox(width: AppSpacing.lg),
                Expanded(
                  child: TextField(
                    controller: _tailgate,
                    keyboardType: const TextInputType.numberWithOptions(
                        decimal: true),
                    decoration: const InputDecoration(
                        labelText: 'نافذة التتابع (ث)',
                        helperText:
                            'دخول ثانٍ خلال هذه النافذة يُعلَّم كتتابع خلف شخص آخر'),
                  ),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              Row(children: [
                Text('باب ببطاقة دخول', style: AppTypography.bodyMedium),
                const SizedBox(width: AppSpacing.sm),
                Switch(
                  value: _badgeControlled,
                  onChanged: (v) => setState(() => _badgeControlled = v),
                ),
                Expanded(
                  child: Text(
                    'عندها يُنبَّه عند دخول شخصين ببطاقة واحدة (تتابع على باب ببطاقة).',
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textMuted),
                  ),
                ),
              ]),
              const SizedBox(height: 16),
              Text('نوع الباب', style: AppTypography.titleSmall),
              const SizedBox(height: AppSpacing.sm),
              Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
                ChoiceChip(
                  key: const Key('door-kind-entrance'),
                  label: const Text('مدخل'),
                  selected: _kind == DoorKind.entrance,
                  onSelected: (_) => setState(() => _kind = DoorKind.entrance),
                ),
                ChoiceChip(
                  key: const Key('door-kind-restricted'),
                  label: const Text('مقيّد'),
                  selected: _kind == DoorKind.restricted,
                  onSelected: (_) => setState(() => _kind = DoorKind.restricted),
                ),
                ChoiceChip(
                  key: const Key('door-kind-dwell'),
                  label: const Text('مكوث (مثل باب الحمّام)'),
                  selected: _kind == DoorKind.dwell,
                  onSelected: (_) => setState(() => _kind = DoorKind.dwell),
                ),
              ]),
              const SizedBox(height: AppSpacing.sm),
              Text(
                switch (_kind) {
                  DoorKind.entrance =>
                    'باب عادي: تُعَدّ عمليات العبور فقط، ولا يُفتح به سجلّ مكوث.',
                  DoorKind.restricted =>
                    'باب لا يجوز دخوله إلا للمصرّح لهم: دخول غيرهم يُسجَّل مخالفة.',
                  DoorKind.dwell =>
                    'باب غرفة يمكث فيها الناس (الحمّام مثلًا): الدخول يفتح سجلّ مكوث والخروج يغلقه، والبقاء أطول من الحدّ يُعلَّم في تقرير مكوث كل شخص. القياس من عبور الباب فقط — لا يوجد أي رصد داخل الغرفة أبدًا.',
                },
                style: AppTypography.bodySmall
                    .copyWith(color: AppColors.textMuted),
              ),
              if (_kind == DoorKind.dwell) ...[
                const SizedBox(height: 16),
                TextField(
                  key: const Key('door-dwell-threshold'),
                  controller: _dwellMin,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(
                      labelText: 'حدّ المكوث (دقائق)',
                      helperText:
                          'البقاء بعد الدخول أطول من هذا يُعلَّم «تجاوز الحدّ» في التقارير'),
                ),
                const SizedBox(height: AppSpacing.sm),
                Row(children: [
                  Text('تنبيه في صندوق الوارد عند تجاوز الحدّ',
                      style: AppTypography.bodyMedium),
                  const SizedBox(width: AppSpacing.sm),
                  Switch(
                    key: const Key('door-dwell-alert'),
                    value: _dwellAlert,
                    onChanged: (v) => setState(() => _dwellAlert = v),
                  ),
                  Expanded(
                    child: Text(
                      'الافتراضي مطفأ: تجاوز الحدّ يظهر في التقارير فقط دون تنبيه.',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.textMuted),
                    ),
                  ),
                ]),
              ],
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
                  key: const Key('door-editor-save'),
                  onPressed: _saving ? null : _save,
                  icon: const Icon(AppIcons.save),
                  label: Text(_saving ? 'جارٍ الحفظ…' : 'حفظ الباب'),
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
