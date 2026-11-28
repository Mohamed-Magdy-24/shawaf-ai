import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';

/// How long this site keeps violation evidence. The server deletes older violations (with their
/// snapshots and clips) every hour. 0 keeps everything until the IT admin cleans it by hand.
class RetentionSettingsCard extends StatefulWidget {
  final String? siteId;
  final bool isAdmin;
  const RetentionSettingsCard({super.key, required this.siteId, required this.isAdmin});
  @override
  State<RetentionSettingsCard> createState() => _RetentionSettingsCardState();
}

class _RetentionSettingsCardState extends State<RetentionSettingsCard> {
  final _days = TextEditingController();
  int? _saved, _max;
  String? _error;
  bool _busy = false;

  IApiClient get _api => sl<IApiClient>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _days.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final site = widget.siteId;
    if (site == null) return;
    try {
      final r = await _api.get('/api/v1/sites/$site/retention') as Map;
      if (!mounted) return;
      setState(() {
        _saved = (r['evidence_days'] as num).toInt();
        _max = (r['max_days'] as num).toInt();
        _days.text = '$_saved';
        _error = null;
      });
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not read the retention setting. Check the connection and try again.');
    }
  }

  Future<void> _save() async {
    final max = _max;
    final n = int.tryParse(_days.text.trim());
    if (max == null || n == null || n < 0 || n > max) {
      setState(() => _error = max == null ? 'The limit has not loaded yet.' : 'Enter a whole number of days from 0 to $max.');
      return;
    }
    setState(() { _busy = true; _error = null; });
    try {
      await _api.put('/api/v1/sites/${widget.siteId}/retention', body: {'evidence_days': n});
      if (!mounted) return;
      setState(() => _saved = n);
      AppToast.show(context, n == 0 ? 'Evidence is kept until you clean it' : 'Evidence older than $n days is deleted automatically', icon: Icons.check_circle_outline);
    } catch (_) {
      if (mounted) setState(() => _error = 'Could not save. Only the IT admin can change this.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loaded = _saved != null;
    return SoftCard(
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Keep evidence for', style: AppTypography.titleLarge),
        const SizedBox(height: 4),
        Text(
          'Violations older than this, with their snapshots and video clips, are deleted from the server disk automatically (checked every hour). 0 keeps everything until you clean it by hand.',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
        const SizedBox(height: 14),
        if (widget.siteId == null)
          Text('No site yet.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
        else
          Row(children: [
            SizedBox(
              width: 120,
              child: TextField(
                key: const Key('retention-days'),
                controller: _days,
                enabled: loaded && widget.isAdmin && !_busy,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Days'),
                onSubmitted: (_) => _save(),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton(key: const Key('retention-save'), onPressed: loaded && widget.isAdmin && !_busy ? _save : null, child: const Text('Save')),
          ]),
        if (!widget.isAdmin && widget.siteId != null) ...[
          const SizedBox(height: 8),
          Text('Only the IT admin can change this.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ],
        if (_error != null) ...[
          const SizedBox(height: 8),
          Text(_error!, key: const Key('retention-error'), style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
        ],
      ]),
    );
  }
}
