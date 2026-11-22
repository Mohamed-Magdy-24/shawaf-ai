import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../models/models.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/alert_inbox_cubit.dart';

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
            backgroundColor: AppColors.successGreen,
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
                            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                            decoration: BoxDecoration(
                              color: AppColors.elevated,
                              borderRadius: AppSpacing.roundedXs,
                              border: Border.all(color: AppColors.borderline),
                            ),
                            child: Text(
                              'STATE: ${event.state.toUpperCase()}',
                              style: AppTypography.tabularMonoSmall.copyWith(
                                color: event.state.toUpperCase() == 'NEW'
                                    ? AppColors.crimson
                                    : event.state.toUpperCase() == 'RESOLVED'
                                        ? AppColors.emerald
                                        : AppColors.amber,
                                fontWeight: FontWeight.bold,
                                fontSize: 10,
                              ),
                            ),
                          ),
                        ],
                      ),
                      Text(timeStr, style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.muted)),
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
                          const Icon(Icons.business, size: 14, color: AppColors.muted),
                          AppSpacing.hGap4,
                          Text('Site: $siteDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.videocam, size: 14, color: AppColors.cobalt),
                          AppSpacing.hGap4,
                          Text('Camera: $cameraDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.crop_free, size: 14, color: AppColors.muted),
                          AppSpacing.hGap4,
                          Text('Zone: ${event.zoneId}', style: AppTypography.bodySmall.copyWith(color: AppColors.muted)),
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
                        color: AppColors.elevated,
                        borderRadius: AppSpacing.roundedSm,
                        border: Border.all(color: AppColors.cobalt.withValues(alpha: 0.5)),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isIdentified ? Icons.person : Icons.no_accounts,
                            size: 16,
                            color: isIdentified ? AppColors.cobalt : AppColors.amber,
                          ),
                          AppSpacing.hGap8,
                          Text(
                            'Personnel: $personDisplayName ($personDisplayId)',
                            style: AppTypography.titleSmall.copyWith(
                              color: isIdentified ? AppColors.cobalt : AppColors.amber,
                              fontSize: 12,
                            ),
                          ),
                          AppSpacing.hGap8,
                          const Icon(Icons.open_in_new, size: 14, color: AppColors.cobalt),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            AppSpacing.vGap16,

            // Section 2: Snapshot Image of the Moment (Part C Requirement)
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
                          Icon(Icons.camera_alt, color: AppColors.cobalt, size: 16),
                          AppSpacing.hGap8,
                          Text('Violation Snapshot Frame (Captured Moment)', style: AppTypography.titleSmall),
                        ],
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.elevated,
                          borderRadius: AppSpacing.roundedXs,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Text(
                          'CONFIDENCE: ${(event.confidence * 100).toStringAsFixed(1)}%',
                          style: AppTypography.tabularMonoSmall.copyWith(fontSize: 9, color: AppColors.emerald, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                  AppSpacing.vGap12,
                  Container(
                    height: 220,
                    width: double.infinity,
                    decoration: BoxDecoration(
                      color: const Color(0xFF090B0E),
                      borderRadius: AppSpacing.roundedSm,
                      border: Border.all(color: AppColors.borderline),
                    ),
                    child: Stack(
                      children: [
                        // Background surveillance simulation pattern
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
                                style: AppTypography.tabularMonoSmall.copyWith(fontSize: 11, color: AppColors.muted),
                              ),
                            ],
                          ),
                        ),
                        // Top HUD overlay
                        Positioned(
                          top: 8,
                          left: 12,
                          child: Text(
                            '$siteDisplay // $cameraDisplay',
                            style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.dim, backgroundColor: Colors.black54),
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
                        // Bottom HUD overlay
                        Positioned(
                          bottom: 8,
                          left: 12,
                          child: Text(
                            'TRACK ID: #${event.trackId} | PERSON: $personDisplayId',
                            style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.cobalt, backgroundColor: Colors.black54),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            AppSpacing.vGap16,

            // Section 3: Status Workflow: new -> acknowledged -> resolved (Part C Requirement)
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

            // Section 4: Notes Field & Audit Actions
            AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('Audit & Resolution Note (FR-ALT-008)', style: AppTypography.titleSmall),
                  AppSpacing.vGap8,
                  TextField(
                    controller: noteController,
                    maxLines: 3,
                    style: AppTypography.bodySmall.copyWith(color: AppColors.ink),
                    decoration: const InputDecoration(
                      hintText: 'Enter reason or action details (min 10 characters for dismissal)...',
                    ),
                  ),
                ],
              ),
            ),
            AppSpacing.vGap24,

            // Section 5: Action Buttons (Workflow Triggers)
            Row(
              children: [
                Expanded(
                  child: AppButton(
                    label: 'ACKNOWLEDGE',
                    variant: ButtonVariant.secondary,
                    onPressed: () => _execute(context, 'ACKNOWLEDGED'),
                  ),
                ),
                AppSpacing.hGap8,
                Expanded(
                  child: AppButton(
                    label: 'DISMISS',
                    variant: ButtonVariant.destructive,
                    onPressed: () => _execute(context, 'DISMISSED'),
                  ),
                ),
                AppSpacing.hGap8,
                Expanded(
                  child: AppButton(
                    label: 'RESOLVE',
                    variant: ButtonVariant.primary,
                    onPressed: () => _execute(context, 'RESOLVED'),
                  ),
                ),
              ],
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
            : AppColors.muted;

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 28,
          height: 28,
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: 0.15),
            shape: BoxShape.circle,
            border: Border.all(color: statusColor),
          ),
          child: Center(
            child: Icon(
              isComplete ? Icons.check : Icons.circle,
              size: 14,
              color: statusColor,
            ),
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
                  Text(stage, style: AppTypography.titleSmall.copyWith(color: statusColor, fontWeight: FontWeight.bold)),
                  Text(timestamp, style: AppTypography.tabularMonoSmall.copyWith(fontSize: 10, color: AppColors.dim)),
                ],
              ),
              AppSpacing.vGap4,
              Text('Actor / Operator: $actor', style: AppTypography.bodySmall.copyWith(color: AppColors.ink)),
              AppSpacing.vGap4,
              Text(note, style: AppTypography.bodySmall.copyWith(color: AppColors.muted, fontSize: 11)),
            ],
          ),
        ),
      ],
    );
  }
}
