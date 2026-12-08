import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

/// "HH:MM" check used before saving. The server checks again.
bool isClock(String v) {
  final m = RegExp(r'^(\d{2}):(\d{2})$').firstMatch(v);
  if (m == null) return false;
  return int.parse(m.group(1)!) < 24 && int.parse(m.group(2)!) < 60;
}

/// Why a list of shifts cannot be saved, or null when it can.
String? shiftsProblem(List<Map<String, String>> rows) {
  final names = <String>{};
  for (final r in rows) {
    final n = (r['name'] ?? '').trim();
    if (n.isEmpty) return 'Every shift needs a name.';
    if (!names.add(n.toLowerCase())) return 'Two shifts have the same name.';
    if (!isClock(r['start'] ?? '') || !isClock(r['end'] ?? '')) {
      return 'Use HH:MM for start and end, for example 06:00.';
    }
    if (r['start'] == r['end']) return '"$n" starts and ends at the same time.';
  }
  return null;
}

/// Work shifts of the site (for example Day 06:00-14:00). They drive the shift occupancy report.
/// Nothing is pre-filled: a new site has no shifts until an administrator adds them. Times are site local.
class ShiftsSettingsCard extends StatefulWidget {
  final String? siteId;
  final IApiClient? api;
  const ShiftsSettingsCard({super.key, required this.siteId, this.api});
  @override
  State<ShiftsSettingsCard> createState() => _ShiftsSettingsCardState();
}

class _Row {
  final name = TextEditingController(),
      start = TextEditingController(),
      end = TextEditingController();
  _Row(String n, String s, String e) {
    name.text = n;
    start.text = s;
    end.text = e;
  }
  Map<String, String> get map =>
      {'name': name.text, 'start': start.text.trim(), 'end': end.text.trim()};
  void dispose() {
    name.dispose();
    start.dispose();
    end.dispose();
  }
}

class _ShiftsSettingsCardState extends State<ShiftsSettingsCard> {
  final List<_Row> _rows = [];
  bool _loading = true, _saving = false;
  String? _error, _note;
  IApiClient get _api => widget.api ?? sl<IApiClient>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    for (final r in _rows) {
      r.dispose();
    }
    super.dispose();
  }

  void _fill(dynamic res) {
    for (final r in _rows) {
      r.dispose();
    }
    _rows
      ..clear()
      ..addAll([
        for (final s
            in ((res is Map ? res['shifts'] : null) as List? ?? const []))
          if (s is Map) _Row('${s['name']}', '${s['start']}', '${s['end']}')
      ]);
  }

  Future<void> _load() async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await _api.get('/api/v1/sites/$id/shifts');
      if (mounted) {
        setState(() {
          _fill(res);
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _error = 'Could not load shifts.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _save() async {
    final rows = [for (final r in _rows) r.map];
    final problem = shiftsProblem(rows);
    if (problem != null) {
      setState(() {
        _error = problem;
        _note = null;
      });
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
      _note = null;
    });
    try {
      final res =
          await _api.put('/api/v1/sites/${widget.siteId}/shifts', body: {
        'shifts': [
          for (final r in rows)
            {'name': r['name']!.trim(), 'start': r['start'], 'end': r['end']}
        ]
      });
      if (mounted) {
        setState(() {
          _fill(res);
          _note = 'Shifts saved.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _error =
            'Could not save. Only an administrator can change shifts.');
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _field(TextEditingController c, String label, {double? width}) {
    final f = TextField(
        controller: c,
        decoration: InputDecoration(labelText: label, isDense: true),
        onChanged: (_) => setState(() {
              _note = null;
            }));
    return width == null
        ? Expanded(child: f)
        : SizedBox(width: width, child: f);
  }

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      key: const ValueKey('shifts-card'),
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Work shifts', style: AppTypography.titleLarge),
        const SizedBox(height: 4),
        Text(
            'Used to report how busy each zone was during each shift. Times are site local, 24 hour. A shift that ends earlier than it starts runs overnight.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 14),
        if (_loading)
          const Center(
              child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2)))
        else ...[
          if (_rows.isEmpty)
            Text('No shifts yet. Add one to see occupancy per shift.',
                key: const ValueKey('shifts-empty'),
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.textMuted)),
          for (var i = 0; i < _rows.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(children: [
                _field(_rows[i].name, 'Name'),
                const SizedBox(width: 8),
                _field(_rows[i].start, 'Start', width: 84),
                const SizedBox(width: 8),
                _field(_rows[i].end, 'End', width: 84),
                IconButton(
                    key: ValueKey('shift-remove-$i'),
                    tooltip: 'Remove shift',
                    icon: const Icon(AppIcons.close),
                    onPressed: () => setState(() {
                          _rows.removeAt(i).dispose();
                          _note = null;
                        })),
              ]),
            ),
          const SizedBox(height: 6),
          Wrap(
              spacing: 8,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                    key: const ValueKey('shift-add'),
                    onPressed: _rows.length >= 8
                        ? null
                        : () => setState(() {
                              _rows.add(_Row('', '', ''));
                              _note = null;
                            }),
                    child: const Text('Add shift')),
                FilledButton(
                    key: const ValueKey('shift-save'),
                    onPressed: _saving ? null : _save,
                    child: Text(_saving ? 'Saving' : 'Save shifts')),
                if (_note != null)
                  Text(_note!,
                      key: const ValueKey('shift-note'),
                      style: AppTypography.bodySmall),
              ]),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error!,
                    key: const ValueKey('shift-error'),
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textMuted))),
        ],
      ]),
    );
  }
}
