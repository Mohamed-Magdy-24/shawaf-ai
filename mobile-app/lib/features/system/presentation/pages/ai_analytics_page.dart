import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/charts.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/progress_ring.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../services/api_service.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

enum _Range { today, week, month }

extension on _Range {
  String get api => switch (this) { _Range.today => 'TODAY', _Range.week => '7D', _Range.month => '30D' };
  String get label => switch (this) { _Range.today => 'Today', _Range.week => '7 days', _Range.month => '30 days' };
  String get series => switch (this) { _Range.today => 'over_time_today', _Range.week => 'over_time_7d', _Range.month => 'over_time_30d' };
}

/// Reports: line and bar charts over the stored violations, breakdown tabs and CSV export.
/// All numbers come from the analytics endpoint; empty data draws an empty state, never samples.
class AiAnalyticsPage extends StatefulWidget {
  final Map<String, dynamic>? initialData;
  const AiAnalyticsPage({super.key, this.initialData});
  @override
  State<AiAnalyticsPage> createState() => _AiAnalyticsPageState();
}

class _AiAnalyticsPageState extends State<AiAnalyticsPage> {
  _Range _range = _Range.week;
  int _tab = 0;
  bool _exporting = false, _loading = false;
  String? _error;
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    if (widget.initialData != null) {
      _data = _normalize(widget.initialData!);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _load());
    }
  }

  Map<String, dynamic> _normalize(Map<String, dynamic> res) {
    final n = Map<String, dynamic>.from(res);
    if (res['over_time'] is Map) {
      final ot = res['over_time'] as Map;
      n['over_time_today'] = ot['hourly_today'] ?? [];
      n['over_time_7d'] = ot['daily_7d'] ?? [];
      n['over_time_30d'] = ot['daily_30d'] ?? [];
    }
    return n;
  }

  String? get _siteId {
    final s = context.read<SiteCubit>().state;
    return s is SiteLoaded ? s.selectedSite.id : null;
  }

  Future<void> _load() async {
    if (widget.initialData != null) return;
    final id = _siteId;
    if (id == null) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final api = sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
      final res = await api.getAnalyticsDashboard(id, range: _range.api);
      if (mounted) setState(() { _data = _normalize(res); _loading = false; });
    } catch (e) {
      if (mounted) setState(() { _error = e.toString(); _loading = false; });
    }
  }

  Future<void> _export(String format) async {
    final s = context.read<SiteCubit>().state;
    if (s is! SiteLoaded) return;
    setState(() => _exporting = true);
    try {
      final api = sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
      final bytes = await api.downloadReportExport(s.selectedSite.id, format);
      final name = 'violations_${s.selectedSite.code.toLowerCase()}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now().toUtc())}.$format';
      await api.saveExportFile(name, bytes);
      if (mounted) AppToast.show(context, 'Saved $name (${(bytes.length / 1024).toStringAsFixed(1)} KB)');
    } catch (_) {
      if (mounted) AppToast.show(context, 'Export failed. Check your connection and permissions, then retry.', icon: Icons.error_outline);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<Map<String, dynamic>> _list(String key) => ((_data?[key] as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

  @override
  Widget build(BuildContext context) {
    if (_error != null) return ErrorStateView(errorMessage: _error!, actionLabel: 'RETRY', onRetry: _load);
    final d = _data;
    final series = _list(_range.series);
    final values = [for (final b in series) (b['count'] as num).toDouble()];
    final labels = [for (final b in series) '${b['label']}'];
    final uptime = (d?['camera_uptime_percentage'] as num?)?.toDouble();
    final byType = _list('by_type');
    final byCamera = _list('by_camera');
    final bySite = _list('by_site');
    final offenders = _list('repeat_offenders');
    final total = values.fold<double>(0, (a, b) => a + b).round();

    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= AppBreakpoints.medium;
      final pad = box.maxWidth >= AppBreakpoints.compact ? 24.0 : 14.0;
      final kpis = [
        _Kpi('Today', d?['total_today'] as int? ?? 0),
        _Kpi('Last 7 days', d?['total_week'] as int? ?? 0),
        _Kpi('Last 30 days', d?['total_month'] as int? ?? 0),
      ];
      return ListView(padding: EdgeInsets.fromLTRB(pad, 8, pad, 100), children: [
        Reveal(
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.end, spacing: 16, runSpacing: 12, children: [
            SizedBox(
              width: wide ? box.maxWidth - 2 * pad - 380 : box.maxWidth - 2 * pad,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Reports', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
                const SizedBox(height: 4),
                Text('Violations stored by the edge server, by time, type and camera.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              ]),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [
              OutlinedButton.icon(key: const Key('export-csv'), onPressed: _exporting ? null : () => _export('csv'), icon: _exporting ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.download_rounded, size: 18), label: const Text('Export CSV')),
              const SizedBox(width: 8),
              OutlinedButton.icon(key: const Key('export-xlsx'), onPressed: _exporting ? null : () => _export('xlsx'), icon: const Icon(Icons.table_chart_outlined, size: 18), label: const Text('Export Excel')),
            ]),
          ]),
        ),
        const SizedBox(height: 20),
        Reveal(
          index: 1,
          child: Wrap(spacing: 16, runSpacing: 16, children: [
            for (var i = 0; i < kpis.length; i++)
              SizedBox(
                width: wide ? (box.maxWidth - 2 * pad - 16 * 3) / 4 : (box.maxWidth - 2 * pad - 16) / 2,
                child: SoftCard(inverted: i == 0, padding: const EdgeInsets.all(22), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(kpis[i].label, style: AppTypography.bodyMedium.copyWith(color: i == 0 ? Colors.white70 : AppColors.textSecondary)),
                  const SizedBox(height: 8),
                  CountUp(value: kpis[i].value, style: AppTypography.displayLarge.copyWith(fontSize: 40, color: i == 0 ? Colors.white : AppColors.ink)),
                ])),
              ),
            SizedBox(
              width: wide ? (box.maxWidth - 2 * pad - 16 * 3) / 4 : (box.maxWidth - 2 * pad - 16) / 2,
              child: SoftCard(padding: const EdgeInsets.all(22), child: Row(children: [
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('Camera uptime', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                  const SizedBox(height: 8),
                  Text(uptime == null ? 'No data' : '${uptime.toStringAsFixed(1)}%', style: AppTypography.headlineMedium),
                ])),
                ProgressRing(value: uptime == null ? null : uptime / 100, centerText: uptime == null ? '–' : '${uptime.round()}', size: 54),
              ])),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: SoftCard(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('Violations over time', style: AppTypography.titleLarge)),
                SizedBox(width: 300, child: Segmented<_Range>(options: _Range.values, selected: _range, label: (r) => r.label, onChanged: (r) { setState(() => _range = r); _load(); })),
              ]),
              const SizedBox(height: 4),
              Text('$total in this range', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
              const SizedBox(height: 14),
              if (_loading)
                const SizedBox(height: 260, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
              else if (values.isEmpty || total == 0)
                SizedBox(height: 200, child: Center(child: Text('No violations in this range.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
              else
                LineAreaChart(key: ValueKey(_range), values: values, labels: labels),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 3,
          child: SoftCard(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: Text('Breakdown', style: AppTypography.titleLarge)),
                SizedBox(width: 380, child: Segmented<int>(options: const [0, 1, 2], selected: _tab, label: (t) => ['By type', 'By camera', 'By site'][t], onChanged: (t) => setState(() => _tab = t))),
              ]),
              const SizedBox(height: 14),
              Builder(builder: (_) {
                final rows = _tab == 0 ? byType : _tab == 1 ? byCamera : bySite;
                final nameKey = _tab == 0 ? 'type' : _tab == 1 ? 'camera_name' : 'site_name';
                if (rows.isEmpty) return SizedBox(height: 160, child: Center(child: Text('Nothing recorded yet.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))));
                return BarChartWidget(
                  key: ValueKey(_tab),
                  values: [for (final r in rows) (r['count'] as num).toDouble()],
                  labels: [for (final r in rows) '${r[nameKey]}'.replaceAll('_', ' ').toLowerCase()],
                );
              }),
            ]),
          ),
        ),
        if (offenders.isNotEmpty) ...[
          const SizedBox(height: 16),
          Reveal(
            index: 4,
            child: SoftCard(
              padding: const EdgeInsets.all(22),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Repeat offenders', style: AppTypography.titleLarge),
                const SizedBox(height: 8),
                for (final o in offenders)
                  ListTile(contentPadding: EdgeInsets.zero, title: Text('${o['person_name']}', style: AppTypography.titleSmall), subtitle: Text('${o['violation_count']} violations, ${o['violations_7d'] ?? 0} in the last 7 days', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))),
              ]),
            ),
          ),
        ],
      ]);
    });
  }
}

class _Kpi {
  final String label;
  final int value;
  _Kpi(this.label, this.value);
}
