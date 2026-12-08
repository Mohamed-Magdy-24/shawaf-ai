import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/segmented.dart' show FilterPill;
import '../../../../core/ui/soft_card.dart';
import '../../domain/audit_entry.dart';

/// Read-only view of the append-only audit trail. Only the IT admin can load it; nothing here edits or deletes a record.
class AuditTrailPage extends StatefulWidget {
  const AuditTrailPage({super.key});
  @override
  State<AuditTrailPage> createState() => _AuditTrailPageState();
}

class _AuditTrailPageState extends State<AuditTrailPage> {
  static const _pageSize = 50;
  final _entries = <AuditEntry>[];
  (String, String?) _filter = auditFilters.first;
  int _nextBeforeId = 0;
  bool _loading = true;
  String? _error;

  IApiClient get _api => sl<IApiClient>();

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  Future<void> _load({required bool reset}) async {
    setState(() {
      _loading = true;
      _error = null;
      if (reset) {
        _entries.clear();
        _nextBeforeId = 0;
      }
    });
    try {
      final q = <String, String>{'limit': '$_pageSize'};
      final action = _filter.$2;
      if (action != null) q['action'] = action;
      if (_nextBeforeId > 0) q['before_id'] = '$_nextBeforeId';
      final r = await _api.get('/api/v1/audit', queryParams: q) as Map;
      if (!mounted) return;
      setState(() {
        _entries.addAll((r['entries'] as List).map((e) => AuditEntry.fromJson((e as Map).cast<String, dynamic>())));
        _nextBeforeId = (r['next_before_id'] as num?)?.toInt() ?? 0;
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'The audit trail could not be loaded. Only the IT admin can read it. Check the connection and try again.';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final stamp = DateFormat('MMM d, HH:mm:ss');
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Row(children: [
          Expanded(child: Text('Audit trail', style: AppTypography.displayLarge.copyWith(fontSize: 34))),
          IconButton(key: const Key('audit-refresh'), tooltip: 'Refresh', onPressed: _loading ? null : () => _load(reset: true), icon: const Icon(AppIcons.refresh)),
        ]),
        const SizedBox(height: 6),
        Text('Every sign-in and every change recorded by the server. Records are append-only: they cannot be edited or deleted.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final f in auditFilters)
            FilterPill(
              label: f.$1,
              active: f == _filter,
              onTap: () {
                _filter = f;
                _load(reset: true);
              },
            ),
        ]),
        const SizedBox(height: 16),
        if (_error != null)
          SoftCard(padding: const EdgeInsets.all(20), child: Text(_error!, key: const Key('audit-error'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
        else if (!_loading && _entries.isEmpty)
          SoftCard(padding: const EdgeInsets.all(20), child: Text('No records for this filter yet.', key: const Key('audit-empty'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
        else
          SoftCard(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(children: [
              for (final e in _entries) ...[
                Padding(
                  key: Key('audit-row-${e.id}'),
                  padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    SizedBox(width: 130, child: Text(stamp.format(e.at), style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted))),
                    SizedBox(width: 210, child: Text(e.label, style: AppTypography.titleSmall)),
                    Expanded(
                      child: SelectableText(
                        [if (e.actorLabel.isNotEmpty) e.actorLabel, if (e.summary.isNotEmpty) e.summary].join('  ·  '),
                        style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                      ),
                    ),
                  ]),
                ),
                if (e != _entries.last) Divider(height: 1, color: AppColors.border),
              ],
            ]),
          ),
        if (_loading) const Padding(padding: EdgeInsets.all(20), child: LinearProgressIndicator()),
        if (!_loading && _error == null && _nextBeforeId > 0)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Align(alignment: Alignment.centerLeft, child: OutlinedButton(key: const Key('audit-older'), onPressed: () => _load(reset: false), child: const Text('Show older'))),
          ),
      ],
    );
  }
}
