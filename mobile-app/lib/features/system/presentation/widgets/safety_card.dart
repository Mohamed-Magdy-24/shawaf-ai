import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef SafetyLoader = Future<Map<String, dynamic>> Function(String siteId);
typedef SafetyRuleSetter = Future<void> Function(
    String siteId, String rule, bool enabled);
typedef SafetyReviewer = Future<void> Function(
    String siteId, String signalId, String status);

/// Plain words for how far a rule can be trusted today. The server decides the status; the screen never upgrades it.
String safetyStatusLabel(String status) {
  switch (status) {
    case 'heuristic':
      return 'Rule of thumb, not measured on real events';
    case 'needs_setup':
      return 'Needs setup';
    case 'pretrained':
      return 'Pretrained open model, not tested on your cameras';
    case 'needs_model':
      return 'Needs a trained model';
    default:
      return status;
  }
}

/// Safety rules (what is switched on and how far each can be trusted) and the signals cameras raised for a person to confirm.
class SafetyCard extends StatefulWidget {
  final String? siteId;
  final SafetyLoader? rulesLoader;
  final SafetyLoader? signalsLoader;
  final SafetyRuleSetter? ruleSetter;
  final SafetyReviewer? reviewer;
  const SafetyCard(
      {super.key,
      required this.siteId,
      this.rulesLoader,
      this.signalsLoader,
      this.ruleSetter,
      this.reviewer});
  @override
  State<SafetyCard> createState() => _SafetyCardState();
}

class _SafetyCardState extends State<SafetyCard> {
  bool _loading = true;
  String? _error, _busy, _note;
  List<Map<String, dynamic>> _rules = const [], _signals = const [];
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant SafetyCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) _load();
  }

  Future<Map<String, dynamic>> _get(String path, SafetyLoader? hook) async {
    final id = widget.siteId!;
    if (hook != null) return hook(id);
    return Map<String, dynamic>.from(
        await sl<IApiClient>().get('/api/v1/sites/$id/safety/$path') as Map);
  }

  Future<void> _load() async {
    if (widget.siteId == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _get('rules', widget.rulesLoader);
      final s = await _get('signals', widget.signalsLoader);
      if (mounted && seq == _seq) {
        setState(() {
          _rules = [
            for (final x in (r['rules'] as List? ?? const []))
              if (x is Map) Map<String, dynamic>.from(x)
          ];
          _signals = [
            for (final x in (s['signals'] as List? ?? const []))
              if (x is Map) Map<String, dynamic>.from(x)
          ];
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the safety rules.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _toggle(String rule, bool on) async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() {
      _busy = 'rule-$rule';
      _note = null;
    });
    try {
      if (widget.ruleSetter != null) {
        await widget.ruleSetter!(id, rule, on);
      } else {
        await sl<IApiClient>()
            .put('/api/v1/sites/$id/safety/rules/$rule', body: {'enabled': on});
      }
      if (mounted) {
        setState(() {
          _rules = [
            for (final r in _rules)
              if (r['key'] == rule) {...r, 'enabled': on} else r
          ];
          _busy = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = null;
          _note = 'Could not change the rule. Only an admin can switch rules.';
        });
      }
    }
  }

  Future<void> _review(String signalId, String status) async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() {
      _busy = 'sig-$signalId';
      _note = null;
    });
    try {
      if (widget.reviewer != null) {
        await widget.reviewer!(id, signalId, status);
      } else {
        await sl<IApiClient>().post(
            '/api/v1/sites/$id/safety/signals/$signalId/review',
            body: {'status': status});
      }
      if (mounted) {
        setState(() {
          _signals = [
            for (final s in _signals)
              if (s['id'] == signalId) {...s, 'status': status} else s
          ];
          _busy = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = null;
          _note = 'Could not save your answer. Try again.';
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted));

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      key: const ValueKey('safety-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Safety signals', style: AppTypography.titleLarge),
        const SizedBox(height: 4),
        _muted(
            'Cameras raise a signal when a rule is met. A signal is a lead for a person to check, never a final verdict. It names nobody.'),
        const SizedBox(height: 14),
        if (_loading && _rules.isEmpty)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))))
        else if (_error != null)
          Row(children: [
            Expanded(
                child: Text(_error!,
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textMuted))),
            TextButton(
                key: const ValueKey('safety-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else ...[
          Text('Rules', style: AppTypography.labelLarge.copyWith(color: AppColors.textPrimary)),
          for (final r in _rules)
            Padding(
              key: ValueKey('safety-rule-${r['key']}'),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child:
                  Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Expanded(
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                      Text('${r['title']}', style: AppTypography.bodyMedium),
                      _muted(safetyStatusLabel('${r['status']}')),
                      _muted('${r['note']}'),
                    ])),
                Switch(
                  key: ValueKey('safety-switch-${r['key']}'),
                  value: r['enabled'] == true,
                  onChanged: r['available'] == true && _busy == null
                      ? (v) => _toggle('${r['key']}', v)
                      : null,
                ),
              ]),
            ),
          const SizedBox(height: 12),
          Text('Signals', style: AppTypography.labelLarge.copyWith(color: AppColors.textPrimary)),
          if (_signals.isEmpty)
            Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: _muted(
                    'No signals yet. Switch a rule on and the cameras start watching for it.',
                    key: const ValueKey('safety-empty')))
          else
            for (final s in _signals)
              Padding(
                key: ValueKey('safety-signal-${s['id']}'),
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text('${s['title']}', style: AppTypography.bodyMedium),
                      _muted(
                          '${s['camera_id']}  ${'${s['occurred_at']}'.replaceFirst('T', ' ').replaceFirst('Z', ' UTC')}'),
                      if (s['status'] == 'needs_review') ...[
                        OutlinedButton(
                            key: ValueKey('safety-confirm-${s['id']}'),
                            onPressed: _busy == null
                                ? () => _review('${s['id']}', 'confirmed')
                                : null,
                            child: const Text('CONFIRM')),
                        TextButton(
                            key: ValueKey('safety-dismiss-${s['id']}'),
                            onPressed: _busy == null
                                ? () => _review('${s['id']}', 'dismissed')
                                : null,
                            child: const Text('DISMISS')),
                      ] else
                        _muted(s['status'] == 'confirmed'
                            ? 'Confirmed by a person'
                            : 'Dismissed'),
                    ]),
              ),
          if (_note != null) ...[
            const SizedBox(height: 6),
            _muted(_note!, key: const ValueKey('safety-note')),
          ],
        ],
      ]),
    );
  }
}
