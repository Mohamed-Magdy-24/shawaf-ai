import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/error_message.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/charts.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/repositories/analytics_repository.dart';
import '../../domain/report_buckets.dart';
import '../widgets/heatmap_card.dart';
import '../widgets/feedback_accuracy_card.dart';
import '../widgets/gate_counts_card.dart';
import '../widgets/response_card.dart';
import '../widgets/uptime_card.dart';
import '../widgets/trends_card.dart';
import '../widgets/response_days_card.dart';
import '../widgets/zone_throughput_card.dart';
import '../widgets/zone_hours_card.dart';
import '../widgets/zone_occupancy_card.dart';
import '../widgets/zone_shifts_card.dart';

enum _Metric { all, open, resolved, identified }

extension on _Metric {
  String get label => switch (this) { _Metric.all => 'Violations', _Metric.open => 'Open', _Metric.resolved => 'Resolved', _Metric.identified => 'Identified' };
  String get api => name;
  String get noun => switch (this) { _Metric.all => 'Violations', _Metric.open => 'Open violations', _Metric.resolved => 'Resolved violations', _Metric.identified => 'Identified violations' };
}

typedef DailyLoader = Future<Map<String, dynamic>> Function(String siteId, int days, String metric);

/// Reports: violations by day, week or month, ranked peak days, comparison with the previous period,
/// and a table by type. Every number comes from the by-day analytics endpoint (day boundaries are
/// computed by the server in the site's timezone); an empty period shows an empty state, never samples.
class AiAnalyticsPage extends StatefulWidget {
  /// Test hooks: a fixed site id and a loader that replaces the HTTP call.
  final String? siteIdOverride;
  final DailyLoader? loader;
  final ZoneActivityLoader? zoneLoader;
  final ZoneHourlyLoader? hoursLoader;
  final ZoneShiftsLoader? shiftsLoader;
  final HeatmapLoader? heatLoader;
  final CameraListLoader? camerasLoader;
  final GateCountsLoader? gateLoader;
  final FeedbackSummaryLoader? feedbackLoader;
  final ResponseLoader? responseLoader;
  final UptimeLoader? uptimeLoader;
  final TrendsLoader? trendsLoader;
  final ResponseDaysLoader? responseDaysLoader;
  final ZoneThroughputLoader? zoneThroughputLoader;
  /// One of the keys in [reportSections]: the page scrolls to that card when it opens.
  final String? initialSection;
  const AiAnalyticsPage({super.key, this.initialSection, this.siteIdOverride, this.loader, this.zoneLoader, this.hoursLoader, this.shiftsLoader, this.heatLoader, this.camerasLoader, this.gateLoader, this.feedbackLoader, this.responseLoader, this.uptimeLoader, this.trendsLoader, this.responseDaysLoader, this.zoneThroughputLoader});
  @override
  State<AiAnalyticsPage> createState() => _AiAnalyticsPageState();
}

/// The cards below the violation charts, in page order: key, label shown on the jump chip.
const reportSections = <String, String>{
  'zones': 'Zone time',
  'heatmap': 'Heatmap',
  'gates': 'Gate counts',
  'response': 'Response times',
  'throughput': 'Zone throughput',
  'uptime': 'Camera uptime',
};

class _AiAnalyticsPageState extends State<AiAnalyticsPage> {
  final Map<String, GlobalKey> _sec = {for (final k in reportSections.keys) k: GlobalKey()};

  // The detail cards sit in collapsed groups, so the page stays short. Opening one builds its cards.
  final Set<String> _open = {};

