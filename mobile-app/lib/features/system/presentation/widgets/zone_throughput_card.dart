import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef ZoneThroughputLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// "3 h 05 min", "12 min", "40 s".
String zoneDuration(num sec) {
  if (sec <= 0) return '0 min';
  if (sec < 90) return '${sec.round()} s';
  final m = (sec / 60).round();
  if (m < 60) return '$m min';
  return '${m ~/ 60} h ${(m % 60).toString().padLeft(2, '0')} min';
}

class ZoneMetric {
  final String key, label;
  const ZoneMetric(this.key, this.label);
}

const zoneMetrics = [
  ZoneMetric('visits', 'People passing'),
  ZoneMetric('occupied_seconds', 'Time occupied'),
];

/// Per zone over the last days: how many times people went in, and how long the zone was in use. Zone level only.
class ZoneThroughputCard extends StatefulWidget {
  final String? siteId;
  final ZoneThroughputLoader? loader;
  const ZoneThroughputCard({super.key, required this.siteId, this.loader});
  @override
  State<ZoneThroughputCard> createState() => _ZoneThroughputCardState();
}

class _ZoneThroughputCardState extends State<ZoneThroughputCard> {
  static const _spans = [7, 14, 30];
  int _days = 14;
  ZoneMetric _metric = zoneMetrics.first;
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
  void didUpdateWidget(covariant ZoneThroughputCard old) {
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
              '/api/v1/sites/$id/zone-throughput',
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
          _error = 'Could not load the zone throughput.';
          _loading = false;
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  double _val(Map z) => ((z[_metric.key] as num?) ?? 0).toDouble();

  String _fmt(Map z) =>
      _metric.key == 'visits' ? '${_val(z).round()}' : zoneDuration(_val(z));

  @override
  Widget build(BuildContext context) {
    final zones = (_data?['zones'] as List? ?? const [])
        .whereType<Map>()
        .toList()
      ..sort((a, b) => _val(b).compareTo(_val(a)));
    final top = zones.isEmpty ? 0.0 : _val(zones.first);
    final anyActivity = zones.any((z) =>
        ((z['visits'] as num?) ?? 0) > 0 ||
        ((z['occupied_seconds'] as num?) ?? 0) > 0);
    final ink = Theme.of(context).colorScheme.onSurface;
    return SoftCard(
      key: const ValueKey('zone-throughput-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Throughput by zone', style: AppTypography.titleLarge),
              for (final n in _spans)
                ChoiceChip(
                  key: ValueKey('zt-days-$n'),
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
            'How often people went into each drawn zone and how long it was in use. Counted per zone, never per named person.',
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
                key: const ValueKey('zt-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (zones.isEmpty)
          _muted(
              'No zones are drawn yet. Draw a zone on a camera to see its throughput.',
              key: const ValueKey('zt-no-zones'))
        else ...[
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in zoneMetrics)
              ChoiceChip(
                key: ValueKey('zt-metric-${m.key}'),
                label: Text(m.label),
                selected: _metric.key == m.key,
                onSelected: (_) => setState(() => _metric = m),
              ),
          ]),
          const SizedBox(height: 12),
          if (!anyActivity)
            _muted(
                'No one was seen in any zone in this period. Numbers appear once a camera with a zone is running.',
                key: const ValueKey('zt-empty')),
          for (var i = 0; i < zones.length; i++)
            Padding(
              key: ValueKey('zt-row-$i'),
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(children: [
                SizedBox(
                    width: 130,
                    child: Text('${zones[i]['zone_name']}',
                        overflow: TextOverflow.ellipsis,
                        style: AppTypography.bodyMedium)),
                Expanded(
                    child: LayoutBuilder(
                        builder: (_, c) => Align(
                            alignment: Alignment.centerLeft,
                            child: Container(
                                height: 10,
                                width: top <= 0
                                    ? 2
                                    : (c.maxWidth * _val(zones[i]) / top)
                                        .clamp(2, c.maxWidth),
                                decoration: BoxDecoration(
                                    color: i == 0 && top > 0
                                        ? ink
                                        : ink.withValues(alpha: 0.35),
                                    borderRadius: BorderRadius.circular(5)))))),
                const SizedBox(width: 12),
                SizedBox(
                    width: 74,
                    child: Text(_fmt(zones[i]),
                        textAlign: TextAlign.right,
                        style: AppTypography.bodyMedium)),
              ]),
            ),
          if (anyActivity) ...[
            const SizedBox(height: 6),
            _muted(
                [
                  for (final z in zones.take(3))
                    if (((z['visits'] as num?) ?? 0) > 0)
                      '${z['zone_name']}: ${z['visits']} visits, about ${zoneDuration((z['avg_visit_seconds'] as num?) ?? 0)} each'
                ].join('   '),
                key: const ValueKey('zt-avg')),
          ],
        ],
      ]),
    );
  }
}
