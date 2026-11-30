import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef ResponseLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// "2 min 5 s", "1 h 20 min". Empty input (nobody answered yet) is shown as a dash by the card, never as zero.
String formatDuration(num seconds) {
  final s = seconds.round();
  if (s < 60) return '$s s';
  if (s < 3600) {
    final m = s ~/ 60, r = s % 60;
    return r == 0 ? '$m min' : '$m min $r s';
  }
  final h = s ~/ 3600, m = (s % 3600) ~/ 60;
  return m == 0 ? '$h h' : '$h h $m min';
}

/// How fast the team reacts to alerts, and where and when alerts happen. All numbers come from the violations the site has.
class ResponseCard extends StatefulWidget {
  final String? siteId;
  final ResponseLoader? loader;
  const ResponseCard({super.key, required this.siteId, this.loader});
  @override
  State<ResponseCard> createState() => _ResponseCardState();
}

class _ResponseCardState extends State<ResponseCard> {
  static const _spans = [1, 7, 30];
  int _days = 7;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant ResponseCard old) {
    super.didUpdateWidget(old);
    if (old.siteId != widget.siteId) _load();
  }

  Future<void> _load() async {
    final id = widget.siteId;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = widget.loader != null
          ? await widget.loader!(id, _days)
          : Map<String, dynamic>.from(await sl<IApiClient>().get(
              '/api/v1/sites/$id/response-stats',
              queryParams: {'days': '$_days'}) as Map);
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the response numbers.';
          _loading = false;
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  Widget _stat(String label, String value, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.only(right: 28, bottom: 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(value, style: AppTypography.titleLarge),
          Text(label,
              style:
                  AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ]),
      );

  Widget _row(String name, int n, {Key? key}) => Padding(
        key: key,
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(children: [
          Expanded(child: Text(name, style: AppTypography.bodyMedium)),
          Text('$n', style: AppTypography.bodyMedium),
        ]),
      );

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final total = ((d?['total'] as num?) ?? 0).toInt();
    final answered = ((d?['answered'] as num?) ?? 0).toInt();
    final median = ((d?['median_response_sec'] as num?) ?? 0);
    final shifts = (d?['shifts'] as List? ?? const []).whereType<Map>();
    final cams = (d?['cameras'] as List? ?? const []).whereType<Map>();
    return SoftCard(
      key: const ValueKey('response-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Response to alerts', style: AppTypography.titleLarge),
              for (final n in _spans)
                ChoiceChip(
                  key: ValueKey('resp-days-$n'),
                  label: Text(n == 1 ? 'Last 24 h' : '$n days'),
                  selected: _days == n,
                  onSelected: (_) {
                    if (_days == n) return;
                    setState(() => _days = n);
                    _load();
                  },
                ),
            ]),
        const SizedBox(height: 4),
        Text(
            'How long it takes until a person first acts on an alert, how many still wait, and when and where alerts happen.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 14),
        if (_loading && d == null)
          const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Center(
                  child: SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))))
        else if (_error != null)
          Row(children: [
            Expanded(child: _muted(_error!)),
            TextButton(
                key: const ValueKey('resp-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (total == 0)
          _muted('No alerts in this period.', key: const ValueKey('resp-empty'))
        else ...[
          Wrap(children: [
            _stat('alerts', '$total', key: const ValueKey('resp-total')),
            _stat('answered', '$answered',
                key: const ValueKey('resp-answered')),
            _stat('waiting', '${d?['unanswered'] ?? 0}',
                key: const ValueKey('resp-waiting')),
            _stat('waiting over 1 h', '${d?['overdue'] ?? 0}',
                key: const ValueKey('resp-overdue')),
            _stat('typical time to first answer',
                answered == 0 || median <= 0 ? '-' : formatDuration(median),
                key: const ValueKey('resp-median')),
          ]),
          if (shifts.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text('Alerts by shift', style: AppTypography.labelLarge.copyWith(color: AppColors.textPrimary)),
            for (final s in shifts)
              _row('${s['name']}  ${s['start']}-${s['end']}',
                  ((s['violations'] as num?) ?? 0).toInt(),
                  key: ValueKey('resp-shift-${s['shift_id']}')),
          ],
          if (cams.isNotEmpty) ...[
            const SizedBox(height: 10),
            Text('Alerts by camera', style: AppTypography.labelLarge.copyWith(color: AppColors.textPrimary)),
            for (final c in cams)
              _row(
                  '${c['camera_id']}', ((c['violations'] as num?) ?? 0).toInt(),
                  key: ValueKey('resp-cam-${c['camera_id']}')),
          ],
        ],
      ]),
    );
  }
}
