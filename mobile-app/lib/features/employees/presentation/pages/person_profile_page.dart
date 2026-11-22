import 'package:flutter/material.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';

/// Person Profile Page: Light B2B SaaS Planner dossier.
/// - Clean light dossier with dark inverted KPI card for repeat offender status.
/// - Pale white cards for metrics and coverage locations.
/// - Incident history list with black pills for active events.
class PersonProfilePage extends StatelessWidget {
  final String personId;
  final String fullName;
  final String department;
  final int totalViolations;
  final int violationsPast7Days;
  final String mostCommonViolation;
  final List<String> sitesSeen;
  final List<String> camerasSeen;
  final List<Map<String, dynamic>> incidents;

  const PersonProfilePage({
    super.key,
    this.personId = 'EMP-1042',
    this.fullName = 'Ahmed Hassan',
    this.department = 'Logistics & Loading Operations',
    this.totalViolations = 7,
    this.violationsPast7Days = 4, // > 3 = Repeat Offender flag
    this.mostCommonViolation = 'PPE_HELMET_MISSING',
    this.sitesSeen = const ['BNF Facility', 'RNF Assembly'],
    this.camerasSeen = const ['North Gate Camera', 'Loading Dock B', 'Perimeter Fence South'],
    this.incidents = const [],
  });

  bool get isUnidentified => personId == 'unidentified' || personId.isEmpty;
  bool get isRepeatOffender => violationsPast7Days > 3;

