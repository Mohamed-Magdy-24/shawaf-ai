import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../services/api_service.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

/// Analytics & Safety Intelligence Page: Light, dense B2B SaaS planner design.
/// - 4-card KPI strip with first card dark inverted (#1C1D1F) with sparkline.
/// - Donut / radial breakdown of violations by type.
/// - Incident velocity over time chart with pill range switcher.
/// - Distribution tables (cameras, sites, repeat offenders) with light styled rows and pills.
class AiAnalyticsPage extends StatefulWidget {
  final Map<String, dynamic>? initialData;

  const AiAnalyticsPage({super.key, this.initialData});

  @override
  State<AiAnalyticsPage> createState() => _AiAnalyticsPageState();
}

class _AiAnalyticsPageState extends State<AiAnalyticsPage> {
  String _selectedRange = '7D'; // 'TODAY', '7D', '30D', 'CUSTOM'
  bool _isExporting = false;
  bool _isLoading = false;
  String? _errorMessage;

  Map<String, dynamic>? _data;

  static Map<String, dynamic> _emptyDashboardData() {
    return {
      'total_today': 0,
      'total_week': 0,
      'total_month': 0,
      'camera_uptime_percentage': null,
      'by_type': <Map<String, dynamic>>[],
      'by_camera': <Map<String, dynamic>>[],
      'by_site': <Map<String, dynamic>>[],
      'over_time_today': <Map<String, dynamic>>[],
      'over_time_7d': <Map<String, dynamic>>[],
      'over_time_30d': <Map<String, dynamic>>[],
      'over_time_custom': <Map<String, dynamic>>[],
      'repeat_offenders': <Map<String, dynamic>>[],
    };
  }

  Map<String, dynamic> get data => _data ?? _emptyDashboardData();

