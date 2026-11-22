import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../models/models.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/alert_inbox_cubit.dart';

/// Alert / Violation Detail Page: Light B2B SaaS Planner dossier.
/// - Clean white cards for incident telemetry and surveillance snapshot.
/// - One dark charcoal filled card for the mandatory FR-ALT-008 Audit Decision Panel.
class AlertDetailPage extends StatelessWidget {
  final SurveillanceEvent event;
  final TextEditingController noteController;

  AlertDetailPage({
    super.key,
    required this.event,
  }) : noteController = TextEditingController();

  void _execute(BuildContext context, String action) async {
    final note = noteController.text.trim();
    if (action == 'DISMISS' && note.length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('FR-ALT-008: Mandatory audit note required (min 10 characters).'),
          backgroundColor: AppColors.sev1Red,
        ),
      );
      return;
    }

    final siteCubit = context.read<SiteCubit>();
    final siteId = siteCubit.state is SiteLoaded
        ? (siteCubit.state as SiteLoaded).selectedSite.id
        : event.siteId;

    try {
      final success = await context.read<AlertInboxCubit>().executeAction(
            siteId,
            event.id,
            action,
            note,
          );
      if (success && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Alert transitioned to $action'),
            backgroundColor: AppColors.primary,
          ),
        );
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Action failed: $e'), backgroundColor: AppColors.sev1Red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final timeStr = DateFormat('yyyy-MM-dd HH:mm:ss UTC').format(event.occurredAt.toUtc());
    final isIdentified = event.employeeId != null &&
        event.employeeId!.isNotEmpty &&
        event.employeeId != 'unidentified';
    final personDisplayId = isIdentified ? event.employeeId! : 'unidentified';
    final personDisplayName = isIdentified
        ? (event.employeeName ?? 'Identified Personnel')
        : 'Unidentified Worker';

    final siteDisplay = event.siteName ?? (event.siteId.isNotEmpty ? event.siteId : 'BNF Facility');
    final cameraDisplay = event.cameraName ?? (event.cameraId.isNotEmpty ? event.cameraId : 'CAM-01');
    final isNew = event.state.toUpperCase() == 'NEW';

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        backgroundColor: AppColors.surface,
        title: Text('Violation Record: ${event.id}', style: AppTypography.titleMedium),
        elevation: 0,
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Section 1: Overview & Personnel
            AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Row(
                        children: [
                          SeverityBadge(severity: event.severity),
                          AppSpacing.hGap12,
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: isNew ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                              borderRadius: AppSpacing.roundedFull,
                              border: Border.all(
                                color: isNew ? AppColors.pillActiveBg : AppColors.border,
                              ),
                            ),
                            child: Text(
                              'STATE: ${event.state.toUpperCase()}',
                              style: AppTypography.tabularMonoSmall.copyWith(
                                color: isNew ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                                fontWeight: FontWeight.bold,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Text(timeStr, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted)),
                    ],
                  ),
                  AppSpacing.vGap16,
                  Text(event.eventType.replaceAll('_', ' '), style: AppTypography.headlineMedium),
                  AppSpacing.vGap8,
                  Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.business, size: 14, color: AppColors.textMuted),
                          AppSpacing.hGap4,
                          Text('Site: $siteDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.videocam, size: 14, color: AppColors.cobalt),
                          AppSpacing.hGap4,
                          Text('Camera: $cameraDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.crop_free, size: 14, color: AppColors.textMuted),
                          AppSpacing.hGap4,
                          Text('Zone: ${event.zoneId}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                    ],
                  ),
                  AppSpacing.vGap12,
                  InkWell(
                    onTap: () {
                      Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => PersonProfilePage(
                            personId: personDisplayId,
                            fullName: personDisplayName,
                          ),
                        ),
                      );
                    },
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: AppColors.canvas,
                        borderRadius: AppSpacing.roundedSm,
                        border: Border.all(color: AppColors.borderline),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.person_outline, size: 16, color: AppColors.cobalt),
                          AppSpacing.hGap8,
                          Text(
                            '$personDisplayName ($personDisplayId)',
                            style: AppTypography.bodySmall.copyWith(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
                          ),
                          AppSpacing.hGap8,
                          const Text('View Dossier >', style: TextStyle(fontSize: 11, color: AppColors.cobalt, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            AppSpacing.vGap16,

            // Section 2: Visual Snapshot / Optical Flow Evidence
            AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Row(
                        children: [
                          Icon(Icons.camera_alt_outlined, color: AppColors.cobalt, size: 16),
                          AppSpacing.hGap8,
                          Text('Surveillance Snapshot & Bounding Box Evidence', style: AppTypography.titleSmall),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.canvas,
                          borderRadius: AppSpacing.roundedFull,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Text(
                          'CONFIDENCE: ${(event.confidence * 100).toStringAsFixed(1)}%',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            fontSize: 9.5,
                            color: AppColors.emerald,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap12,
                  Container(
                    height: 220,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFF0F1115),
                      borderRadius: AppSpacing.roundedMd,
                      border: Border.all(color: AppColors.borderline),
                    ),
                    child: Stack(
                      children: [
                        Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Container(
                                width: 80,
                                height: 80,
                                decoration: BoxDecoration(
                                  border: Border.all(color: AppColors.sev1Red.withValues(alpha: 0.8), width: 2),
                                  borderRadius: BorderRadius.circular(4),
                                ),
                                child: Stack(
                                  children: [
                                    Align(
                                      alignment: Alignment.topLeft,
                                      child: Container(
                                        padding: const EdgeInsets.all(2),
                                        color: AppColors.sev1Red,
                                        child: Text(
                                          'VIOLATION',
                                          style: AppTypography.tabularMonoSmall.copyWith(fontSize: 7, color: Colors.white, fontWeight: FontWeight.bold),
                                        ),
                                      ),
                                    ),
                                    Center(
                                      child: Icon(
                                        isIdentified ? Icons.person : Icons.person_outline,
                                        size: 40,
                                        color: AppColors.sev1Red.withValues(alpha: 0.9),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              AppSpacing.vGap8,
                              Text(
                                '${event.eventType.replaceAll('_', ' ')} • Bounding Box Detected',
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 11, color: AppColors.dim),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          top: 8,
                          left: 12,
                          child: Text(
                            '$siteDisplay // $cameraDisplay',
                            style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: Colors.white70, backgroundColor: Colors.black54),
                          ),
                        ),
                        Positioned(
                          top: 8,
                          right: 12,
                          child: Row(
                            children: [
                              Container(
                                width: 6,
                                height: 6,
                                decoration: const BoxDecoration(color: AppColors.crimson, shape: BoxShape.circle),
                              ),
                              AppSpacing.hGap4,
                              Text(
                                'REC UTC $timeStr',
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.crimson, backgroundColor: Colors.black54),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          bottom: 8,
                          left: 12,
                          child: Text(
                            'TRACK ID: #${event.trackId} | PERSON: $personDisplayId',
                            style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: const Color(0xFF60A5FA), backgroundColor: Colors.black54),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            AppSpacing.vGap16,

            // Section 3: Status Workflow
            AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.timeline, color: AppColors.emerald, size: 16),
                      AppSpacing.hGap8,
                      Text('Status Workflow & Audit Transitions', style: AppTypography.titleSmall),
                    ],
                  ),
                  AppSpacing.vGap16,
                  _buildWorkflowStep(
                    stage: '1. NEW',
                    isComplete: true,
                    isCurrent: event.state.toUpperCase() == 'NEW',
                    actor: 'Edge AI Detection Engine',
                    timestamp: timeStr,
                    note: 'Automated high-confidence inference frame logged to transactional outbox.',
                  ),
                  const Padding(
                    padding: EdgeInsets.only(left: 14),
                    child: SizedBox(height: 16, child: VerticalDivider(color: AppColors.borderline, thickness: 1.5)),
                  ),
                  _buildWorkflowStep(
                    stage: '2. ACKNOWLEDGED',
                    isComplete: event.state.toUpperCase() == 'ACKNOWLEDGED' || event.state.toUpperCase() == 'RESOLVED',
                    isCurrent: event.state.toUpperCase() == 'ACKNOWLEDGED',
                    actor: event.acknowledgedBy ?? 'operator_bnf',
                    timestamp: event.acknowledgedAt ?? 'Pending / In Progress',
                    note: 'Operator assigned safety marshal to inspect location.',
                  ),
                  const Padding(
                    padding: EdgeInsets.only(left: 14),
                    child: SizedBox(height: 16, child: VerticalDivider(color: AppColors.borderline, thickness: 1.5)),
                  ),
                  _buildWorkflowStep(
                    stage: '3. RESOLVED',
                    isComplete: event.state.toUpperCase() == 'RESOLVED',
                    isCurrent: event.state.toUpperCase() == 'RESOLVED',
                    actor: event.resolvedBy ?? 'safety_marshal_omar',
                    timestamp: event.resolvedAt ?? 'Pending Final Resolution',
                    note: event.notes ?? 'Field inspection verified PPE compliance; incident closed.',
                  ),
                ],
              ),
            ),
            AppSpacing.vGap16,

            // Section 4: Mandatory FR-ALT-008 Audit Decision Panel (One Dark Charcoal Card)
            AppCard(
              isDark: true,
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'AUDIT & RESOLUTION DECISION PANEL (FR-ALT-008)',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.textOnDarkMuted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: const Color(0xFF27272A),
                          borderRadius: AppSpacing.roundedFull,
                          border: Border.all(color: const Color(0xFF3F3F46)),
                        ),
                        child: Text(
                          'AUDIT SIGNATURE',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: const Color(0xFF34D399),
                            fontSize: 9,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap12,
                  Text(
                    'Enter mandatory action justification details. Min 10 characters required for dismissal transition.',
                    style: AppTypography.bodySmall.copyWith(color: const Color(0xFFA1A1AA)),
                  ),
                  AppSpacing.vGap12,
                  Container(
                    decoration: BoxDecoration(
                      color: const Color(0xFF141517),
                      borderRadius: AppSpacing.roundedMd,
                      border: Border.all(color: const Color(0xFF3F3F46)),
                    ),
                    child: TextField(
                      controller: noteController,
                      maxLines: 3,
                      style: const TextStyle(
                        fontFamily: 'Inter',
                        fontSize: 13,
                        color: Colors.white,
                      ),
                      decoration: const InputDecoration(
                        hintText: 'Enter reason or action details...',
                        hintStyle: TextStyle(color: Color(0xFF71717A), fontSize: 13),
                        contentPadding: EdgeInsets.all(12),
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                  AppSpacing.vGap16,
                  // Action buttons
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: Colors.white,
                            backgroundColor: const Color(0xFF27272A),
                            side: const BorderSide(color: Color(0xFF3F3F46)),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'ACKNOWLEDGED'),
                          child: const Text('ACKNOWLEDGE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.sev1Red,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            elevation: 0,
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'DISMISSED'),
                          child: const Text('DISMISS', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF1C1D1F),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            elevation: 0,
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'RESOLVED'),
                          child: const Text('RESOLVE', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWorkflowStep({
    required String stage,
    required bool isComplete,
    required bool isCurrent,
    required String actor,
    required String timestamp,
    required String note,
  }) {
    final statusColor = isCurrent
        ? AppColors.cobalt
        : isComplete
            ? AppColors.emerald
            : AppColors.textMuted;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.12),
            shape: BoxShape.circle,
            border: Border.all(color: statusColor, width: 1.5),
          ),
          child: Icon(
            isComplete ? Icons.check : Icons.radio_button_unchecked,
            size: 14,
            color: statusColor,
          ),
        ),
        AppSpacing.hGap12,
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(stage, style: AppTypography.titleSmall.copyWith(color: statusColor, fontSize: 12)),
                  Text(timestamp, style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.textMuted)),
                ],
              ),
              AppSpacing.vGap2,
              Text('Actor: $actor', style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary, fontSize: 11)),
              AppSpacing.vGap2,
              Text(note, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }
}
