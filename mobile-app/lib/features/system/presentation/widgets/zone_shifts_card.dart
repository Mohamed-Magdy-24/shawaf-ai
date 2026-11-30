import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../services/api_service.dart';

typedef ZoneShiftsLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// Occupancy per shift: for each shift and zone, the share of the shift's time that somebody was in the zone.
/// Shifts come from the site's own settings; with none set the card says how to add them.
class ZoneShiftsCard extends StatefulWidget {
  final String? siteId;
  final ZoneShiftsLoader? loader;
  const ZoneShiftsCard({super.key, required this.siteId, this.loader});
  @override
  State<ZoneShiftsCard> createState() => _ZoneShiftsCardState();
}

class _ZoneShiftsCardState extends State<ZoneShiftsCard> {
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
  void didUpdateWidget(covariant ZoneShiftsCard old) {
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
              .getZoneShifts(id, days: _days);
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load shift occupancy.';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final shifts =
        ((_data?['shifts'] as List?) ?? const []).whereType<Map>().toList();
    return SoftCard(
      key: const ValueKey('zone-shifts-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Occupancy by shift', style: AppTypography.titleLarge),
              for (final d in _spans)
                ChoiceChip(
                  key: ValueKey('zone-shifts-$d'),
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
            'Share of each shift during which a zone had somebody in it. Zones, not individuals.',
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
                key: const ValueKey('zone-shifts-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (shifts.isEmpty)
          Text(
              'No shifts are set. An administrator can add them under Settings, Work shifts.',
              key: const ValueKey('zone-shifts-empty'),
              style:
                  AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
        else
          for (final s in shifts) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, bottom: 4),
              child: Text('${s['name']}  ·  ${s['start']} to ${s['end']}',
                  style: AppTypography.bodyMedium
                      .copyWith(fontWeight: FontWeight.w600)),
            ),
            if (((s['zones'] as List?) ?? const []).isEmpty)
              Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Text('No zones drawn yet.',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.textMuted)))
            else
              for (final z in (s['zones'] as List).whereType<Map>())
                _zoneRow(z),
          ],
      ]),
    );
  }

  Widget _zoneRow(Map z) {
    final pct = ((z['occupancy_pct'] as num?) ?? 0).toDouble();
    final mins = ((z['occupied_minutes'] as num?) ?? 0).toDouble();
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.borderline))),
      child: Row(children: [
        Expanded(
            flex: 4,
            child: Text('${z['zone_name']}',
                style: AppTypography.bodyMedium,
                maxLines: 1,
                overflow: TextOverflow.ellipsis)),
        Expanded(
            flex: 5,
            child: Padding(
                padding: const EdgeInsets.only(right: 12),
                child: ClipRRect(
                    borderRadius: AppRadius.pillAll,
                    child: LinearProgressIndicator(
                        value: (pct / 100).clamp(0, 1).toDouble(),
                        minHeight: 6,
                        color: AppColors.ink,
                        backgroundColor: AppColors.borderline)))),
        SizedBox(
            width: 120,
            child: Text(
                '${pct.toStringAsFixed(pct >= 10 ? 0 : 1)}% · ${mins.toStringAsFixed(mins >= 10 ? 0 : 1)} min',
                style: AppTypography.bodySmall,
                textAlign: TextAlign.end)),
      ]),
    );
  }
}
