import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/segmented.dart';
import '../../domain/zone_rule.dart';

/// Name and rules of a zone: who may be inside, what a violation says, and when the rule is active.
class ZoneRuleForm extends StatefulWidget {
  final ZoneRule initial;
  final ValueChanged<ZoneRule> onChanged;
  const ZoneRuleForm(
      {super.key, required this.initial, required this.onChanged});
  @override
  State<ZoneRuleForm> createState() => _ZoneRuleFormState();
}

class _ZoneRuleFormState extends State<ZoneRuleForm> {
  late ZoneRule _rule = widget.initial;
  late final _name = TextEditingController(text: widget.initial.name);
  late final _label = TextEditingController(text: widget.initial.label);
  late final _departments =
      TextEditingController(text: widget.initial.departments.join(', '));

  @override
  void dispose() {
    _name.dispose();
    _label.dispose();
    _departments.dispose();
    super.dispose();
  }

  void _set(ZoneRule r) {
    setState(() => _rule = r);
    widget.onChanged(r);
  }

  Future<void> _pick(bool from) async {
    final current =
        (from ? _rule.from : _rule.to) ?? (from ? '08:00' : '17:00');
    final parts = current.split(':');
    final t = await showTimePicker(
        context: context,
        initialTime:
            TimeOfDay(hour: int.parse(parts[0]), minute: int.parse(parts[1])));
    if (t == null) return;
    final v =
        '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
    _set(from
        ? _rule.copyWith(from: v, to: _rule.to ?? '17:00')
        : _rule.copyWith(to: v, from: _rule.from ?? '08:00'));
  }

  @override
  Widget build(BuildContext context) {
    return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            key: const ValueKey('zone-name'),
            controller: _name,
            maxLength: 150,
        buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            decoration: const InputDecoration(
                labelText: 'Zone name', hintText: 'For example: Press area'),
            onChanged: (v) => _set(_rule.copyWith(name: v)),
          ),
          const SizedBox(height: 8),
          const Text('Who may be inside'),
          const SizedBox(height: 6),
          Segmented<String>(
            options: const [ZoneRule.forbidden, ZoneRule.authorizedOnly],
            selected: _rule.mode,
            label: (m) =>
                m == ZoneRule.forbidden ? 'Nobody' : 'Authorized staff only',
            onChanged: (m) => _set(_rule.copyWith(mode: m)),
          ),
          if (_rule.mode == ZoneRule.authorizedOnly) ...[
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('zone-departments'),
              controller: _departments,
              decoration: const InputDecoration(
                  labelText: 'Allowed departments',
                  hintText: 'Leave empty to allow any enrolled employee'),
              onChanged: (v) => _set(_rule.copyWith(departments: [
                    for (final d in v.split(','))
                      if (d.trim().isNotEmpty) d.trim()
                  ])),
            ),
          ],
          const SizedBox(height: 8),
          TextField(
            key: const ValueKey('zone-label'),
            controller: _label,
            maxLength: 200,
        buildCounter: (_, {required currentLength, required isFocused, maxLength}) => null,
            decoration: const InputDecoration(
                labelText: 'What the violation says',
                hintText: 'For example: Entered the press area'),
            onChanged: (v) => _set(_rule.copyWith(label: v)),
          ),
          const SizedBox(height: 4),
          const Text('Active on'),
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (var i = 0; i < 7; i++)
              FilterChip(
                label: Text(ZoneRule.weekdays[i]),
                selected: _rule.days.contains(i),
                onSelected: (on) => _set(_rule.copyWith(
                    days: on
                        ? {..._rule.days, i}
                        : ({..._rule.days}..remove(i)))),
              ),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            Switch(
                value: _rule.allDay,
                onChanged: (all) => _set(all
                    ? _rule.copyWith(clearTimes: true)
                    : _rule.copyWith(from: '08:00', to: '17:00'))),
            const SizedBox(width: 8),
            const Text('All day'),
            if (!_rule.allDay) ...[
              const SizedBox(width: 12),
              OutlinedButton(
                  onPressed: () => _pick(true),
                  child: Text('From ${_rule.from}')),
              const SizedBox(width: 8),
              OutlinedButton(
                  onPressed: () => _pick(false), child: Text('To ${_rule.to}')),
            ],
          ]),
        ]);
  }
}
