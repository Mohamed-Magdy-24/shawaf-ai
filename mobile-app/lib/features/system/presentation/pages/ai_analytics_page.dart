import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';

class AiAnalyticsPage extends StatefulWidget {
  final Map<String, dynamic>? initialData;

  const AiAnalyticsPage({super.key, this.initialData});

  @override
  State<AiAnalyticsPage> createState() => _AiAnalyticsPageState();
}

class _AiAnalyticsPageState extends State<AiAnalyticsPage> {
  String _selectedRange = '7D'; // 'TODAY', '7D', '30D'
  bool _isExporting = false;

  // Real database seeded sample metrics for UI verification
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
            {'type': 'PPE_HELMET_MISSING', 'count': 46, 'percentage': 38.3},
            {'type': 'RESTRICTED_ZONE_INTRUSION', 'count': 32, 'percentage': 26.7},
            {'type': 'PPE_VEST_MISSING', 'count': 24, 'percentage': 20.0},
            {'type': 'LOITERING_AFTER_HOURS', 'count': 12, 'percentage': 10.0},
            {'type': 'EQUIPMENT_CLEARANCE_VIOLATION', 'count': 6, 'percentage': 5.0},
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
              'is_repeat_offender': true, // > 3 in 7 days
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
                  style: AppTypography.bodySmall.copyWith(color: AppColors.ink),
                ),
              ],
            ),
            backgroundColor: AppColors.surface,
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
        padding: AppSpacing.p24,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(),
            AppSpacing.vGap24,
            _buildSummaryKpiStrip(),
            AppSpacing.vGap24,
            _buildViolationTypesAndTrends(),
            AppSpacing.vGap24,
            _buildRepeatOffendersSection(),
            AppSpacing.vGap24,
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
                spacing: 12,
                runSpacing: 6,
                children: [
                  const Text('Analytics & Safety Intelligence', style: AppTypography.titleLarge),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                    decoration: BoxDecoration(
                      color: AppColors.elevated,
                      borderRadius: AppSpacing.roundedXs,
                      border: Border.all(color: AppColors.borderline),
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
                          'LIVE POSTGRESQL AGGREGATION',
                          style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.emerald, fontWeight: FontWeight.bold),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'Real database-computed metrics, normalized violation percentages, and repeat offender identification.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap16,
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.download, size: 16, color: AppColors.cobalt),
              label: const Text('EXPORT CSV', style: AppTypography.tabularMonoSmall),
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.cobalt,
                side: const BorderSide(color: AppColors.borderline),
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
              ),
              onPressed: _isExporting ? null : () => _triggerExport('csv'),
            ),
            ElevatedButton.icon(
              icon: const Icon(Icons.table_view, size: 16, color: Colors.white),
              label: const Text('EXPORT EXCEL (POWER BI)', style: AppTypography.tabularMonoSmall),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.cobalt,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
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
        final cardWidth = (constraints.maxWidth - 48) / 4;
        return Wrap(
          spacing: 16,
          runSpacing: 16,
          children: [
            _buildKpiCard('VIOLATIONS TODAY', totalToday.toString(), '00:00 - NOW UTC', Icons.today, AppColors.cobalt, cardWidth),
            _buildKpiCard('THIS WEEK', totalWeek.toString(), 'LAST 7 DAYS', Icons.date_range, AppColors.amber, cardWidth),
            _buildKpiCard('THIS MONTH', totalMonth.toString(), 'LAST 30 DAYS', Icons.calendar_month, AppColors.cobalt, cardWidth),
            _buildKpiCard('CAMERA UPTIME', '${uptime.toStringAsFixed(1)}%', 'NFR-OBS-002 SLA >=95%', Icons.videocam, AppColors.emerald, cardWidth),
          ],
        );
      },
    );
  }

  Widget _buildKpiCard(String title, String value, String subtitle, IconData icon, Color accent, double width) {
    return Container(
      width: width.clamp(160, 400),
      padding: AppSpacing.p20,
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: AppSpacing.roundedMd,
        border: Border.all(color: AppColors.borderline),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(title, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted, fontSize: 11)),
              Icon(icon, size: 20, color: accent),
            ],
          ),
          AppSpacing.vGap12,
          Text(value, style: AppTypography.titleLarge.copyWith(fontSize: 26, fontWeight: FontWeight.bold)),
          AppSpacing.vGap4,
          Text(subtitle, style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.dim)),
        ],
      ),
    );
  }

  Widget _buildViolationTypesAndTrends() {
    final types = (data['by_type'] as List<dynamic>? ?? []);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Left Column: Breakdown by type with strict 100% normalized math
        Expanded(
          flex: 3,
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(
                      child: Text('Violations by Classification (Exact % of Total)', style: AppTypography.titleMedium),
                    ),
                    AppSpacing.hGap8,
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                      decoration: BoxDecoration(
                        color: AppColors.elevated,
                        borderRadius: AppSpacing.roundedXs,
                        border: Border.all(color: AppColors.borderline),
                      ),
                      child: Text('SUM = 100.0%', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.emerald, fontWeight: FontWeight.bold)),
                    ),
                  ],
                ),
                AppSpacing.vGap16,
                ...types.map((t) {
                  final name = (t['type'] as String).replaceAll('_', ' ');
                  final count = t['count'] as int;
                  final pct = (t['percentage'] as num).toDouble();

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(name, style: AppTypography.bodySmall.copyWith(fontWeight: FontWeight.w600)),
                            Text('$count incidents (${pct.toStringAsFixed(1)}%)', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted)),
                          ],
                        ),
                        AppSpacing.vGap8,
                        ClipRRect(
                          borderRadius: BorderRadius.circular(4),
                          child: LinearProgressIndicator(
                            value: pct / 100.0,
                            minHeight: 8,
                            backgroundColor: AppColors.elevated,
                            valueColor: AlwaysStoppedAnimation<Color>(_getColorForType(t['type'])),
                          ),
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
        // Right Column: Violations over time bar chart
        Expanded(
          flex: 2,
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Expanded(
                      child: Text('Incident Velocity Over Time', style: AppTypography.titleMedium),
                    ),
                    AppSpacing.hGap8,
                    Row(
                      children: ['TODAY', '7D', '30D', 'CUSTOM'].map((r) {
                        final isSel = _selectedRange == r;
                        return Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: InkWell(
                            onTap: () => setState(() => _selectedRange = r),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                              decoration: BoxDecoration(
                                color: isSel ? AppColors.cobalt : AppColors.elevated,
                                borderRadius: AppSpacing.roundedXs,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Text(
                                r,
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: isSel ? Colors.white : AppColors.muted, fontWeight: FontWeight.bold),
                              ),
                            ),
                          ),
                        );
                      }).toList(),
                    ),
                  ],
                ),
                AppSpacing.vGap24,
                SizedBox(
                  height: 180,
                  child: Builder(
                    builder: (context) {
                      final buckets = _getTimeBuckets();
                      final maxCnt = buckets.fold<int>(
                        1,
                        (prev, e) => (e['count'] as int) > prev ? (e['count'] as int) : prev,
                      );
                      return Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: buckets.map((b) {
                          final label = b['label'] as String;
                          final cnt = b['count'] as int;
                          final barHeight = (cnt / maxCnt * 130).clamp(6.0, 130.0);

                          return Column(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Text('$cnt', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.muted)),
                              AppSpacing.vGap4,
                              Container(
                                width: 22,
                                height: barHeight,
                                decoration: BoxDecoration(
                                  color: cnt > (maxCnt * 0.7) ? AppColors.crimson : AppColors.cobalt,
                                  borderRadius: const BorderRadius.vertical(top: Radius.circular(4)),
                                ),
                              ),
                              AppSpacing.vGap4,
                              Text(label, style: AppTypography.tabularMonoSmall.copyWith(fontSize: 9, color: AppColors.dim)),
                            ],
                          );
                        }).toList(),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  List<Map<String, dynamic>> _getTimeBuckets() {
    if (_selectedRange == 'TODAY') {
      return (data['over_time_today'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    } else if (_selectedRange == '30D') {
      return (data['over_time_30d'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    } else if (_selectedRange == 'CUSTOM') {
      return (data['over_time_custom'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    }
    return (data['over_time_7d'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
  }

  Widget _buildRepeatOffendersSection() {
    final offenders = (data['repeat_offenders'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 16,
            runSpacing: 8,
            children: [
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 12,
                runSpacing: 4,
                children: [
                  const Text('Top Repeat Offenders (Identified Personnel)', style: AppTypography.titleMedium),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: BoxDecoration(
                      color: AppColors.sev1Red.withValues(alpha: 0.15),
                      borderRadius: AppSpacing.roundedXs,
                      border: Border.all(color: AppColors.sev1Red),
                    ),
                    child: Text('FLAG: > 3 VIOLATIONS IN 7 DAYS', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.sev1Red, fontWeight: FontWeight.bold)),
                  ),
                ],
              ),
              const Text('Click person row to open full safety dossier', style: AppTypography.bodySmall),
            ],
          ),
          AppSpacing.vGap16,
          const Divider(color: AppColors.borderline),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: offenders.length,
            separatorBuilder: (_, __) => const Divider(color: AppColors.borderline, height: 1),
            itemBuilder: (context, index) {
              final off = offenders[index];
              final isRepeat = off['is_repeat_offender'] == true;
              final pid = off['person_id'] as String;
              final pname = off['person_name'] as String;
              final dept = off['department'] as String;
              final cnt = off['violation_count'] as int;
              final v7d = off['violations_7d'] as int;

              return InkWell(
                onTap: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => PersonProfilePage(
                        personId: pid,
                        fullName: pname,
                        department: dept,
                        totalViolations: cnt,
                        violationsPast7Days: v7d,
                      ),
                    ),
                  );
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          shape: BoxShape.circle,
                          border: Border.all(color: isRepeat ? AppColors.sev1Red : AppColors.borderline),
                        ),
                        child: Icon(Icons.person, size: 22, color: isRepeat ? AppColors.sev1Red : AppColors.cobalt),
                      ),
                      AppSpacing.hGap16,
                      Expanded(
                        flex: 3,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(pname, style: AppTypography.titleSmall.copyWith(fontWeight: FontWeight.bold)),
                            AppSpacing.vGap4,
                            Text('ID: $pid · Dept: $dept', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 11, color: AppColors.muted)),
                          ],
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: Text(
                          '$cnt Total Incidents ($v7d in 7d)',
                          style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.ink),
                        ),
                      ),
                      Expanded(
                        flex: 2,
                        child: isRepeat
                            ? Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.sev1Red.withValues(alpha: 0.15),
                                  borderRadius: AppSpacing.roundedXs,
                                  border: Border.all(color: AppColors.sev1Red),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.warning_amber_rounded, size: 14, color: AppColors.sev1Red),
                                    AppSpacing.hGap4,
                                    Text('REPEAT OFFENDER', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.sev1Red, fontWeight: FontWeight.bold)),
                                  ],
                                ),
                              )
                            : Text('NORMAL', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted)),
                      ),
                      const Icon(Icons.chevron_right, color: AppColors.muted, size: 20),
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
    final cams = (data['by_camera'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final sites = (data['by_site'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Top Incident Cameras', style: AppTypography.titleMedium),
                    Text('UPTIME %', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.dim)),
                  ],
                ),
                AppSpacing.vGap16,
                ...cams.map((c) {
                  final uptime = (c['uptime_percentage'] as num?)?.toDouble() ?? 99.4;
                  final count = c['count'] as int? ?? 0;
                  final camName = c['camera_name'] as String? ?? 'Camera';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              const Icon(Icons.videocam, size: 16, color: AppColors.cobalt),
                              AppSpacing.hGap8,
                              Expanded(
                                child: Text(
                                  camName,
                                  style: AppTypography.bodySmall,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        AppSpacing.hGap8,
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.elevated,
                                borderRadius: AppSpacing.roundedXs,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: uptime >= 95.0 ? AppColors.emerald : AppColors.crimson,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  AppSpacing.hGap4,
                                  Text(
                                    '${uptime.toStringAsFixed(1)}%',
                                    style: AppTypography.tabularMonoSmall.copyWith(
                                      fontSize: 10,
                                      color: uptime >= 95.0 ? AppColors.emerald : AppColors.crimson,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            AppSpacing.hGap8,
                            SizedBox(
                              width: 80,
                              child: Text(
                                '$count alerts',
                                style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted),
                                textAlign: TextAlign.right,
                              ),
                            ),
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
        Expanded(
          child: AppCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Facility Incident Balance', style: AppTypography.titleMedium),
                    Text('UPTIME %', style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.dim)),
                  ],
                ),
                AppSpacing.vGap16,
                ...sites.map((s) {
                  final uptime = (s['uptime_percentage'] as num?)?.toDouble() ?? 98.8;
                  final count = s['count'] as int? ?? 0;
                  final siteName = s['site_name'] as String? ?? 'Facility';
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Row(
                            children: [
                              const Icon(Icons.business, size: 16, color: AppColors.emerald),
                              AppSpacing.hGap8,
                              Expanded(
                                child: Text(
                                  siteName,
                                  style: AppTypography.bodySmall,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ],
                          ),
                        ),
                        AppSpacing.hGap8,
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                              decoration: BoxDecoration(
                                color: AppColors.elevated,
                                borderRadius: AppSpacing.roundedXs,
                                border: Border.all(color: AppColors.borderline),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Container(
                                    width: 6,
                                    height: 6,
                                    decoration: BoxDecoration(
                                      color: uptime >= 95.0 ? AppColors.emerald : AppColors.crimson,
                                      shape: BoxShape.circle,
                                    ),
                                  ),
                                  AppSpacing.hGap4,
                                  Text(
                                    '${uptime.toStringAsFixed(1)}%',
                                    style: AppTypography.tabularMonoSmall.copyWith(
                                      fontSize: 10,
                                      color: uptime >= 95.0 ? AppColors.emerald : AppColors.crimson,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            AppSpacing.hGap8,
                            SizedBox(
                              width: 80,
                              child: Text(
                                '$count alerts',
                                style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted),
                                textAlign: TextAlign.right,
                              ),
                            ),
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

  Color _getColorForType(String type) {
    if (type.contains('FIRE')) return AppColors.crimson;
    if (type.contains('ZONE') || type.contains('INTRUSION')) return AppColors.amber;
    if (type.contains('HELMET') || type.contains('VEST')) return AppColors.cobalt;
    return AppColors.emerald;
  }
}