  List<Map<String, dynamic>> get effectiveIncidents {
    if (incidents.isNotEmpty) return incidents;
    if (isUnidentified) {
      return const [
        {
          'id': 'evt-unid-01',
          'type': 'RESTRICTED_ZONE_INTRUSION',
          'severity': 'SEV1',
          'occurred_at': '2026-11-22T06:15:22Z',
          'camera': 'Wind Turbine Sector B Access Road',
          'site': 'Ras Ghareb Wind Farm (RNF)',
          'status': 'ACKNOWLEDGED',
          'notes': 'Unidentified contractor detected near turbine base; security dispatched.',
          'updated_by': 'operator_rnf',
        },
        {
          'id': 'evt-unid-02',
          'type': 'PPE_VEST_MISSING',
          'severity': 'SEV2',
          'occurred_at': '2026-11-21T23:10:04Z',
          'camera': 'Turbine 14 Nacelle Service Platform',
          'site': 'Ras Ghareb Wind Farm (RNF)',
          'status': 'RESOLVED',
          'notes': 'Biometric facial match unresolved; manual verification confirmed contractor.',
          'updated_by': 'night_guard_sayed',
        },
        {
          'id': 'evt-unid-03',
          'type': 'LOITERING_AFTER_HOURS',
          'severity': 'SEV1',
          'occurred_at': '2026-11-21T19:00:09Z',
          'camera': 'Substation Bay',
          'site': 'Benban Solar Park (BNF)',
          'status': 'RESOLVED',
          'notes': 'Unregistered worker escorted off-site by field marshal.',
          'updated_by': 'safety_marshal_omar',
        },
      ];
    }
    return const [
      {
        'id': 'evt-001',
        'type': 'PPE_HELMET_MISSING',
        'severity': 'SEV1',
        'occurred_at': '2026-11-22T01:30:00Z',
        'camera': 'Loading Dock B',
        'site': 'BNF Facility',
        'status': 'NEW',
        'notes': 'Operator requested supervisor review for safety protocol breach.',
        'updated_by': 'op_bnf_01',
      },
      {
        'id': 'evt-002',
        'type': 'RESTRICTED_ZONE_INTRUSION',
        'severity': 'SEV1',
        'occurred_at': '2026-11-21T18:45:00Z',
        'camera': 'North Gate Camera',
        'site': 'BNF Facility',
        'status': 'ACKNOWLEDGED',
        'notes': 'Worker entered crane sweep radius during active lift.',
        'updated_by': 'sec_mgr_bnf',
      },
      {
        'id': 'evt-003',
        'type': 'PPE_VEST_MISSING',
        'severity': 'SEV2',
        'occurred_at': '2026-11-20T14:15:00Z',
        'camera': 'Loading Dock B',
        'site': 'BNF Facility',
        'status': 'RESOLVED',
        'notes': 'Issued high-visibility vest from station safety store.',
        'updated_by': 'sec_mgr_bnf',
      },
      {
        'id': 'evt-004',
        'type': 'PPE_HELMET_MISSING',
        'severity': 'SEV1',
        'occurred_at': '2026-11-19T09:20:00Z',
        'camera': 'Perimeter Fence South',
        'site': 'BNF Facility',
        'status': 'RESOLVED',
        'notes': 'Operator logged mandatory safety briefing required.',
        'updated_by': 'op_bnf_01',
      },
    ];
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text('Personnel Safety Dossier: $personId', style: AppTypography.titleMedium),
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildProfileHeader(context),
            AppSpacing.vGap20,
            _buildKpiMetricsGrid(),
            AppSpacing.vGap20,
            _buildDeploymentLocations(),
            AppSpacing.vGap20,
            _buildIncidentTimelineSection(),
          ],
        ),
      ),
    );
  }

  Widget _buildProfileHeader(BuildContext context) {
    return AppCard(
      padding: AppSpacing.p20,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Container(
            width: 64,
            height: 64,
            decoration: BoxDecoration(
              color: isRepeatOffender ? AppColors.sev1RedGlow : AppColors.surfaceLight,
              shape: BoxShape.circle,
              border: Border.all(
                color: isRepeatOffender ? AppColors.sev1Red : AppColors.borderline,
                width: 1.5,
              ),
            ),
            child: Icon(
              isUnidentified ? Icons.no_accounts : Icons.person,
              size: 32,
              color: isRepeatOffender ? AppColors.sev1Red : AppColors.primary,
            ),
          ),
          AppSpacing.hGap16,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(isUnidentified ? 'Unidentified Personnel' : fullName, style: AppTypography.titleLarge),
                    AppSpacing.hGap8,
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      decoration: const BoxDecoration(
                        color: AppColors.pillActiveBg,
                        borderRadius: AppSpacing.roundedFull,
                      ),
                      child: Text(
                        personId,
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.pillActiveFg,
                          fontWeight: FontWeight.bold,
                          fontSize: 10,
                        ),
                      ),
                    ),
                    if (isRepeatOffender) ...[
                      AppSpacing.hGap8,
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                        decoration: const BoxDecoration(
                          color: AppColors.sev1Red,
                          borderRadius: AppSpacing.roundedFull,
                        ),
                        child: Text(
                          'REPEAT OFFENDER (>3 in 7d)',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                            fontSize: 9.5,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                AppSpacing.vGap4,
                Text(
                  isUnidentified
                      ? 'Identity: Pending Biometric Recognition · Department: Unassigned Facility Personnel'
                      : 'Department: $department · Employment Status: Active Enterprise Badge',
                  style: AppTypography.bodySmall,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiMetricsGrid() {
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
            // Card 1: Inverted dark charcoal card (#1C1D1F) for repeat offender status
            KpiCardWidget(
              title: 'Repeat Offender Risk',
              value: '$violationsPast7Days in 7d',
              subtitle: isRepeatOffender ? 'THRESHOLD EXCEEDED' : 'COMPLIANT',
              subtitleColor: isRepeatOffender ? const Color(0xFFF87171) : const Color(0xFF34D399),
              isDark: true,
              sparkline: MiniSparkline(
                data: const [1, 0, 2, 1, 3, 2, 4],
                lineColor: isRepeatOffender ? AppColors.sev1Red : const Color(0xFF34D399),
              ),
            ),
            // Card 2: Pale white card
            KpiCardWidget(
              title: 'Total Violations',
              value: '$totalViolations',
              subtitle: 'LIFETIME RECORD',
              subtitleColor: AppColors.textMuted,
            ),
            // Card 3: Pale white card
            KpiCardWidget(
              title: 'Primary Offense',
              value: mostCommonViolation.replaceAll('_', ' '),
              subtitle: 'HIGH FREQUENCY',
              subtitleColor: AppColors.amber,
            ),
            // Card 4: Pale white card
            KpiCardWidget(
              title: 'Sites Logged',
              value: '${sitesSeen.length}',
              subtitle: 'CROSS-FACILITY',
              subtitleColor: AppColors.cobalt,
            ),
          ],
        );
      },
    );
  }

  Widget _buildDeploymentLocations() {
    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Surveillance Coverage & Presence Locations', style: AppTypography.titleSmall),
          AppSpacing.vGap12,
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Facilities Observed', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: sitesSeen
                          .map((s) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.canvas,
                                  borderRadius: AppSpacing.roundedFull,
                                  border: Border.all(color: AppColors.borderline),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.location_on_outlined, size: 12, color: AppColors.cobalt),
                                    AppSpacing.hGap4,
                                    Text(s, style: AppTypography.bodySmall.copyWith(fontSize: 11)),
                                  ],
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap16,
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Associated Cameras', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: camerasSeen
                          .map((c) => Container(
                                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                decoration: BoxDecoration(
                                  color: AppColors.canvas,
                                  borderRadius: AppSpacing.roundedFull,
                                  border: Border.all(color: AppColors.borderline),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    const Icon(Icons.videocam_outlined, size: 12, color: AppColors.emerald),
                                    AppSpacing.hGap4,
                                    Text(c, style: AppTypography.bodySmall.copyWith(fontSize: 11)),
                                  ],
                                ),
                              ))
                          .toList(),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildIncidentTimelineSection() {
    final list = effectiveIncidents;

    return AppCard(
      padding: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: AppSpacing.p16,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Historical Safety Incident Records', style: AppTypography.titleSmall),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: AppColors.canvas,
                    borderRadius: AppSpacing.roundedFull,
                    border: Border.all(color: AppColors.borderline),
                  ),
                  child: Text(
                    '${list.length} INCIDENTS RECORDED',
                    style: AppTypography.tabularMonoSmall.copyWith(fontSize: 9.5, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1, color: AppColors.borderline),
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: list.length,
            separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.borderline),
            itemBuilder: (context, index) {
              final inc = list[index];
              final type = (inc['type'] as String).replaceAll('_', ' ');
              final sev = inc['severity'] as String;
              final status = (inc['status'] as String).toUpperCase();
              final isNew = status == 'NEW';
              final time = inc['occurred_at'] as String;
              final camera = inc['camera'] as String;
              final notes = inc['notes'] as String;

              return Padding(
                padding: AppSpacing.p16,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SeverityBadge(severity: sev),
                    AppSpacing.hGap16,
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(type, style: AppTypography.titleSmall),
                              // Status pill: Black pill for NEW, muted for acknowledged/resolved
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: isNew ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                                  borderRadius: AppSpacing.roundedFull,
                                  border: Border.all(
                                    color: isNew ? AppColors.pillActiveBg : AppColors.border,
                                  ),
                                ),
                                child: Text(
                                  status,
                                  style: AppTypography.tabularMonoSmall.copyWith(
                                    fontSize: 9.5,
                                    color: isNew ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                          AppSpacing.vGap4,
                          Text('Camera: $camera · Time: $time', style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted)),
                          AppSpacing.vGap6,
                          Text(notes, style: AppTypography.bodySmall),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ],
      ),
    );
  }
}
