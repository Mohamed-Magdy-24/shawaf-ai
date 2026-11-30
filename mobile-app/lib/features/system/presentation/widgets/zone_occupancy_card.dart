import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../services/api_service.dart';

typedef ZoneActivityLoader = Future<Map<String, dynamic>> Function(
    String siteId, String window);

/// mm:ss under an hour, otherwise "2h 05m". Used for occupied time and average time in a zone.
String formatSpan(num seconds) {
  final s = seconds.isNaN || seconds < 0 ? 0 : seconds.round();
  if (s < 3600) {
    return '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
  }
  return '${s ~/ 3600}h ${((s % 3600) ~/ 60).toString().padLeft(2, '0')}m';
}

/// Zone occupancy: for every zone of the site, how long somebody was inside it, how often people came in
/// and how long they stayed. Zone level only: it never lists who was there. Numbers come from the worker's
/// real tracks through the server; a zone nobody entered shows zeros, and a site with no zone says so.
class ZoneOccupancyCard extends StatefulWidget {
  final String? siteId;
  final ZoneActivityLoader? loader;
  const ZoneOccupancyCard({super.key, required this.siteId, this.loader});
  @override
  State<ZoneOccupancyCard> createState() => _ZoneOccupancyCardState();
}

class _ZoneOccupancyCardState extends State<ZoneOccupancyCard> {
  static const _windows = {
    'today': 'Today',
    '24h': 'Last 24 h',
    '7d': 'Last 7 days'
  };
  String _window = 'today';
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
  void didUpdateWidget(covariant ZoneOccupancyCard old) {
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
          ? await widget.loader!(id, _window)
          : await (sl.isRegistered<ApiService>()
                  ? sl<ApiService>()
                  : ApiService())
              .getZoneActivity(id, window: _window);
      if (mounted && seq == _seq) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (_) {
      if (mounted && seq == _seq) {
        setState(() {
          _error = 'Could not load zone occupancy.';
          _loading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final zones =
        ((_data?['zones'] as List?) ?? const []).whereType<Map>().toList();
    return SoftCard(
      key: const ValueKey('zone-occupancy-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Zone occupancy', style: AppTypography.titleLarge),
              for (final e in _windows.entries)
                ChoiceChip(
                  key: ValueKey('zone-window-${e.key}'),
                  label: Text(e.value),
                  selected: _window == e.key,
                  onSelected: (_) {
                    if (_window == e.key) return;
                    setState(() => _window = e.key);
                    _load();
                  },
                ),
            ]),
        const SizedBox(height: 4),
        Text(
            'How long each zone was occupied, how often people came in and how long they stayed. Zones, not individuals.',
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
                key: const ValueKey('zone-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (zones.isEmpty)
          Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Text(
                  'No zone is drawn yet. Draw one on a camera and its occupancy will appear here.',
                  key: const ValueKey('zone-empty'),
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textMuted)))
        else ...[
          _row(header: true),
          for (final z in zones) _row(z: z),
        ],
      ]),
    );
  }

  Widget _row({bool header = false, Map? z}) {
    final style = header
        ? AppTypography.bodySmall.copyWith(color: AppColors.textMuted)
        : AppTypography.bodyMedium;
    num n(String k) => (z?[k] as num?) ?? 0;
    Widget cell(int flex, String t, {bool end = false}) => Expanded(
        flex: flex,
        child: Text(t,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: end ? TextAlign.end : TextAlign.start));
    final pct = n('occupancy_pct');
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
          border: Border(top: BorderSide(color: AppColors.borderline))),
      child: Row(children: [
        cell(4, header ? 'Zone' : '${z!['zone_name']}'),
        Expanded(
            flex: 4,
            child: header
                ? Text('Occupied', style: style)
                : Padding(
                    padding: const EdgeInsets.only(right: 12),
                    child: Row(children: [
                      Expanded(
                          child: ClipRRect(
                              borderRadius: AppRadius.pillAll,
                              child: LinearProgressIndicator(
                                  value: (pct / 100).clamp(0, 1).toDouble(),
                                  minHeight: 6,
                                  color: AppColors.ink,
                                  backgroundColor: AppColors.borderline))),
                      const SizedBox(width: 8),
                      Text(
                          '${formatSpan(n('occupied_seconds'))} · ${pct.toStringAsFixed(pct >= 10 ? 0 : 1)}%',
                          style: style),
                    ]))),
        cell(2, header ? 'Visits' : '${n('visits').toInt()}'),
        cell(
            2,
            header
                ? 'Avg stay'
                : (n('visits') == 0
                    ? '–'
                    : formatSpan(n('avg_dwell_seconds')))),
      ]),
    );
  }
}
