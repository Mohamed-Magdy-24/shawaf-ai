import 'package:go_router/go_router.dart';
import '../../../../core/ui/reveal.dart';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import '../../../../core/platform/clip_player.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../services/api_service.dart';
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
    if ((action == 'DISMISS' || action == 'DISMISSED') && note.length < 10) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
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
          SnackBar(content: Text('Action failed. Check your connection and permissions, then retry.'), backgroundColor: AppColors.sev1Red),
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

    final siteDisplay = event.siteName ?? (event.siteId.isNotEmpty ? event.siteId : 'Unknown site');
    final cameraDisplay = event.cameraName ?? (event.cameraId.isNotEmpty ? event.cameraId : 'Unknown camera');
    final isNew = event.state.toUpperCase() == 'NEW';

    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: const Text('Violation'),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.canPop() ? context.pop() : context.go('/inbox'),
        ),
      ),
      body: SingleChildScrollView(
        padding: AppSpacing.p20,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: Reveal.stagger([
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
                  Text(event.label, style: AppTypography.headlineMedium),
                  AppSpacing.vGap8,
                  Wrap(
                    spacing: 16,
                    runSpacing: 6,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.business, size: 14, color: AppColors.textMuted),
                          AppSpacing.hGap4,
                          Text('Site: $siteDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.videocam, size: 14, color: AppColors.cobalt),
                          AppSpacing.hGap4,
                          Text('Camera: $cameraDisplay', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.crop_free, size: 14, color: AppColors.textMuted),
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
                          Icon(Icons.person_outline, size: 16, color: AppColors.cobalt),
                          AppSpacing.hGap8,
                          Text(
                            '$personDisplayName ($personDisplayId)',
                            style: AppTypography.bodySmall.copyWith(color: AppColors.textPrimary, fontWeight: FontWeight.bold),
                          ),
                          AppSpacing.hGap8,
                          Text('View Dossier >', style: TextStyle(fontSize: 11, color: AppColors.cobalt, fontWeight: FontWeight.w600)),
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
                      Row(
                        children: [
                          Icon(Icons.camera_alt_outlined, color: AppColors.cobalt, size: 16),
                          AppSpacing.hGap8,
                          Text('Surveillance Snapshot', style: AppTypography.titleSmall),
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
                          event.metadata['confidence_known'] == true ? 'CONFIDENCE: ${(event.confidence * 100).toStringAsFixed(1)}%' : 'CONFIDENCE: UNKNOWN',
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
                      Icon(Icons.videocam_outlined, color: AppColors.cobalt, size: 16),
                      AppSpacing.hGap8,
                      Text('Video clip (zone entry to exit)', style: AppTypography.titleSmall),
                    ],
                  ),
                  AppSpacing.vGap12,
                  ViolationClip(eventId: event.id),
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
                  Row(
                    children: [
                      Icon(Icons.timeline, color: AppColors.emerald, size: 16),
                      AppSpacing.hGap8,
                      Text('Persisted Workflow State', style: AppTypography.titleSmall),
                    ],
                  ),
                  AppSpacing.vGap16,
                  _buildWorkflowStep(
                    stage: 'CURRENT STATE: ${event.state.toUpperCase()}',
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
                          color: AppColors.darkSurfaceRaised,
                          borderRadius: AppSpacing.roundedFull,
                          border: Border.all(color: AppColors.darkBorder),
                        ),
                        child: Text(
                          'AUDIT SIGNATURE',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: AppColors.mintOnDark,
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
                    style: AppTypography.bodySmall.copyWith(color: AppColors.textOnDarkMuted),
                  ),
                  AppSpacing.vGap12,
                  Container(
                    decoration: BoxDecoration(
                      color: AppColors.darkSurfaceDeep,
                      borderRadius: AppSpacing.roundedMd,
                      border: Border.all(color: AppColors.darkBorder),
                    ),
                    child: TextField(
                      controller: noteController,
                      maxLines: 3,
                      style: const TextStyle(
                        fontFamily: AppTypography.fontFamily,
                        fontSize: 13,
                        color: Colors.white,
                      ),
                      decoration: InputDecoration(
                        hintText: 'Enter reason or action details...',
                        hintStyle: TextStyle(color: AppColors.textOnDarkDim, fontSize: 13),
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
                            backgroundColor: AppColors.darkSurfaceRaised,
                            side: BorderSide(color: AppColors.darkBorder),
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
                            foregroundColor: AppColors.onInk,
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
                            foregroundColor: AppColors.surfaceDark,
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
          ]),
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

class ViolationSnapshot extends StatefulWidget {
  final SurveillanceEvent event;
  const ViolationSnapshot({super.key, required this.event});
  @override
  State<ViolationSnapshot> createState() => _ViolationSnapshotState();
}
class _ViolationSnapshotState extends State<ViolationSnapshot> {
  Future<List<int>>? _image;
  @override
  void initState() {
    super.initState();
    if ((widget.event.snapshotUrl ?? '').isNotEmpty && sl.isRegistered<ApiService>()) {
      _image = sl<ApiService>().getViolationSnapshot(widget.event.id);
    }
  }
  @override
  Widget build(BuildContext context) => SizedBox(height: 220, width: double.infinity,
    child: _image == null ? const Center(child: Text('No snapshot available for this violation'))
      : FutureBuilder<List<int>>(future: _image, builder: (context, state) {
        if (state.connectionState != ConnectionState.done) return const Center(child: CircularProgressIndicator());
        if (state.hasError || state.data == null) return const Center(child: Text('Snapshot unavailable. Check the evidence file and connection.'));
        return Image.memory(Uint8List.fromList(state.data!), fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Center(child: Text('Snapshot could not be decoded')));
      }));
}

/// Loads the recorded clip for a violation through the authenticated API and plays it.
class ViolationClip extends StatefulWidget {
  final String eventId;
  const ViolationClip({super.key, required this.eventId});
  @override
  State<ViolationClip> createState() => _ViolationClipState();
}

class _ViolationClipState extends State<ViolationClip> {
  Future<List<int>?>? _clip;

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _clip = sl.isRegistered<ApiService>() ? sl<ApiService>().getViolationClip(widget.eventId) : null;
  }

  @override
  Widget build(BuildContext context) {
    final clip = _clip;
    return SizedBox(
      height: 320,
      width: double.infinity,
      child: clip == null
          ? const Center(child: Text('Clip service not available'))
          : FutureBuilder<List<int>?>(
              future: clip,
              builder: (context, state) {
                if (state.connectionState != ConnectionState.done) {
                  return const Center(child: CircularProgressIndicator());
                }
                Widget retry(String msg) => Center(
                      child: Column(mainAxisSize: MainAxisSize.min, children: [
                        Text(msg, textAlign: TextAlign.center),
                        const SizedBox(height: 8),
                        OutlinedButton.icon(
                          onPressed: () => setState(_load),
                          icon: const Icon(Icons.refresh, size: 14),
                          label: const Text('CHECK AGAIN'),
                        ),
                      ]),
                    );
                if (state.hasError) return retry('Clip could not be loaded. Check the connection.');
                final data = state.data;
                if (data == null) {
                  return retry('No clip yet. It is saved when the person leaves the zone (up to 90 s), '
                      'and older alerts have none.');
                }
                return buildClipPlayer(Uint8List.fromList(data), widget.eventId);
              }),
    );
  }
}
