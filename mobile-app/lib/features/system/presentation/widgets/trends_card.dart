import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../services/api_service.dart';

typedef TrendsLoader = Future<Map<String, dynamic>> Function(
    String siteId, int weeks);
typedef TrendsExporter = Future<String> Function(String siteId, int weeks);

/// One chartable weekly number.
class TrendMetric {
  final String key, label, unit;
  final bool lowerIsBetter;
  const TrendMetric(this.key, this.label, this.unit,
      {this.lowerIsBetter = false});
}

const trendMetrics = [
  TrendMetric('alerts', 'Alerts', '', lowerIsBetter: true),
  TrendMetric('median_response_sec', 'Time to first answer', 'min',
      lowerIsBetter: true),
  TrendMetric('safety_signals', 'Safety signals', '', lowerIsBetter: true),
  TrendMetric('occupied_person_hours', 'Time in zones', 'h'),
  TrendMetric('gate_in', 'Gate in', ''),
];

double trendValue(Map week, TrendMetric m) {
  final v = ((week[m.key] as num?) ?? 0).toDouble();
  return m.key == 'median_response_sec' ? v / 60 : v;
}

/// "up 12%", "down 5%", "same", or null when last week had nothing to compare to.
String? weekOverWeek(double now, double before) {
  if (before <= 0) return null;
  final pct = ((now - before) / before * 100).round();
  if (pct == 0) return 'same as last week';
  return '${pct > 0 ? 'up' : 'down'} ${pct.abs()}% on last week';
}

String trendNumber(double v, TrendMetric m) {
  final t = m.key == 'alerts' || m.key == 'safety_signals' || m.key == 'gate_in'
      ? v.round().toString()
      : v.toStringAsFixed(1);
  return m.unit.isEmpty ? t : '$t ${m.unit}';
}

/// Week by week site numbers and the change on last week. Site level only, never per person. Exports the same rows as CSV.
class TrendsCard extends StatefulWidget {
  final String? siteId;
  final TrendsLoader? loader;
  final TrendsExporter? exporter;
  const TrendsCard(
      {super.key, required this.siteId, this.loader, this.exporter});
  @override
  State<TrendsCard> createState() => _TrendsCardState();
}

class _TrendsCardState extends State<TrendsCard> {
  static const _spans = [4, 8, 12];
  int _weeks = 8;
  TrendMetric _metric = trendMetrics.first;
  bool _loading = true, _exporting = false;
  String? _error;
  Map<String, dynamic>? _data;
  int _seq = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant TrendsCard old) {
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
          ? await widget.loader!(id, _weeks)
          : Map<String, dynamic>.from(await sl<IApiClient>().get(
              '/api/v1/sites/$id/trends',
              queryParams: {'weeks': '$_weeks'}) as Map);
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load the weekly trends.';
          _loading = false;
        });
      }
    }
  }

  Future<void> _export() async {
    final id = widget.siteId;
    if (id == null) return;
    setState(() => _exporting = true);
    try {
      String name;
      if (widget.exporter != null) {
        name = await widget.exporter!(id, _weeks);
      } else {
        final api =
            sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
        final bytes = await api.downloadTrendsExport(id, _weeks);
        name =
            'weekly_trends_${DateTime.now().toUtc().millisecondsSinceEpoch}.csv';
        await api.saveExportFile(name, bytes);
      }
      if (mounted) AppToast.show(context, 'Saved $name');
    } catch (_) {
      if (mounted) {
        AppToast.show(context,
            'Export failed. Check your connection and permissions, then retry.',
            icon: Icons.error_outline);
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  Widget _chart(List<Map> weeks) {
    final vals = [for (final w in weeks) trendValue(w, _metric)];
    final top = vals.fold<double>(0, (a, b) => b > a ? b : a);
    final ink = Theme.of(context).colorScheme.onSurface;
    return SizedBox(
      height: 120,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (var i = 0; i < weeks.length; i++)
          Expanded(
              child: Tooltip(
            message:
                'Week of ${weeks[i]['week_start']}: ${trendNumber(vals[i], _metric)}',
            child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
              Container(
                  key: ValueKey('trend-bar-$i'),
                  margin: const EdgeInsets.symmetric(horizontal: 4),
                  height: top <= 0 ? 2 : (vals[i] / top * 96).clamp(2, 96),
                  decoration: BoxDecoration(
                      color: i == weeks.length - 1
                          ? ink
                          : ink.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3))),
              const SizedBox(height: 4),
              Text('${weeks[i]['week_start']}'.substring(5),
                  style: AppTypography.bodySmall
                      .copyWith(color: AppColors.textMuted, fontSize: 10)),
            ]),
          )),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final weeks =
        (_data?['weeks'] as List? ?? const []).whereType<Map>().toList();
    final hasAny =
        weeks.any((w) => trendMetrics.any((m) => trendValue(w, m) > 0));
    return SoftCard(
      key: const ValueKey('trends-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Week by week', style: AppTypography.titleLarge),
              for (final n in _spans)
                ChoiceChip(
                  key: ValueKey('trend-weeks-$n'),
                  label: Text('$n weeks'),
                  selected: _weeks == n,
                  onSelected: (_) {
                    if (_weeks == n) return;
                    setState(() => _weeks = n);
                    _load();
                  },
                ),
              OutlinedButton.icon(
                key: const ValueKey('trend-export'),
                onPressed: _exporting ? null : _export,
                icon: _exporting
                    ? const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.download_rounded, size: 18),
                label: const Text('Export CSV'),
              ),
            ]),
        const SizedBox(height: 4),
        Text(
            'Site-wide numbers per week (Monday to Sunday, site time). Nothing here is counted per named person.',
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
                key: const ValueKey('trend-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (weeks.length < 2 || !hasAny)
          _muted(
              'Nothing to compare yet. Weekly numbers appear as alerts, zone time and gate counts are recorded.',
              key: const ValueKey('trend-empty'))
        else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in trendMetrics)
              ChoiceChip(
                key: ValueKey('trend-metric-${m.key}'),
                label: Text(m.label),
                selected: _metric.key == m.key,
                onSelected: (_) => setState(() => _metric = m),
              ),
          ]),
          const SizedBox(height: 12),
          Builder(builder: (_) {
            final now = trendValue(weeks.last, _metric);
            final before = trendValue(weeks[weeks.length - 2], _metric);
            final delta = weekOverWeek(now, before);
            return Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              Text(trendNumber(now, _metric),
                  key: const ValueKey('trend-now'),
                  style: AppTypography.titleLarge),
              const SizedBox(width: 10),
              Flexible(
                  child: _muted(
                      delta == null
                          ? 'this week (nothing last week to compare)'
                          : 'this week, $delta',
                      key: const ValueKey('trend-delta'))),
            ]);
          }),
          const SizedBox(height: 12),
          _chart(weeks),
        ],
      ]),
    );
  }
}
