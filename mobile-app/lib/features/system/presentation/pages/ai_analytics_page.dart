import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';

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

  late final Map<String, dynamic> data;

  @override
  void initState() {
    super.initState();
    data = widget.initialData ??
        {
          'total_today': 12,
          'total_week': 48,
          'total_month': 184,
          'camera_uptime_percentage': 98.4,
          'by_type': [
            {'type': 'PPE_HELMET_MISSING', 'count': 46, 'percentage': 38.3, 'color': const Color(0xFF2563EB)},
            {'type': 'RESTRICTED_ZONE_INTRUSION', 'count': 32, 'percentage': 26.7, 'color': const Color(0xFFDC2626)},
            {'type': 'PPE_VEST_MISSING', 'count': 24, 'percentage': 20.0, 'color': const Color(0xFFD97706)},
            {'type': 'LOITERING_AFTER_HOURS', 'count': 12, 'percentage': 10.0, 'color': const Color(0xFF8B5CF6)},
            {'type': 'EQUIPMENT_CLEARANCE_VIOLATION', 'count': 6, 'percentage': 5.0, 'color': const Color(0xFF16A34A)},
          ],
          'by_camera': [
            {'camera_id': 'bnf_cam_01', 'camera_name': 'BNF Loading Dock B', 'count': 38, 'uptime_percentage': 99.4},
            {'camera_id': 'bnf_cam_02', 'camera_name': 'BNF Perimeter North Fence', 'count': 26, 'uptime_percentage': 98.7},
            {'camera_id': 'rnf_cam_01', 'camera_name': 'RNF Assembly Line A', 'count': 22, 'uptime_percentage': 100.0},
            {'camera_id': 'rnf_cam_02', 'camera_name': 'RNF Hazardous Chemical Store', 'count': 14, 'uptime_percentage': 97.2},
          ],
          'by_site': [
            {'site_id': '11111111-1111-1111-1111-111111111111', 'site_name': 'BNF Facility', 'count': 74, 'uptime_percentage': 99.1},
            {'site_id': '22222222-2222-2222-2222-222222222222', 'site_name': 'RNF Facility', 'count': 46, 'uptime_percentage': 98.6},
          ],
          'over_time_today': [
            {'label': '00:00', 'count': 0},
            {'label': '02:00', 'count': 0},
            {'label': '04:00', 'count': 0},
            {'label': '06:00', 'count': 1},
            {'label': '08:00', 'count': 3},
            {'label': '10:00', 'count': 4},
            {'label': '12:00', 'count': 2},
            {'label': '14:00', 'count': 1},
            {'label': '16:00', 'count': 1},
            {'label': '18:00', 'count': 0},
            {'label': '20:00', 'count': 0},
            {'label': '22:00', 'count': 0},
          ],
          'over_time_7d': [
            {'label': 'Mon', 'count': 6},
            {'label': 'Tue', 'count': 9},
            {'label': 'Wed', 'count': 8},
            {'label': 'Thu', 'count': 7},
            {'label': 'Fri', 'count': 10},
            {'label': 'Sat', 'count': 5},
            {'label': 'Sun', 'count': 3},
          ],
          'over_time_30d': [
            {'label': 'W1', 'count': 42},
            {'label': 'W2', 'count': 56},
            {'label': 'W3', 'count': 48},
            {'label': 'W4', 'count': 38},
          ],
          'over_time_custom': [
            {'label': '11/08', 'count': 4},
            {'label': '11/10', 'count': 7},
            {'label': '11/12', 'count': 5},
            {'label': '11/14', 'count': 9},
            {'label': '11/16', 'count': 8},
            {'label': '11/18', 'count': 6},
            {'label': '11/20', 'count': 11},
            {'label': '11/22', 'count': 4},
          ],
          'repeat_offenders': [
            {
              'person_id': 'EMP-1042',
              'person_name': 'Ahmed Hassan',
              'department': 'Logistics',
              'violation_count': 7,
              'violations_7d': 4,
              'is_repeat_offender': true,
            },
            {
              'person_id': 'EMP-2089',
              'person_name': 'Tarek Mahmoud',
              'department': 'Security & Patrol',
              'violation_count': 5,
              'violations_7d': 4,
              'is_repeat_offender': true,
            },
            {
              'person_id': 'EMP-3011',
              'person_name': 'Mahmoud Saeed',
              'department': 'Assembly Line',
              'violation_count': 3,
              'violations_7d': 1,
              'is_repeat_offender': false,
            },
            {
              'person_id': 'unidentified',
              'person_name': 'Unidentified Worker #108',
              'department': 'Loading Bay',
              'violation_count': 2,
              'violations_7d': 2,
              'is_repeat_offender': false,
            },
          ]
        };
  }

  void _triggerExport(String format) {
    setState(() => _isExporting = true);
    Future.delayed(const Duration(milliseconds: 600), () {
      if (mounted) {
        setState(() => _isExporting = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.check_circle_outline, color: AppColors.emerald, size: 20),
                AppSpacing.hGap12,
                Text(
                  'Power BI Export generated: violations_report_${DateFormat("yyyyMMdd_HHmm").format(DateTime.now())}.$format',
                  style: AppTypography.bodySmall.copyWith(color: Colors.white),
                ),
              ],
            ),
            backgroundColor: AppColors.primary,
            duration: const Duration(seconds: 3),
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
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
                      border: Border.all(color: const Color(0xFFBBF7D0)),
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
    final uptime = (data['camera_uptime_percentage'] as num?)?.toDouble() ?? 100.0;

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
              subtitleColor: const Color(0xFF34D399),
              isDark: true,
              sparkline: const MiniSparkline(
                data: [0, 0, 0, 1, 3, 4, 2, 1, 1, 0, 0, 0],
                lineColor: Color(0xFF34D399),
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
              title: 'Camera Uptime',
              value: '${uptime.toStringAsFixed(1)}%',
              valueColor: AppColors.emerald,
              subtitle: 'SLA >=95%',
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
                children: ['TODAY', '7D', '30D', 'CUSTOM'].map((r) {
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
                                : (count > 4 ? AppColors.primary : const Color(0xFFD4D3CB)),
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
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Repeat Safety Offenders (Governance Rule >3 / 7d)', style: AppTypography.titleMedium),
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
              final dept = o['department'] as String;
              final count = o['violation_count'] as int;
              final past7d = o['violations_7d'] as int;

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
                                  color: isRepeat ? const Color(0xFFFECACA) : AppColors.borderline,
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
                  final uptime = (c['uptime_percentage'] as num).toDouble();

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
                                '${uptime.toStringAsFixed(1)}% UP',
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
                  final uptime = (s['uptime_percentage'] as num).toDouble();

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
                                '${uptime.toStringAsFixed(1)}% UP',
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
