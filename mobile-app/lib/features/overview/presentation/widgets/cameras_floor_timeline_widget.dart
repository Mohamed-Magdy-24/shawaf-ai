import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../models/models.dart';

/// "Cameras on the Floor" Grid: Camera/site rows plotted across a 24-hour horizontal
/// time axis with violation chips/pills positioned on it (Gantt view).
class CamerasFloorTimelineWidget extends StatelessWidget {
  final List<Camera> cameras;
  final List<SurveillanceEvent> alerts;
  final Site site;

  const CamerasFloorTimelineWidget({
    super.key,
    required this.cameras,
    required this.alerts,
    required this.site,
  });

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context),
          AppSpacing.vGap16,
          if (cameras.isEmpty)
            _buildEmptyState(context)
          else
            _buildTimelineGrid(context),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Icon(Icons.view_timeline_outlined, size: 18, color: AppColors.cobalt),
                  AppSpacing.hGap8,
                  const Text('Cameras on the Floor — 24h Timeline', style: AppTypography.titleMedium),
                  AppSpacing.hGap8,
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      'GANTT VIEW',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.pillActiveFg,
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'Live continuous surveillance tracks with positioned safety violations and optical breach pills.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap16,
        // Legend
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            _buildLegendItem('Active (NEW)', AppColors.pillActiveBg, AppColors.pillActiveFg),
            _buildLegendItem('Acknowledged', AppColors.pillInactiveBg, AppColors.pillInactiveFg),
            _buildLegendItem('Live 15 FPS', const Color(0xFFDCFCE7), const Color(0xFF16A34A)),
          ],
        ),
      ],
    );
  }

  Widget _buildLegendItem(String label, Color bg, Color fg) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: AppSpacing.roundedFull,
        border: Border.all(color: AppColors.border, width: 0.5),
      ),
      child: Text(
        label,
        style: AppTypography.tabularMonoSmall.copyWith(
          color: fg,
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Container(
      padding: AppSpacing.p24,
      alignment: Alignment.center,
      child: Column(
        children: [
          const Icon(Icons.videocam_off_outlined, size: 36, color: AppColors.dim),
          AppSpacing.vGap12,
          const Text('No Cameras Onboarded for Timeline', style: AppTypography.titleSmall),
          AppSpacing.vGap6,
          Text(
            'Floor timeline will appear automatically once cameras are paired to ${site.code}.',
            style: AppTypography.bodySmall,
          ),
        ],
      ),
    );
  }

  Widget _buildTimelineGrid(BuildContext context) {
    const timeLabels = ['00:00', '03:00', '06:00', '09:00', '12:00', '15:00', '18:00', '21:00', '24:00'];
    const leftColWidth = 190.0;

    return LayoutBuilder(
      builder: (context, constraints) {
        final totalWidth = constraints.maxWidth;
        final trackWidth = (totalWidth - leftColWidth - 16).clamp(300.0, 1600.0);

        return SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: leftColWidth + trackWidth + 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // Timeline Hour Axis Header
                Container(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  decoration: const BoxDecoration(
                    color: AppColors.elevated,
                    borderRadius: AppSpacing.roundedSm,
                    border: Border(bottom: BorderSide(color: AppColors.borderline)),
                  ),
                  child: Row(
                    children: [
                      const SizedBox(
                        width: leftColWidth,
                        child: Padding(
                          padding: EdgeInsets.only(left: 8.0),
                          child: Text(
                            'CAMERA / SITE ROW',
                            style: TextStyle(
                              color: AppColors.textMuted,
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              fontFamily: 'JetBrains Mono',
                              letterSpacing: 0.5,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: trackWidth,
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: timeLabels
                              .map(
                                (t) => Text(
                                  t,
                                  style: const TextStyle(
                                    color: AppColors.textMuted,
                                    fontSize: 10,
                                    fontFamily: 'JetBrains Mono',
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              )
                              .toList(),
                        ),
                      ),
                    ],
                  ),
                ),
                AppSpacing.vGap8,
                // Camera Rows
                ...cameras.map((cam) {
                  // Filter alerts strictly matching this camera
                  final camAlerts = alerts.where((a) => a.cameraId == cam.id).toList();

                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4.0),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        // Left Column: Camera info
                        SizedBox(
                          width: leftColWidth,
                          child: Row(
                            children: [
                              Container(
                                width: 8,
                                height: 8,
                                decoration: const BoxDecoration(
                                  color: AppColors.emerald,
                                  shape: BoxShape.circle,
                                ),
                              ),
                              AppSpacing.hGap8,
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      cam.name,
                                      style: AppTypography.titleSmall.copyWith(fontSize: 12),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    Text(
                                      '${cam.id} · ${cam.fpsTarget.toStringAsFixed(0)} FPS',
                                      style: AppTypography.tabularMonoSmall.copyWith(
                                        fontSize: 9.5,
                                        color: AppColors.textMuted,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 16),
                        // Right Column: Timeline track with positioned violation pills
                        Expanded(
                          child: SizedBox(
                            height: 48,
                            child: Stack(
                              alignment: Alignment.centerLeft,
                              children: [
                                // Background Track with hour grid lines
                                Container(
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: const Color(0xFFF9F9F7),
                                    borderRadius: AppSpacing.roundedSm,
                                    border: Border.all(color: AppColors.borderline),
                                  ),
                                  child: Row(
                                    children: List.generate(
                                      timeLabels.length - 1,
                                      (i) => Expanded(
                                        child: Container(
                                          decoration: const BoxDecoration(
                                            border: Border(
                                              right: BorderSide(
                                                color: Color(0xFFEDECE6),
                                                width: 1.0,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                // Base Continuous Coverage Strip
                                Positioned(
                                  left: 4,
                                  right: 4,
                                  top: 18,
                                  child: Container(
                                    height: 4,
                                    decoration: BoxDecoration(
                                      color: const Color(0xFFBBF7D0),
                                      borderRadius: BorderRadius.circular(2),
                                    ),
                                  ),
                                ),
                                // Current Time Marker (e.g. 14:00 UTC = ~58%)
                                Positioned(
                                  left: trackWidth * 0.58,
                                  top: 2,
                                  bottom: 2,
                                  child: Container(
                                    width: 1.5,
                                    color: AppColors.cobalt,
                                  ),
                                ),
                                if (camAlerts.isEmpty)
                                  Positioned(
                                    left: trackWidth * 0.35,
                                    child: Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: AppColors.successGlow,
                                        borderRadius: AppSpacing.roundedFull,
                                        border: Border.all(color: const Color(0xFFBBF7D0), width: 0.5),
                                      ),
                                      child: Row(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          const Icon(Icons.check_circle_outline, size: 10, color: AppColors.emerald),
                                          AppSpacing.hGap4,
                                          Text(
                                            '100% COMPLIANT · ZERO BREACHES',
                                            style: AppTypography.tabularMonoSmall.copyWith(
                                              fontSize: 9,
                                              fontWeight: FontWeight.bold,
                                              color: AppColors.emerald,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  )
                                else
                                  ...camAlerts.asMap().entries.map((alertEntry) {
                                    final alertIdx = alertEntry.key;
                                    final alert = alertEntry.value;
                                    final utcTime = alert.occurredAt.toUtc();
                                    final double minuteOfDay = (utcTime.hour * 60 + utcTime.minute).toDouble();
                                    final double fraction = (minuteOfDay / (24 * 60)).clamp(0.04, 0.84);
                                    final double pillLeft = fraction * trackWidth;

                                    final isNew = alert.state.toUpperCase() == 'NEW';
                                    final timeStr = '${utcTime.hour.toString().padLeft(2, '0')}:${utcTime.minute.toString().padLeft(2, '0')} UTC';
                                    final shortType = alert.eventType.replaceAll('_', ' ');

                                    // Stagger alternating pills vertically if multiple alerts exist on same camera
                                    final double? topOffset = camAlerts.length > 1
                                        ? (alertIdx.isEven ? 3.0 : null)
                                        : null;
                                    final double? bottomOffset = camAlerts.length > 1
                                        ? (alertIdx.isOdd ? 3.0 : null)
                                        : null;

                                    return Positioned(
                                      left: pillLeft,
                                      top: topOffset,
                                      bottom: bottomOffset,
                                      child: Material(
                                        color: Colors.transparent,
                                        child: InkWell(
                                          onTap: () => context.push('/alerts/${alert.id}', extra: alert),
                                          borderRadius: AppSpacing.roundedFull,
                                          child: Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                                            decoration: BoxDecoration(
                                              color: isNew ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
                                              borderRadius: AppSpacing.roundedFull,
                                              border: Border.all(
                                                color: isNew ? AppColors.crimson : AppColors.border,
                                                width: 1.0,
                                              ),
                                              boxShadow: const [
                                                BoxShadow(
                                                  color: Color(0x10000000),
                                                  blurRadius: 3,
                                                  offset: Offset(0, 1),
                                                ),
                                              ],
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(
                                                  width: 5,
                                                  height: 5,
                                                  decoration: BoxDecoration(
                                                    color: alert.severity == 'SEV1' ? AppColors.sev1Red : AppColors.sev2Amber,
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                                AppSpacing.hGap4,
                                                Text(
                                                  '${alert.severity} $shortType · $timeStr',
                                                  style: AppTypography.tabularMonoSmall.copyWith(
                                                    color: isNew ? AppColors.pillActiveFg : AppColors.pillInactiveFg,
                                                    fontSize: 9.5,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                      ),
                                    );
                                  }),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ],
            ),
          ),
        );
      },
    );
  }
}