  void _jump(String key) {
    if (!_open.contains(key)) setState(() => _open.add(key));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final c = _sec[key]?.currentContext;
      if (c != null) Scrollable.ensureVisible(c, duration: const Duration(milliseconds: 350), curve: Curves.easeOutCubic, alignment: 0.02);
    });
  }

  static const _sectionInfo = <String, String>{
    'zones': 'Time spent in each zone, by hour and by shift',
    'heatmap': 'Where people were seen on each camera',
    'gates': 'People counted in and out at the gates',
    'response': 'How fast violations are acknowledged and resolved',
    'throughput': 'Zone traffic and the trend over the weeks',
    'uptime': 'How long each camera was online',
  };

  /// A collapsed group: a header row that opens the cards below it.
  Widget _section(String key, List<Widget> cards) {
    final open = _open.contains(key);
    return KeyedSubtree(
      key: _sec[key],
      child: Reveal(
        index: 5,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SoftCard(
            padding: EdgeInsets.zero,
            child: InkWell(
              key: Key('section-$key'),
              borderRadius: AppRadius.cardAll,
              onTap: () => setState(() => open ? _open.remove(key) : _open.add(key)),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16),
                child: Row(children: [
                  Expanded(
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(reportSections[key]!, style: AppTypography.titleLarge),
                      const SizedBox(height: 2),
                      Text(_sectionInfo[key] ?? '', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                    ]),
                  ),
                  Icon(open ? AppIcons.collapseUp : AppIcons.expandDown, color: AppColors.textSecondary),
                ]),
              ),
            ),
          ),
          if (open) ...[
            const SizedBox(height: 16),
            // Two equal columns on a wide screen, one on a phone. Same gap everywhere.
            LayoutBuilder(builder: (context, c) {
              final two = c.maxWidth >= AppBreakpoints.shellCompact && cards.length > 1;
              final w = two ? (c.maxWidth - 16) / 2 : c.maxWidth;
              return Wrap(spacing: 16, runSpacing: 16, children: [for (final card in cards) SizedBox(width: w, child: card)]);
            }),
          ],
        ]),
      ),
    );
  }

  _Metric _metric = _Metric.all;
  ReportGroup _group = ReportGroup.week;
  int _spanIx = 1;
  bool _exporting = false, _loading = true;
  String? _error;
  Map<String, dynamic>? _data;
  DateTimeRange? _focus; // set when a week or month bar was opened into its days
  int _seq = 0;

  static const _spans = {
    ReportGroup.day: [14, 30],
    ReportGroup.week: [6, 12],
    ReportGroup.month: [6, 12],
  };

  int get _span => _spans[_group]![_spanIx];
  String _spanLabel(int i) => '${_spans[_group]![i]} ${_group.name}s';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _load();
      final want = widget.initialSection;
      if (want != null && _sec.containsKey(want)) {
        Future.delayed(const Duration(milliseconds: 600), () { if (mounted) _jump(want); });
      }
    });
  }

  @override
  void didUpdateWidget(covariant AiAnalyticsPage old) {
    super.didUpdateWidget(old);
    final want = widget.initialSection;
    if (want != null && want != old.initialSection && _sec.containsKey(want)) {
      WidgetsBinding.instance.addPostFrameCallback((_) { if (mounted) _jump(want); });
    }
  }

  String? get _siteId {
    if (widget.siteIdOverride != null) return widget.siteIdOverride;
    final s = context.read<SiteCubit>().state;
    return s is SiteLoaded ? s.selectedSite.id : null;
  }

  Future<void> _load() async {
    final id = _siteId;
    if (id == null) return;
    final seq = ++_seq;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final days = _focus != null ? reportDaysFor(ReportGroup.day, 84, DateTime.now()) : reportDaysFor(_group, _span, DateTime.now());
      final res = widget.loader != null ? await widget.loader!(id, days, _metric.api) : await sl<IAnalyticsRepository>().getDailyAnalytics(id, days: days, metric: _metric.api);
      if (mounted && seq == _seq) setState(() { _data = res; _loading = false; });
    } catch (e) {
      if (mounted && seq == _seq) setState(() { _error = errorMessage(e); _loading = false; });
    }
  }

  Future<void> _export(String format) async {
    final s = context.read<SiteCubit>().state;
    if (s is! SiteLoaded) return;
    setState(() => _exporting = true);
    try {
      final repo = sl<IAnalyticsRepository>();
      final bytes = await repo.downloadReportExport(s.selectedSite.id, format);
      final name = 'violations_${s.selectedSite.code.toLowerCase()}_${DateFormat('yyyyMMdd_HHmmss').format(DateTime.now().toUtc())}.$format';
      await repo.saveExportFile(name, bytes);
      if (mounted) AppToast.show(context, 'Saved $name (${(bytes.length / 1024).toStringAsFixed(1)} KB)');
    } catch (_) {
      if (mounted) AppToast.show(context, 'Export failed. Check your connection and permissions, then retry.', icon: AppIcons.error);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  List<Map<String, dynamic>> _list(String key) => ((_data?[key] as List?) ?? const []).whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList();

  List<ReportBucket> get _buckets {
    var days = _list('days');
    if (_focus != null) {
      final a = DateFormat('yyyy-MM-dd').format(_focus!.start), b = DateFormat('yyyy-MM-dd').format(_focus!.end);
      days = days.where((d) => '${d['date']}'.compareTo(a) >= 0 && '${d['date']}'.compareTo(b) <= 0).toList();
      return bucketDays(days, ReportGroup.day);
    }
    return bucketDays(days, _group);
  }

  void _openDay(DateTime d) => context.go('/inbox?date=${DateFormat('yyyy-MM-dd').format(d)}');

  void _barTap(List<ReportBucket> b, int i) {
    if (_focus != null || _group == ReportGroup.day) {
      _openDay(b[i].from);
    } else {
      setState(() => _focus = DateTimeRange(start: b[i].from, end: b[i].to));
      _load();
    }
  }

  String _prettyType(String t) => t.replaceAll(RegExp(r'[_.]+'), ' ').toLowerCase();

  @override
  Widget build(BuildContext context) {
    if (_error != null) return ErrorStateView(errorMessage: _error!, actionLabel: 'Try again', onRetry: _load);
    final buckets = _buckets;
    final focused = _focus != null;
    final grp = focused ? ReportGroup.day : _group;
    final peak = topBuckets(buckets, n: 1);
    final values = [for (final b in buckets) b.count.toDouble()];
    final labels = [for (final b in buckets) b.label];
    final total = buckets.fold<int>(0, (a, b) => a + b.count);
    final nBuckets = buckets.length;
    final peakB = peak.isEmpty ? null : buckets[peak.first];
    final latest = buckets.isEmpty ? null : buckets.last;
    final daysInView = _data == null ? 0 : (focused ? (_focus!.end.difference(_focus!.start).inDays + 1) : (_list('days').length));
    final avg = daysInView == 0 ? 0.0 : total / daysInView;
    final change = (_data?['change_pct'] as num?)?.toDouble();
    final prev = _data?['previous'] as Map?;
    final unit = switch (grp) { ReportGroup.day => 'day', ReportGroup.week => 'week', ReportGroup.month => 'month' };
    final tz = '${_data?['timezone'] ?? ''}';
    final byType = _list('by_type');
    final top = _list('top_days');

    return LayoutBuilder(builder: (context, box) {
      final wide = box.maxWidth >= AppBreakpoints.medium;
      final pad = box.maxWidth >= AppBreakpoints.compact ? 24.0 : 14.0;
      final inner = box.maxWidth - 2 * pad;
      final cardW = wide ? (inner - 16 * 3) / 4 : (inner - 16) / 2;
      final empty = !_loading && total == 0;

      Widget tabs() => SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: SizedBox(width: 500, child: Segmented<_Metric>(options: _Metric.values, selected: _metric, label: (m) => m.label, onChanged: (m) { setState(() => _metric = m); _load(); })),
          );
      Widget range() => Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.end, children: [
            _scroll(SizedBox(width: 270, child: Segmented<ReportGroup>(options: ReportGroup.values, selected: _group, label: (g) => g == ReportGroup.day ? 'Day' : g == ReportGroup.week ? 'Week' : 'Month', onChanged: (g) { setState(() { _group = g; _spanIx = 1; _focus = null; }); _load(); }))),
            _scroll(SizedBox(width: 310, child: Segmented<int>(options: const [0, 1], selected: _spanIx, label: _spanLabel, onChanged: (i) { setState(() { _spanIx = i; _focus = null; }); _load(); }))),
          ]);

      // Default cache extent: a 30000px extent built the whole page eagerly,
      // which is virtualization in name only.
      // ignore: deprecated_member_use
      return ListView(padding: EdgeInsets.fromLTRB(pad, 8, pad, 100), children: [
        Reveal(
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.end, spacing: 16, runSpacing: 12, children: [
            SizedBox(
              width: wide ? inner - 380 : inner,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Reports', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                const SizedBox(height: 4),
                Text('How the site\'s violations fall across the days', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              ]),
            ),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Tooltip(message: 'Plain text file (.csv). Opens in Excel, Notepad or any tool.', child: OutlinedButton.icon(key: const Key('export-csv'), onPressed: _exporting ? null : () => _export('csv'), icon: _exporting ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(AppIcons.downloadRounded, size: 18), label: const Text('Export CSV (plain text)'))),
              Tooltip(message: 'Excel workbook (.xlsx) with formatted columns.', child: OutlinedButton.icon(key: const Key('export-xlsx'), onPressed: _exporting ? null : () => _export('xlsx'), icon: const Icon(AppIcons.tableChart, size: 18), label: const Text('Export Excel (.xlsx)'))),
            ]),
          ]),
        ),
        const SizedBox(height: 14),
        Reveal(
          index: 1,
          child: wide
              ? Row(children: [tabs(), const Spacer(), range()])
              : Column(crossAxisAlignment: CrossAxisAlignment.start, children: [tabs(), const SizedBox(height: 10), range()]),
        ),
        if (focused) ...[
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: ActionChip(
              key: const Key('reports-back'),
              avatar: const Icon(AppIcons.backRounded, size: 16),
              label: Text('Days of ${DateFormat('d MMM').format(_focus!.start)} to ${DateFormat('d MMM').format(_focus!.end)}. Back to ${_group.name}s'),
              onPressed: () { setState(() => _focus = null); _load(); },
            ),
          ),
        ],
        const SizedBox(height: 16),
        Reveal(
          index: 2,
          child: Wrap(spacing: 16, runSpacing: 16, children: [
            SizedBox(width: cardW, child: SoftCard(inverted: true, padding: const EdgeInsets.all(22), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Total ${_metric.noun.toLowerCase()}', style: AppTypography.bodyMedium.copyWith(color: AppColors.onInk70)),
              const SizedBox(height: 8),
              CountUp(value: total, style: AppTypography.displayLarge.copyWith(fontSize: 40, color: AppColors.onInk)),
              const SizedBox(height: 10),
              if (focused)
                Text('$daysInView days', style: AppTypography.bodySmall.copyWith(color: AppColors.onInk70))
              else if (change != null)
                Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, children: [
                  Container(
                    key: const Key('reports-change'),
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(color: AppColors.onInk.withValues(alpha: 0.12), borderRadius: AppRadius.pillAll),
                    child: Text('${change >= 0 ? '↑' : '↓'} ${change.abs().round()}%', style: AppTypography.labelSmall.copyWith(color: AppColors.onInk)),
                  ),
                  Text('vs the ${_list('days').length} days before', style: AppTypography.bodySmall.copyWith(color: AppColors.onInk70)),
                ])
              else
                Text(prev != null && (prev['total'] as num) == 0 ? 'Nothing in the ${_list('days').length} days before' : '', style: AppTypography.bodySmall.copyWith(color: AppColors.onInk70)),
            ]))),
            _stat(cardW, 'Peak $unit', peakB == null ? '–' : '${peakB.count}', peakB?.full ?? 'No violations yet'),
            _stat(cardW, 'Latest $unit', latest == null ? '–' : '${latest.count}', latest?.full ?? 'No data'),
            _stat(cardW, 'Average per day', avg.toStringAsFixed(1), 'Across $daysInView days'),
          ]),
        ),
        const SizedBox(height: 16),
        Wrap(spacing: 16, runSpacing: 16, children: [
          SizedBox(
            width: wide ? (inner - 16) * 0.62 : inner,
            child: Reveal(index: 3, child: SoftCard(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(_metric.noun, style: AppTypography.titleLarge),
                const SizedBox(height: 4),
                Text('Counted by $unit${tz.isEmpty ? '' : ', site time ($tz)'}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 14),
                if (_loading)
                  const SizedBox(height: 260, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                else if (empty)
                  SizedBox(height: 200, child: Center(child: Text('No ${_metric.noun.toLowerCase()} in this period.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
                else
                  LineAreaChart(key: ValueKey('line-${_metric.name}-${grp.name}-$nBuckets-$total'), values: values, labels: labels),
              ]),
            )),
          ),
          SizedBox(
            width: wide ? (inner - 16) * 0.38 : inner,
            child: Reveal(index: 4, child: SoftCard(
              padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('By $unit', style: AppTypography.titleLarge),
                const SizedBox(height: 4),
                Text(grp == ReportGroup.day || focused ? 'Hover a bar to read it, click a day to open it' : 'Hover a bar to read it, click to see its days', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 14),
                if (_loading)
                  const SizedBox(height: 260, child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
                else if (empty)
                  SizedBox(height: 200, child: Center(child: Text('Nothing to chart.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
                else
                  BarChartWidget(key: ValueKey('bar-${_metric.name}-${grp.name}-$nBuckets-$total'), values: values, labels: labels, highlight: topBuckets(buckets), onTap: (i) => _barTap(buckets, i)),
              ]),
            )),
          ),
        ]),
        const SizedBox(height: 16),
        Reveal(
          index: 5,
          child: SoftCard(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Busiest days', style: AppTypography.titleLarge),
              const SizedBox(height: 4),
              Text('The days with the most violations in the period. Click one to open it.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
              const SizedBox(height: 12),
              if (top.isEmpty)
                Padding(padding: const EdgeInsets.only(bottom: 14), child: Text('No busy days: nothing was recorded in this period.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted)))
              else
                Wrap(spacing: 10, runSpacing: 10, children: [
                  for (final d in top)
                    ActionChip(
                      key: Key('top-day-${d['date']}'),
                      avatar: CircleAvatar(radius: 11, backgroundColor: AppColors.ink, child: Text('${d['rank']}', style: AppTypography.labelSmall.copyWith(color: AppColors.canvas, fontSize: 11))),
                      label: Text('${DateFormat('EEE d MMM').format(DateTime.parse('${d['date']}'))}  ·  ${d['count']}'),
                      onPressed: () => _openDay(DateTime.parse('${d['date']}')),
                    ),
                ]),
              const SizedBox(height: 14),
            ]),
          ),
        ),
        const SizedBox(height: 16),
        _section('zones', [ZoneOccupancyCard(siteId: _siteId, loader: widget.zoneLoader), ZoneHoursCard(siteId: _siteId, loader: widget.hoursLoader), ZoneShiftsCard(siteId: _siteId, loader: widget.shiftsLoader)]),
        const SizedBox(height: 12),
        _section('heatmap', [HeatmapCard(siteId: _siteId, loader: widget.heatLoader, camerasLoader: widget.camerasLoader)]),
        const SizedBox(height: 12),
        _section('gates', [GateCountsCard(siteId: _siteId, loader: widget.gateLoader, camerasLoader: widget.camerasLoader)]),
        const SizedBox(height: 12),
        _section('response', [FeedbackAccuracyCard(siteId: _siteId, loader: widget.feedbackLoader), ResponseCard(siteId: _siteId, loader: widget.responseLoader), ResponseDaysCard(siteId: _siteId, loader: widget.responseDaysLoader)]),
        const SizedBox(height: 12),
        _section('throughput', [ZoneThroughputCard(siteId: _siteId, loader: widget.zoneThroughputLoader), TrendsCard(siteId: _siteId, loader: widget.trendsLoader)]),
        const SizedBox(height: 12),
        _section('uptime', [UptimeCard(siteId: _siteId, loader: widget.uptimeLoader)]),
        const SizedBox(height: 16),
        Reveal(
          index: 6,
          child: SoftCard(
            padding: const EdgeInsets.fromLTRB(22, 20, 22, 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Violations by type', style: AppTypography.titleLarge),
              const SizedBox(height: 4),
              Text('Share of the period, and how many were resolved', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
              const SizedBox(height: 14),
              if (byType.isEmpty)
                Padding(padding: const EdgeInsets.only(bottom: 10), child: Text('Nothing recorded in this period.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted)))
              else ...[
                _typeRow(wide, header: true),
                for (final r in byType) _typeRow(wide, row: r, grand: byType.fold<int>(0, (a, b) => a + (b['count'] as num).toInt())),
              ],
            ]),
          ),
        ),
      ]);
    });
  }

  Widget _scroll(Widget child) => ConstrainedBox(constraints: const BoxConstraints(maxWidth: 360), child: SingleChildScrollView(scrollDirection: Axis.horizontal, child: child));

  Widget _stat(double w, String title, String value, String sub) => SizedBox(
        width: w,
        child: SoftCard(padding: const EdgeInsets.all(22), child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: 8),
          Text(value, style: AppTypography.displayLarge.copyWith(fontSize: 40)),
          const SizedBox(height: 10),
          Text(sub, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted), maxLines: 1, overflow: TextOverflow.ellipsis),
        ])),
      );

  Widget _typeRow(bool wide, {bool header = false, Map<String, dynamic>? row, int grand = 1}) {
    final style = header ? AppTypography.bodySmall.copyWith(color: AppColors.textMuted) : AppTypography.bodyMedium;
    final count = row == null ? 0 : (row['count'] as num).toInt();
    final resolved = row == null ? 0 : (row['resolved'] as num).toInt();
    final share = grand == 0 ? 0.0 : count / grand;
    final doneShare = count == 0 ? 0.0 : resolved / count;
    final last = row?['last_at'] == null ? '–' : DateFormat('d MMM, HH:mm').format(DateTime.parse('${row!['last_at']}'));
    Widget bar(double v) => ClipRRect(borderRadius: AppRadius.pillAll, child: LinearProgressIndicator(value: v, minHeight: 6, color: AppColors.ink, backgroundColor: AppColors.borderline));
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: AppColors.borderline))),
      child: Row(children: [
        Expanded(flex: 4, child: Text(header ? 'Type' : _prettyType('${row!['type']}'), style: style, maxLines: 1, overflow: TextOverflow.ellipsis)),
        if (wide) Expanded(flex: 4, child: header ? Text('Share', style: style) : Padding(padding: const EdgeInsets.only(right: 24), child: Row(children: [Expanded(child: bar(share)), const SizedBox(width: 10), SizedBox(width: 40, child: Text('${(share * 100).round()}%', style: style))]))),
        Expanded(flex: 2, child: Text(header ? 'Count' : '$count', style: style)),
        Expanded(flex: wide ? 4 : 3, child: header ? Text('Resolved', style: style) : Padding(padding: const EdgeInsets.only(right: 16), child: Row(children: [Expanded(child: bar(doneShare)), const SizedBox(width: 10), SizedBox(width: 40, child: Text('${(doneShare * 100).round()}%', style: style))]))),
        if (wide) Expanded(flex: 3, child: Text(header ? 'Last seen' : last, style: style, textAlign: TextAlign.end)),
      ]),
    );
  }
}
