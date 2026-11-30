import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

typedef UptimeLoader = Future<Map<String, dynamic>> Function(
    String siteId, int days);

/// "99.2%". One decimal, never rounded up to 100 while a step is missing.
String formatUptime(num pct) {
  final v = pct.toDouble();
  if (v >= 100) return '100%';
  final floored = (v * 10).floorToDouble() / 10;
  return '${floored.toStringAsFixed(1)}%';
}

/// How much of the time each camera was sending heartbeats. Counted in 5-minute steps from the first heartbeat on record.
class UptimeCard extends StatefulWidget {
  final String? siteId;
  final UptimeLoader? loader;
  const UptimeCard({super.key, required this.siteId, this.loader});
  @override
  State<UptimeCard> createState() => _UptimeCardState();
}

class _UptimeCardState extends State<UptimeCard> {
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
  void didUpdateWidget(covariant UptimeCard old) {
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
              '/api/v1/sites/$id/camera-uptime',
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
          _error = 'Could not load camera uptime.';
          _loading = false;
        });
      }
    }
  }

  Widget _muted(String t, {Key? key}) => Text(t,
      key: key,
      style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted));

  Widget _row(Map c) {
    final pct = ((c['uptime_pct'] as num?) ?? 0).toDouble();
    return Padding(
      key: ValueKey('uptime-cam-${c['camera_id']}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Expanded(
            flex: 3,
            child: Text('${c['camera_id']}', style: AppTypography.bodyMedium)),
        Expanded(
            flex: 5,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: LinearProgressIndicator(
                value: (pct / 100).clamp(0.0, 1.0),
                minHeight: 8,
                backgroundColor: AppColors.textMuted.withValues(alpha: 0.18),
                color: Theme.of(context).colorScheme.onSurface,
              ),
            )),
        const SizedBox(width: 12),
        SizedBox(
            width: 56,
            child: Text(formatUptime(pct),
                textAlign: TextAlign.right, style: AppTypography.bodyMedium)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    final cams = (d?['cameras'] as List? ?? const []).whereType<Map>().toList();
    return SoftCard(
      key: const ValueKey('uptime-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Camera uptime', style: AppTypography.titleLarge),
              for (final n in _spans)
                ChoiceChip(
                  key: ValueKey('uptime-days-$n'),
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
            'Share of time each camera was alive, counted from its first heartbeat. A camera you stopped on purpose counts as down.',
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
                key: const ValueKey('uptime-retry'),
                onPressed: _load,
                child: const Text('Try again')),
          ])
        else if (cams.isEmpty)
          _muted(
              'No heartbeat has been recorded yet. Uptime appears once a camera is running.',
              key: const ValueKey('uptime-empty'))
        else
          for (final c in cams) _row(c),
      ]),
    );
  }
}