  @override
  void initState() {
    super.initState();
    if (widget.initialData != null) {
      _data = _normalize(widget.initialData!);
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _loadLiveAnalytics();
      });
    }
  }

  Map<String, dynamic> _normalize(Map<String, dynamic> res) {
    final normalized = Map<String, dynamic>.from(res);
    if (res['over_time'] is Map) {
      final ot = res['over_time'] as Map;
      normalized['over_time_today'] = ot['hourly_today'] ?? [];
      normalized['over_time_7d'] = ot['daily_7d'] ?? [];
      normalized['over_time_30d'] = ot['daily_30d'] ?? [];
      normalized['over_time_custom'] = ot['custom'] ?? [];
    }
    return normalized;
  }

  Future<void> _loadLiveAnalytics() async {
    if (widget.initialData != null) return;
    String siteId = '';
    try {
      final siteState = context.read<SiteCubit>().state;
      if (siteState is SiteLoaded) {
        siteId = siteState.selectedSite.id;
      }
    } catch (_) {}

    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final apiService = sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
      final res = await apiService.getAnalyticsDashboard(siteId, range: _selectedRange);
      if (mounted) {
        final normalized = _normalize(res);
        setState(() {
          _data = normalized;
          _isLoading = false;
        });
      }
    } catch (err) {
      if (mounted) {
        setState(() {
          _errorMessage = err.toString();
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _triggerExport(String format) async {
    setState(() => _isExporting = true);
    String siteId = '';
    String siteCode = 'authorized_sites';
    try {
      final siteState = context.read<SiteCubit>().state;
      if (siteState is SiteLoaded) {
        siteId = siteState.selectedSite.id;
        siteCode = siteState.selectedSite.code;
      }
    } catch (_) {}

    try {
      final apiService = sl.isRegistered<ApiService>() ? sl<ApiService>() : ApiService();
      final bytes = await apiService.downloadReportExport(siteId, format);
      final filename = 'violations_export_${siteCode.toLowerCase()}_${DateFormat("yyyyMMdd_HHmmss").format(DateTime.now().toUtc())}.$format';
      final savedPath = await apiService.saveExportFile(filename, bytes);

      if (mounted) {
        setState(() => _isExporting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle_outline, color: AppColors.emerald, size: 20),
                AppSpacing.hGap12,
                Expanded(
                  child: Text(
                    'Export downloaded (${(bytes.length / 1024).toStringAsFixed(1)} KB): $savedPath',
                    style: AppTypography.bodySmall.copyWith(color: Colors.white),
                  ),
                ),
              ],
            ),
            backgroundColor: AppColors.primary,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isExporting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Export failed. Check your connection and permissions, then retry.'),
            backgroundColor: AppColors.crimson,
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.canvas,
        body: Center(
          child: CircularProgressIndicator(color: AppColors.primary),
        ),
      );
    }

    if (_errorMessage != null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        body: ErrorStateView(
          errorMessage: _errorMessage!,
          actionLabel: 'RETRY',
          onRetry: _loadLiveAnalytics,
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.canvas,
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(),
            AppSpacing.vGap20,
            _buildSummaryKpiStrip(),
            AppSpacing.vGap20,
            _buildViolationTypesAndTrends(),
            AppSpacing.vGap20,
            _buildRepeatOffendersSection(),
            AppSpacing.vGap20,
            _buildCameraAndSiteDistribution(),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 10,
                runSpacing: 6,
                children: [
                  const Text('Analytics & Safety Intelligence', style: AppTypography.titleLarge),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.successGlow,
                      borderRadius: AppSpacing.roundedFull,
                      border: Border.all(color: AppColors.successSoft),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 6,
                          height: 6,
                          decoration: const BoxDecoration(
                            color: AppColors.emerald,
                            shape: BoxShape.circle,
                          ),
                        ),
                        AppSpacing.hGap6,
                        Text(
                          'POSTGRESQL LIVE AGGREGATION',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            fontSize: 9.5,
                            color: AppColors.emerald,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'Database-computed safety compliance metrics, normalized violation ratios, and repeat offender intelligence.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap16,
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.download, size: 14, color: AppColors.textPrimary),
              label: const Text('EXPORT CSV', style: AppTypography.tabularMonoSmall),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.textPrimary,
                backgroundColor: AppColors.surface,
                side: const BorderSide(color: AppColors.border),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
              ),
              onPressed: _isExporting ? null : () => _triggerExport('csv'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.table_view, size: 14, color: Colors.white),
              label: const Text('EXPORT POWER BI', style: AppTypography.tabularMonoSmall),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.primary,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
              ),
              onPressed: _isExporting ? null : () => _triggerExport('xlsx'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildSummaryKpiStrip() {
    final totalToday = data['total_today'] as int? ?? 0;
    final totalWeek = data['total_week'] as int? ?? 0;
    final totalMonth = data['total_month'] as int? ?? 0;
    final uptime = (data['camera_uptime_percentage'] as num?)?.toDouble();

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 800;
        return GridView.count(
          crossAxisCount: isWide ? 4 : 2,
          crossAxisSpacing: 12,
          mainAxisSpacing: 12,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          childAspectRatio: isWide ? 2.4 : 1.7,
          children: [
            // Card 1: Inverted dark charcoal card (#1C1D1F) with sparkline
            KpiCardWidget(
              title: 'Violations Today',
              value: '$totalToday',
              subtitle: '00:00 - NOW UTC',
              subtitleColor: AppColors.mintOnDark,
              isDark: true,
              sparkline: MiniSparkline(
                data: ((data['over_time_today'] as List?) ?? [])
                    .map((bucket) => (bucket['count'] as num).toDouble()).toList(),
                lineColor: AppColors.mintOnDark,
              ),
            ),
            // Card 2: Pale white card
            KpiCardWidget(
              title: 'This Week',
              value: '$totalWeek',
              subtitle: 'LAST 7 DAYS',
              subtitleColor: AppColors.amber,
            ),
            // Card 3: Pale white card
            KpiCardWidget(
              title: 'This Month',
              value: '$totalMonth',
              subtitle: 'LAST 30 DAYS',
              subtitleColor: AppColors.cobalt,
            ),
            // Card 4: Pale white card
            KpiCardWidget(
              title: 'Cameras Online',
              value: uptime == null ? 'Unknown' : '${uptime.toStringAsFixed(1)}%',
              valueColor: AppColors.emerald,
              subtitle: 'LATEST HEARTBEATS',
              subtitleColor: AppColors.emerald,
            ),
          ],
        );
      },
    );
  }

  Widget _buildViolationTypesAndTrends() {
    final types = (data['by_type'] as List<dynamic>? ?? []);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 900;
        return isWide
            ? Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(flex: 3, child: _buildDonutBreakdownCard(types)),
                  AppSpacing.hGap16,
                  Expanded(flex: 2, child: _buildVelocityTrendCard()),
                ],
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildDonutBreakdownCard(types),
                  AppSpacing.vGap16,
                  _buildVelocityTrendCard(),
                ],
              );
      },
    );
  }

  Widget _buildDonutBreakdownCard(List<dynamic> types) {
    int totalCount = 0;
    for (final t in types) {
      totalCount += (t['count'] as int? ?? 0);
    }

    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Expanded(
                child: Text('Violations by Classification (Radial Breakdown)', style: AppTypography.titleMedium),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.elevated,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Text(
                  '100.0% NORMALIZED',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    fontSize: 9.5,
                    color: AppColors.emerald,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap20,
          // Donut chart with legend side by side
          LayoutBuilder(
            builder: (context, constraints) {
              final isStacked = constraints.maxWidth < 420;
              return isStacked
                  ? Column(
                      children: [
                        _buildDonutChart(types, totalCount),
                        AppSpacing.vGap16,
                        _buildDonutLegend(types),
                      ],
                    )
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        _buildDonutChart(types, totalCount),
                        AppSpacing.hGap20,
                        Expanded(child: _buildDonutLegend(types)),
                      ],
                    );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildDonutChart(List<dynamic> types, int totalCount) {
    return SizedBox(
      width: 150,
      height: 150,
      child: Stack(
        alignment: Alignment.center,
        children: [
          CustomPaint(
            size: const Size(150, 150),
            painter: _DonutChartPainter(types: types),
          ),
          Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '$totalCount',
                style: const TextStyle(
                  fontFamily: 'JetBrains Mono',
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
              const Text(
                'INCIDENTS',
                style: TextStyle(
                  fontFamily: 'JetBrains Mono',
                  fontSize: 8.5,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 0.5,
                  color: AppColors.textMuted,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildDonutLegend(List<dynamic> types) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: types.map((t) {
        final name = (t['type'] as String).replaceAll('_', ' ');
        final count = t['count'] as int;
        final pct = (t['percentage'] as num).toDouble();
        final color = t['color'] as Color? ?? AppColors.cobalt;

        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 4.0),
          child: Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: color,
                  shape: BoxShape.circle,
                ),
              ),
              AppSpacing.hGap8,
              Expanded(
                child: Text(
                  name,
                  style: AppTypography.bodySmall.copyWith(
                    fontWeight: FontWeight.w500,
                    fontSize: 11.5,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Text(
                '$count',
                style: AppTypography.tabularMonoSmall.copyWith(
                  fontWeight: FontWeight.bold,
                  fontSize: 11,
                ),
              ),
              AppSpacing.hGap8,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Text(
                  '${pct.toStringAsFixed(1)}%',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    fontSize: 9.5,
                    color: AppColors.textSecondary,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );
  }

  Widget _buildVelocityTrendCard() {
    List<dynamic> currentData;
    switch (_selectedRange) {
      case 'TODAY':
        currentData = data['over_time_today'] as List<dynamic>;
        break;
      case '30D':
        currentData = data['over_time_30d'] as List<dynamic>;
        break;
      case 'CUSTOM':
        currentData = data['over_time_custom'] as List<dynamic>;
        break;
      case '7D':
      default:
        currentData = data['over_time_7d'] as List<dynamic>;
        break;
    }

    final maxVal = currentData.map((e) => e['count'] as int).fold(0, (a, b) => a > b ? a : b);
    final effectiveMax = maxVal == 0 ? 1 : maxVal;

    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              const Expanded(
                child: Text('Incident Velocity Over Time', style: AppTypography.titleMedium),
              ),
              // Range pills
              Row(
                children: ['TODAY', '7D', '30D'].map((r) {
                  final isSel = _selectedRange == r;
                  return Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: Material(
                      color: Colors.transparent,
                      child: InkWell(
                        onTap: () => setState(() => _selectedRange = r),
                        borderRadius: AppSpacing.roundedFull,
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: isSel ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                            borderRadius: AppSpacing.roundedFull,
                            border: Border.all(
                              color: isSel ? AppColors.pillActiveBg : AppColors.border,
                            ),
                          ),
                          child: Text(
                            r,
                            style: AppTypography.tabularMonoSmall.copyWith(
                              fontSize: 9.5,
                              color: isSel ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                              fontWeight: isSel ? FontWeight.bold : FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
          AppSpacing.vGap24,
          // Bar Chart
          SizedBox(
            height: 140,
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: currentData.map((d) {
                final label = d['label'] as String;
                final count = d['count'] as int;
                final heightFraction = (count / effectiveMax).clamp(0.06, 1.0);

                return Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 3),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        Text(
                          '$count',
                          style: TextStyle(
                            fontFamily: 'JetBrains Mono',
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                            color: count > 0 ? AppColors.textPrimary : AppColors.dim,
                          ),
                        ),
                        AppSpacing.vGap4,
                        Container(
                          height: 100 * heightFraction,
                          decoration: BoxDecoration(
                            color: count > 8
                                ? AppColors.sev1Red
                                : (count > 4 ? AppColors.primary : AppColors.borderStrong),
                            borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
                          ),
                        ),
                        AppSpacing.vGap6,
                        Text(
                          label,
                          style: const TextStyle(
                            fontFamily: 'JetBrains Mono',
                            fontSize: 9,
                            color: AppColors.textMuted,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ),
                  ),
                );
              }).toList(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRepeatOffendersSection() {
    final offenders = (data['repeat_offenders'] as List<dynamic>? ?? []);

    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Repeat Safety Offenders (more than ${(data['repeat_offender_rule']?['threshold']) ?? '?'} in ${(data['repeat_offender_rule']?['window_days']) ?? '?'} days)', style: AppTypography.titleMedium),
                    AppSpacing.vGap4,
                    Text(
                      'Identified workers accumulating recurring protocol violations requiring proactive workplace retraining.',
                      style: AppTypography.bodySmall,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: const BoxDecoration(
                  color: AppColors.pillActiveBg,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Text(
                  'MANDATORY AUDIT',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.pillActiveFg,
                    fontSize: 9.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap16,
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: offenders.length,
            separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.borderline),
            itemBuilder: (context, index) {
              final o = offenders[index];
              final isRepeat = o['is_repeat_offender'] as bool;
              final personId = o['person_id'] as String;
              final personName = o['person_name'] as String;
              final dept = (o['department'] as String?)?.trim().isNotEmpty == true ? o['department'] as String : 'Department unavailable';
              final count = o['violation_count'] as int;
              final past7d = (o['violations_7d'] as int?) ?? 0;

              return InkWell(
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PersonProfilePage(
                        personId: personId,
                        fullName: personName,
                        department: dept,
                        totalViolations: count,
                        violationsPast7Days: past7d,
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Container(
                              width: 32,
                              height: 32,
                              decoration: BoxDecoration(
                                color: isRepeat ? AppColors.sev1RedGlow : AppColors.canvas,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: isRepeat ? AppColors.sev1RedSoft : AppColors.borderline,
                                ),
                              ),
                              child: Icon(
                                isRepeat ? Icons.warning_rounded : Icons.person_outline,
                                size: 16,
                                color: isRepeat ? AppColors.sev1Red : AppColors.textSecondary,
                              ),
                            ),
                            AppSpacing.hGap12,
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    personName,
                                    style: AppTypography.titleSmall.copyWith(fontSize: 13),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    '$personId · $dept',
                                    style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10.5, color: AppColors.textMuted),
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 8),
                      Row(
                        children: [
                          if (isRepeat)
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: const BoxDecoration(
                                color: AppColors.pillActiveBg,
                                borderRadius: AppSpacing.roundedFull,
                              ),
                              child: Text(
                                'REPEAT OFFENDER ($past7d in 7d)',
                                style: AppTypography.tabularMonoSmall.copyWith(
                                  color: AppColors.pillActiveFg,
                                  fontSize: 9.5,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            )
                          else
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: const BoxDecoration(
                                color: AppColors.pillInactiveBg,
                                borderRadius: AppSpacing.roundedFull,
                              ),
                              child: Text(
                                '$count Total · $past7d in 7d',
                                style: AppTypography.tabularMonoSmall.copyWith(
                                  color: AppColors.pillInactiveFg,
                                  fontSize: 9.5,
                                ),
                              ),
                            ),
                          AppSpacing.hGap12,
                          const Icon(Icons.chevron_right, size: 16, color: AppColors.textMuted),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildCameraAndSiteDistribution() {
    final byCamera = (data['by_camera'] as List<dynamic>? ?? []);
    final bySite = (data['by_site'] as List<dynamic>? ?? []);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Camera distribution
        Expanded(
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Incident Velocity by Camera Sensor', style: AppTypography.titleMedium),
                AppSpacing.vGap12,
                ...byCamera.map((c) {
                  final name = c['camera_name'] as String;
                  final cid = c['camera_id'] as String;
                  final count = c['count'] as int;
                  final uptime = (c['uptime_percentage'] as num?)?.toDouble();

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(name, style: AppTypography.titleSmall.copyWith(fontSize: 12), overflow: TextOverflow.ellipsis),
                              Text(cid, style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.textMuted)),
                            ],
                          ),
                        ),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.canvas,
                                borderRadius: AppSpacing.roundedFull,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Text(
                                uptime == null ? 'UNKNOWN' : '${uptime.toStringAsFixed(1)}% ONLINE',
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 9.5, color: AppColors.emerald, fontWeight: FontWeight.bold),
                              ),
                            ),
                            AppSpacing.hGap8,
                            Text('$count incidents', style: AppTypography.tabularMonoSmall.copyWith(fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
        AppSpacing.hGap16,
        // Site distribution
        Expanded(
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Site Compliance & Multi-Tenant Separation', style: AppTypography.titleMedium),
                AppSpacing.vGap12,
                ...bySite.map((s) {
                  final sname = s['site_name'] as String;
                  final count = s['count'] as int;
                  final uptime = (s['uptime_percentage'] as num?)?.toDouble();

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Text(sname, style: AppTypography.titleSmall.copyWith(fontSize: 12)),
                        Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.canvas,
                                borderRadius: AppSpacing.roundedFull,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Text(
                                uptime == null ? 'UNKNOWN' : '${uptime.toStringAsFixed(1)}% ONLINE',
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 9.5, color: AppColors.emerald, fontWeight: FontWeight.bold),
                              ),
                            ),
                            AppSpacing.hGap8,
                            Text('$count violations', style: AppTypography.tabularMonoSmall.copyWith(fontWeight: FontWeight.bold)),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _DonutChartPainter extends CustomPainter {
  final List<dynamic> types;

  _DonutChartPainter({required this.types});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2 - 12;
    const strokeWidth = 20.0;
    final rect = Rect.fromCircle(center: center, radius: radius);

    if (types.isEmpty) {
      final emptyPaint = Paint()
        ..color = AppColors.borderline
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth;
      canvas.drawArc(rect, 0, 2 * math.pi, false, emptyPaint);
      return;
    }

    double totalPct = 0;
    for (final t in types) {
      totalPct += (t['percentage'] as num).toDouble();
    }
    if (totalPct == 0) totalPct = 100.0;

    double startAngle = -math.pi / 2;
    const gapAngle = 0.04; // Small gap between segments

    for (final t in types) {
      final pct = (t['percentage'] as num).toDouble();
      final sweepAngle = (pct / totalPct) * (2 * math.pi) - gapAngle;
      final color = t['color'] as Color? ?? AppColors.cobalt;

      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth
        ..strokeCap = StrokeCap.round;

      if (sweepAngle > 0) {
        canvas.drawArc(rect, startAngle + (gapAngle / 2), sweepAngle, false, paint);
      }

      startAngle += (pct / totalPct) * (2 * math.pi);
    }
  }

  @override
  bool shouldRepaint(covariant _DonutChartPainter oldDelegate) {
    return oldDelegate.types != types;
  }
}
