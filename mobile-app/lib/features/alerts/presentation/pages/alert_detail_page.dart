import 'package:go_router/go_router.dart';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/platform/clip_player.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/export/export_file.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_effects.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../models/models.dart';
import '../../../employees/presentation/pages/person_profile_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/alert_inbox_cubit.dart';
import '../cubit/violation_clip_cubit.dart';
import '../../domain/repositories/alert_repository.dart';
import '../widgets/alarm_verdict_card.dart';
import '../widgets/clean_violations.dart';
import '../../../persons/presentation/widgets/assign_person_sheet.dart';

part 'violation_media.dart';

/// Alert / Violation Detail Page: Light B2B SaaS Planner dossier.
/// - Clean white cards for incident telemetry and surveillance snapshot.
/// - The mandatory FR-ALT-008 Audit Decision Panel uses the same card and theme colours as the rest.
class AlertDetailPage extends StatelessWidget {
  final SurveillanceEvent event;
  final TextEditingController noteController;

  AlertDetailPage({
    super.key,
    required this.event,
  }) : noteController = TextEditingController();

  void _execute(BuildContext context, String action) async {
    final note = noteController.text.trim();
    if ((action == 'DISMISS' || action == 'DISMISSED') && note.length < 10) {
      AppToast.show(context, 'Add a note of at least 10 characters to dismiss.', icon: AppIcons.error);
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
        AppToast.show(context, 'Alert transitioned to $action', icon: AppIcons.success);
        Navigator.of(context).pop();
      }
    } catch (e) {
      if (context.mounted) {
        AppToast.show(context, 'Action failed. Check your connection and permissions, then retry.', icon: AppIcons.error);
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
    final personDisplayName = isIdentified ? (event.personName ?? 'Identified Personnel') : 'Unknown person';
    final departmentDisplay = event.department ?? 'Unknown';
    final zoneDisplay = event.zoneName ?? 'Unknown zone';

    final siteDisplay = event.siteName ?? (event.siteId.isNotEmpty ? event.siteId : 'Unknown site');
    final cameraDisplay = event.cameraName ?? (event.cameraId.isNotEmpty ? event.cameraId : 'Unknown camera');
    final isNew = event.state.toUpperCase() == 'NEW';

    // The five dossier sections, built once and arranged by the
    // body below: one column under medium width, two panes at
    // medium and up (record left, workflow right).
    final overviewCard =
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
                              _title(event.state),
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
                  Text(event.label, style: AppTypography.headlineMedium),
                  AppSpacing.vGap8,
                  Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(AppIcons.sitesFilled, size: 14, color: AppColors.textMuted),
                          AppSpacing.hGap4,
                          Text('Site: $siteDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(AppIcons.cameraFilled, size: 14, color: AppColors.cobalt),
                          AppSpacing.hGap4,
                          Text('Camera: $cameraDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(AppIcons.cropFree, size: 14, color: AppColors.textMuted),
                          AppSpacing.hGap4,
                          Text('Zone: $zoneDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                    ],
                  ),
                  if (event.ruleText != null) ...[
                    AppSpacing.vGap8,
                    Text(event.ruleText!, style: AppTypography.bodyMedium),
                  ],
                  AppSpacing.vGap8,
                  Text('Department: $departmentDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                  if (event.hasRoleSnapshot) ...[
                    AppSpacing.vGap8,
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(AppIcons.idBadge, size: 14, color: AppColors.textMuted),
                        AppSpacing.hGap4,
                        Flexible(
                          child: Text(
                            [
                              if (event.roleName != null) event.roleName!,
                              if (event.ruleCode != null) _ruleCodeLabel(event.ruleCode!),
                              if (event.zoneName != null) event.zoneName!,
                              if (event.visitId != null) 'visit',
                            ].join(' · '),
                            key: const Key('violation-role-snapshot'),
                            style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                          ),
                        ),
                      ],
                    ),
                  ],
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
                          Icon(AppIcons.person, size: 16, color: AppColors.cobalt),
                          AppSpacing.hGap8,
                          Text(
                            '$personDisplayName (${isIdentified ? personDisplayId : 'ID Unknown'})',
                            style: AppTypography.bodySmall.copyWith(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
                          ),
                          AppSpacing.hGap8,
                          Text('View Dossier >', style: TextStyle(fontSize: 11, color: AppColors.cobalt, fontWeight: FontWeight.w600)),
                        ],
                      ),
                    ),
                  ),
                  AppSpacing.vGap12,
                  // Registry identity: the governed person record behind
                  // this violation, or the assign/enroll actions while
                  // the person is unknown.
                  ViolationIdentityActions(
                    event: event,
                    onAttributed: () {
                      AppToast.show(context, 'Person attributed. The violation now carries their record.',
                          icon: AppIcons.success);
                      if (context.canPop()) {
                        context.pop();
                      } else {
                        context.go('/inbox');
                      }
                    },
                  ),
                ],
              ),
            );
    final evidenceCard =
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
                          Icon(AppIcons.cameraAlt, color: AppColors.cobalt, size: 16),
                          AppSpacing.hGap8,
                          Text('Snapshot', style: AppTypography.titleSmall),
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
                          event.metadata['confidence_known'] == true ? 'Confidence: ${(event.confidence * 100).toStringAsFixed(1)}%' : 'Confidence not known',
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
                  ViolationSnapshot(event: event),
                  AppSpacing.vGap16,
                  Row(
                    children: [
                      Icon(AppIcons.camera, color: AppColors.cobalt, size: 16),
                      AppSpacing.hGap8,
                      Text('Video clip (zone entry to exit)', style: AppTypography.titleSmall),
                    ],
                  ),
                  AppSpacing.vGap12,
                  ViolationClip(eventId: event.id),
                ],
              ),
            );
    final journeyCard =
        (event.incidentId ?? '').isNotEmpty && event.siteId.isNotEmpty
            ? AppCard(
              padding: AppSpacing.p20,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Same person, other cameras', style: AppTypography.titleSmall),
                        Text('Every camera this person was followed on, and every violation linked to them.',
                            style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
                      ],
                    ),
                  ),
                  AppSpacing.hGap12,
                  OutlinedButton(
                    key: const Key('open-same-person-journey'),
                    onPressed: () => context.push('/incident/${event.siteId}/${event.incidentId}'),
                    child: const Text('Open journey'),
                  ),
                ],
              ),
            )
            : null;
    final historyCard =
        AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(AppIcons.timelineFilled, color: AppColors.emerald, size: 16),
                      AppSpacing.hGap8,
                      Text('History', style: AppTypography.titleSmall),
                    ],
                  ),
                  AppSpacing.vGap16,
                  _buildWorkflowStep(
                    stage: 'Current state: ${_title(event.state)}',
                    isComplete: true,
                    isCurrent: true,
                    actor: event.state.toUpperCase() == 'RESOLVED'
                        ? (event.resolvedBy ?? 'Unknown / not recorded')
                        : event.state.toUpperCase() == 'ACKNOWLEDGED'
                            ? (event.acknowledgedBy ?? 'Unknown / not recorded')
                            : 'Unknown / not recorded',
                    timestamp: event.state.toUpperCase() == 'RESOLVED'
                        ? (event.resolvedAt ?? 'Not recorded')
                        : event.state.toUpperCase() == 'ACKNOWLEDGED'
                            ? (event.acknowledgedAt ?? 'Not recorded')
                            : timeStr,
                    note: (event.notes ?? '').trim().isEmpty
                        ? 'No operator note recorded.' : event.notes!,
                  ),
                ],
              ),
            );
    final verdictCard = AlarmVerdictCard(violationId: event.id);
    final decisionCard =
        AppCard(
              padding: AppSpacing.p20,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Review decision',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.textSecondary,
                          fontSize: 10.5,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 0.5,
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: AppColors.canvas,
                          borderRadius: AppSpacing.roundedFull,
                          border: Border.all(color: AppColors.borderline),
                        ),
                        child: Text(
                          'Recorded',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: AppColors.textSecondary,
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
                    style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                  ),
                  AppSpacing.vGap12,
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.canvas,
                      borderRadius: AppSpacing.roundedMd,
                      border: Border.all(color: AppColors.borderline),
                    ),
                    child: TextField(
                      controller: noteController,
                      maxLines: 3,
                      style: TextStyle(
                        fontFamily: AppTypography.fontFamily,
                        fontSize: 13,
                        color: AppColors.textPrimary,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Enter reason or action details...',
                        hintStyle: TextStyle(color: AppColors.textMuted, fontSize: 13),
                        contentPadding: const EdgeInsets.all(12),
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
                            foregroundColor: AppColors.textPrimary,
                            backgroundColor: AppColors.canvas,
                            side: BorderSide(color: AppColors.borderline),
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'ACKNOWLEDGED'),
                          child: const Text('Acknowledge', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.canvas,
                            foregroundColor: AppColors.textPrimary,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            elevation: 0,
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'DISMISSED'),
                          child: const Text('Dismiss', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Expanded(
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.ink,
                            foregroundColor: AppColors.onInk,
                            padding: const EdgeInsets.symmetric(vertical: 11),
                            elevation: 0,
                            shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                          ),
                          onPressed: () => _execute(context, 'RESOLVED'),
                          child: const Text('Resolve', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 11)),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            );

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: const Text('Violation'),
        leading: IconButton(
          icon: const Icon(AppIcons.back),
          onPressed: () => context.canPop() ? context.pop() : context.go('/inbox'),
        ),
        actions: [
          if (isAdminUser(context))
            IconButton(
              key: const Key('delete-violation'),
              tooltip: 'Delete this violation',
              icon: const Icon(AppIcons.delete),
              onPressed: () async {
                if (await confirmAndDeleteViolation(context, event) && context.mounted) {
                  context.canPop() ? context.pop() : context.go('/inbox');
                }
              },
            ),
        ],
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: LayoutBuilder(
          builder: (context, constraints) {
            // Below medium width: the established single column.
            // At medium and up: two panes — the record (overview,
            // evidence, journey) on the left, the workflow (history,
            // verdict, decision) on the right — so the decision panel
            // no longer sits below the full evidence scroll.
            if (constraints.maxWidth < AppBreakpoints.medium) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: Reveal.stagger([
                  overviewCard,
                  AppSpacing.vGap16,
                  evidenceCard,
                  if (journeyCard != null) ...[
                    AppSpacing.vGap16,
                    journeyCard,
                  ],
                  AppSpacing.vGap16,
                  historyCard,
                  AppSpacing.vGap16,
                  verdictCard,
                  AppSpacing.vGap16,
                  decisionCard,
                ]),
              );
            }
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: Reveal.stagger([
                      overviewCard,
                      AppSpacing.vGap16,
                      evidenceCard,
                      if (journeyCard != null) ...[
                        AppSpacing.vGap16,
                        journeyCard,
                      ],
                    ]),
                  ),
                ),
                AppSpacing.hGap16,
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: Reveal.stagger([
                      historyCard,
                      AppSpacing.vGap16,
                      verdictCard,
                      AppSpacing.vGap16,
                      decisionCard,
                    ]),
                  ),
                ),
              ],
            );
          },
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
            isComplete ? AppIcons.check : AppIcons.radioUnchecked,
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

/// Display form of a workflow state such as NEW or ACKNOWLEDGED.
String _title(String state) => state.isEmpty
    ? state
    : state[0].toUpperCase() + state.substring(1).toLowerCase();


/// The display form of a role-rule code, as recorded on the violation
/// at decision time. Unknown codes read as stored.
String _ruleCodeLabel(String code) => switch (code) {
      'zone_access_denied' => 'Zone access denied',
      'ppe_mask_missing' => 'Mask missing',
      'ppe_hairnet_missing' => 'Hairnet missing',
      'dwell_over_limit' => 'Stayed over the dwell limit',
      _ => code.replaceAll(RegExp(r'[_.]+'), ' ').trim().toLowerCase(),
    };
