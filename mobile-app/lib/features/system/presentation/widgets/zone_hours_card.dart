import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/charts.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../services/api_service.dart';

typedef ZoneHourlyLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// Busiest hours: how many minutes the zones were occupied in each hour of the day (site-local time),
/// summed over the chosen days. A real chart from stored occupancy; with nothing stored it says so.
class ZoneHoursCard extends StatefulWidget {
  final String? siteId;
  final ZoneHourlyLoader? loader;
  const ZoneHoursCard({super.key, required this.siteId, this.loader});
  @override
  State<ZoneHoursCard> createState() => _ZoneHoursCardState();
}

class _ZoneHoursCardState extends State<ZoneHoursCard> {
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
  void didUpdateWidget(covariant ZoneHoursCard old) {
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
          : await (sl.isRegistered<ApiService>()
                  ? sl<ApiService>()
                  : ApiService())
              .getZoneHourly(id, days: _days);
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load busiest hours.';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final hours =
        ((_data?['hours'] as List?) ?? const []).whereType<Map>().toList();
    final values = [
      for (final h in hours) ((h['occupied_minutes'] as num?) ?? 0).toDouble()
    ];
    final total = values.fold<double>(0, (a, b) => a + b);
    var peak = -1;
    for (var i = 0; i < values.length; i++) {
      if (values[i] > 0 && (peak < 0 || values[i] > values[peak])) peak = i;
    }
    String hh(int h) => '${h.toString().padLeft(2, '0')}:00';
    return SoftCard(
      key: const ValueKey('zone-hours-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Busiest hours', style: AppTypography.titleLarge),
              for (final d in _spans)
                ChoiceChip(
                  key: ValueKey('zone-hours-$d'),
                  label: Text(d == 1 ? 'Last 24 h' : '$d days'),
                  selected: _days == d,
                  onSelected: (_) {
                    if (_days == d) return;
                    setState(() => _days = d);
                    _load();
                  },
                ),
            ]),
        const SizedBox(height: 4),
        Text(
            peak < 0
                ? 'Minutes the zones were occupied, by hour of the day.'
                : 'Peak hour ${hh(peak)}, ${values[peak].toStringAsFixed(values[peak] >= 10 ? 0 : 1)} min occupied. Times are site local${_data?['timezone'] != null ? ' (${_data!['timezone']})' : ''}.',
            key: const ValueKey('zone-hours-sub'),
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
            Expanded(
                child: Text(_error!,
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textMuted))),
            TextButton(
                key: const ValueKey('zone-hours-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (total <= 0)
          Text('No zone activity recorded in this period yet.',
              key: const ValueKey('zone-hours-empty'),
              style:
                  AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
        else
          BarChartWidget(
            key: ValueKey('zone-hours-chart-$_days-${total.round()}'),
            values: values,
            labels: [
              for (var i = 0; i < values.length; i++)
                i.toString().padLeft(2, '0')
            ],
            highlight: {peak},
            height: 220,
          ),
      ]),
    );
  }
}
