import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef ResponseDaysLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// "4 min", "1 h 05 min", "42 s": how long a reaction took.
String responseDuration(double sec) {
  if (sec <= 0) return '-';
  if (sec < 90) return '${sec.round()} s';
  final m = (sec / 60).round();
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} min';
}

class ResponseMetric {
  final String key, label;
  const ResponseMetric(this.key, this.label);
}

const responseMetrics = [
  ResponseMetric('median_answer_sec', 'Time to first answer'),
  ResponseMetric('median_close_sec', 'Time to close'),
];

/// Day by day: how long alerts waited before a person acknowledged or closed them (median per day). Real alerts only.
class ResponseDaysCard extends StatefulWidget {
  final String? siteId;
  final ResponseDaysLoader? loader;
  const ResponseDaysCard({super.key, required this.siteId, this.loader});
  @override
  State<ResponseDaysCard> createState() => _ResponseDaysCardState();
}

class _ResponseDaysCardState extends State<ResponseDaysCard> {
  static const _spans = [7, 14, 30];
  int _days = 14;
  ResponseMetric _metric = responseMetrics.first;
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
  void didUpdateWidget(covariant ResponseDaysCard old) {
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
              '/api/v1/sites/$id/response-daily',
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
          _error = 'Could not load the response times.';
          _loading = false;
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  Widget _chart(List<Map> days) {
    final vals = [
      for (final d in days) ((d[_metric.key] as num?) ?? 0).toDouble()
    ];
    final top = vals.fold<double>(0, (a, b) => b > a ? b : a);
    final ink = Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      height: 130,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < days.length; i++)
          Expanded(
              child: Tooltip(
            message:
                '${days[i]['day']}: ${vals[i] <= 0 ? 'no alert reached this stage' : responseDuration(vals[i])} (${days[i]['alerts']} alerts)',
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Container(
                  key: ValueKey('resp-bar-$i'),
                  margin: EdgeInsets.symmetric(
                      horizontal: days.length > 20 ? 1 : 3),
                  height: top <= 0 ? 2 : (vals[i] / top * 100).clamp(2, 100),
                  decoration: BoxDecoration(
                      color: i == days.length - 1
                          ? ink
                          : ink.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3))),
              const SizedBox(height: 4),
              if (days.length <= 14 || i % 3 == 0)
                Text('${days[i]['day']}'.substring(5),
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textMuted, fontSize: 9))
              else
                const SizedBox(height: 11),
            ]),
          )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final days =
        (_data?['series'] as List? ?? const []).whereType<Map>().toList();
    int sum(String k) =>
        days.fold<int>(0, (a, d) => a + (((d[k] as num?) ?? 0).toInt()));
    final alerts = sum('alerts');
    return SoftCard(
      key: const ValueKey('response-days-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Response time by day', style: AppTypography.titleLarge),
              for (final n in _spans)
                ChoiceChip(
                  key: ValueKey('resp-days-$n'),
                  label: Text('$n days'),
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
            'Median wait from the alert to a person acknowledging or closing it, per day (site time). Nobody is named.',
            style:
                AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        const SizedBox(height: 14),
        if (_loading && _data == null)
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
        else if (alerts == 0)
          _muted(
              'No alerts in this period, so there is no response time to show yet.',
              key: const ValueKey('resp-empty'))
        else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in responseMetrics)
              ChoiceChip(
                key: ValueKey('resp-metric-${m.key}'),
                label: Text(m.label),
                selected: _metric.key == m.key,
                onSelected: (_) => setState(() => _metric = m),
              ),
          ]),
          const SizedBox(height: 10),
          _muted(
              '$alerts alerts, ${sum('answered')} answered, ${sum('closed')} closed, ${alerts - sum('answered')} still waiting',
              key: const ValueKey('resp-summary')),
          const SizedBox(height: 12),
          _chart(days),
        ],
      ]),
    );
  }
}
