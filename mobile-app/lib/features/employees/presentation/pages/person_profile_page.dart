import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/severity_badge.dart';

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
        padding: AppSpacing.p24,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildProfileHeader(context),
            if (isRepeatOffender) ...[
              AppSpacing.vGap16,
              _buildRepeatOffenderBanner(),
            ],
            AppSpacing.vGap24,
            _buildKpiMetricsGrid(),
            AppSpacing.vGap24,
            _buildDeploymentLocations(),
            AppSpacing.vGap24,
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
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: AppColors.elevated,
              shape: BoxShape.circle,
              border: Border.all(
                color: isRepeatOffender ? AppColors.sev1Red : (isUnidentified ? AppColors.amber : AppColors.cobalt),
                width: 2,
              ),
            ),
            child: Icon(
              isUnidentified ? Icons.no_accounts : Icons.person,
              size: 40,
              color: isRepeatOffender ? AppColors.sev1Red : (isUnidentified ? AppColors.amber : AppColors.cobalt),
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
                    AppSpacing.hGap12,
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                      decoration: BoxDecoration(
                        color: AppColors.elevated,
                        borderRadius: AppSpacing.roundedSm,
                        border: Border.all(color: AppColors.borderline),
                      ),
                      child: Text(
                        personId,
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: isUnidentified ? AppColors.amber : AppColors.ink,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
                AppSpacing.vGap4,
                Text(
                  isUnidentified
                      ? 'Identity: Pending Biometric Recognition · Department: Unassigned Facility Personnel'
                      : 'Department: $department · Employment Status: Active Enterprise Badge',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.muted),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRepeatOffenderBanner() {
    return Container(
      padding: AppSpacing.p16,
      decoration: BoxDecoration(
        color: AppColors.sev1Red.withValues(alpha: 0.15),
        borderRadius: AppSpacing.roundedMd,
        border: Border.all(color: AppColors.sev1Red, width: 1.5),
      ),
      child: Row(
        children: [
          const Icon(Icons.warning_amber_rounded, color: AppColors.sev1Red, size: 28),
          AppSpacing.hGap16,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'CRITICAL ATTENTION: REPEAT SAFETY OFFENDER',
                  style: AppTypography.titleSmall.copyWith(color: AppColors.sev1Red, fontWeight: FontWeight.bold),
                ),
                AppSpacing.vGap4,
                Text(
                  'This individual has accumulated $violationsPast7Days verified safety violations in the past 7 days (threshold: >3). Immediate workplace safety intervention required under FR-ALT-008.',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.ink),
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
        final cardWidth = (constraints.maxWidth - 48) / 4;
        return Wrap(
          spacing: 16,
          runSpacing: 16,
          children: [
            _buildMetricBox('TOTAL VIOLATIONS', totalViolations.toString(), Icons.history, AppColors.cobalt, cardWidth),
            _buildMetricBox('LAST 7 DAYS', violationsPast7Days.toString(), Icons.date_range, isRepeatOffender ? AppColors.sev1Red : AppColors.amber, cardWidth),
            _buildMetricBox('PRIMARY OFFENSE', mostCommonViolation.replaceAll('_', ' '), Icons.warning, AppColors.amber, cardWidth),
            _buildMetricBox('SITES LOGGED', sitesSeen.length.toString(), Icons.business, AppColors.emerald, cardWidth),
          ],
        );
      },
    );
  }

  Widget _buildMetricBox(String label, String value, IconData icon, Color accent, double width) {
    return Container(
      width: width.clamp(160, 360),
      padding: AppSpacing.p16,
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
              Text(label, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted, fontSize: 11)),
              Icon(icon, size: 18, color: accent),
            ],
          ),
          AppSpacing.vGap8,
          Text(
            value,
            style: AppTypography.titleMedium.copyWith(fontWeight: FontWeight.bold, color: AppColors.ink),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildDeploymentLocations() {
    return AppCard(
      padding: AppSpacing.p16,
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
                    Text('Facilities Observed', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: sitesSeen
                          .map((s) => Chip(
                                backgroundColor: AppColors.elevated,
                                side: const BorderSide(color: AppColors.borderline),
                                avatar: const Icon(Icons.location_on, size: 14, color: AppColors.cobalt),
                                label: Text(s, style: AppTypography.bodySmall),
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
                    Text('Associated Cameras', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
                    AppSpacing.vGap8,
                    Wrap(
                      spacing: 8,
                      children: camerasSeen
                          .map((c) => Chip(
                                backgroundColor: AppColors.elevated,
                                side: const BorderSide(color: AppColors.borderline),
                                avatar: const Icon(Icons.videocam, size: 14, color: AppColors.emerald),
                                label: Text(c, style: AppTypography.bodySmall),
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
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Verified Incident Timeline & Audit Trail', style: AppTypography.titleMedium),
              Text('${list.length} recorded events', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
            ],
          ),
          AppSpacing.vGap16,
          const Divider(color: AppColors.borderline),
          AppSpacing.vGap12,
          ListView.separated(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: list.length,
            separatorBuilder: (_, __) => const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Divider(color: AppColors.borderline),
            ),
            itemBuilder: (context, index) {
              final inc = list[index];
              final rawTime = inc['occurred_at'] as String;
              final parsed = DateTime.tryParse(rawTime) ?? DateTime.now();
              final timeFormatted = DateFormat('yyyy-MM-dd HH:mm:ss UTC').format(parsed.toUtc());

              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // Snapshot thumbnail placeholder
                  Container(
                    width: 72,
                    height: 52,
                    decoration: BoxDecoration(
                      color: AppColors.elevated,
                      borderRadius: AppSpacing.roundedSm,
                      border: Border.all(color: AppColors.borderline),
                    ),
                    child: const Center(
                      child: Icon(Icons.camera_alt, color: AppColors.muted, size: 24),
                    ),
                  ),
                  AppSpacing.hGap16,
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Text(
                              (inc['type'] as String).replaceAll('_', ' '),
                              style: AppTypography.titleSmall.copyWith(fontWeight: FontWeight.bold),
                            ),
                            SeverityBadge(severity: inc['severity'] as String),
                          ],
                        ),
                        AppSpacing.vGap4,
                        Text(
                          'Occurred: $timeFormatted · Location: ${inc['camera']} (${inc['site']})',
                          style: AppTypography.bodySmall.copyWith(color: AppColors.muted),
                        ),
                        AppSpacing.vGap8,
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.elevated,
                            borderRadius: AppSpacing.roundedXs,
                            border: Border.all(color: AppColors.borderline),
                          ),
                          child: Text(
                            'Status: ${inc['status']} · Updated By: ${inc['updated_by']} · Notes: ${inc['notes']}',
                            style: AppTypography.tabularMonoSmall.copyWith(fontSize: 11, color: AppColors.ink),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
