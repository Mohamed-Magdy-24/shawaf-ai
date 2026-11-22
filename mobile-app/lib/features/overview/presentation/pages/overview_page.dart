import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/severity_badge.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../employees/presentation/cubit/employee_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../widgets/camera_feed_card_widget.dart';
import '../widgets/cameras_floor_timeline_widget.dart';
import '../widgets/kpi_card_widget.dart';

/// Dashboard Overview Page: Light, dense B2B SaaS planner design language.
/// - 4-card KPI strip: First card inverted dark charcoal (#1C1D1F) with mini sparkline, 3 pale white cards.
/// - "Cameras on the floor" grid: Camera/site rows plotted across a 24-hour horizontal time axis with violation pills (Gantt view).
/// - One dark charcoal filled card: "Latest critical alert / Next action required" panel.
/// - Dense bento body with live camera monitors and recent audit list.
class OverviewPage extends StatelessWidget {
  const OverviewPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        if (siteState is SiteInitial) {
          context.read<SiteCubit>().loadSites();
          return ListView.builder(
            padding: AppSpacing.p20,
            itemCount: 4,
            itemBuilder: (_, __) => const ShimmerSkeletonCard(),
          );
        }

        if (siteState is SiteError) {
          final isAuthError = siteState.message.toLowerCase().contains('unauthorized') ||
              siteState.message.toLowerCase().contains('401') ||
              siteState.message.toLowerCase().contains('session expired');
          return ErrorStateView(
            errorMessage: siteState.message,
            actionLabel: isAuthError ? 'SIGN IN' : 'RETRY',
            onRetry: () {
              if (isAuthError) {
                context.go('/login');
              } else {
                context.read<SiteCubit>().loadSites();
              }
            },
          );
        }

        if (siteState is! SiteLoaded) {
          return ListView.builder(
            padding: AppSpacing.p20,
            itemCount: 4,
            itemBuilder: (_, __) => const ShimmerSkeletonCard(),
          );
        }

        final currentSite = siteState.selectedSite;

        return SingleChildScrollView(
          padding: AppSpacing.p20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildHeader(context, currentSite),
              AppSpacing.vGap20,
              _buildKpiStrip(context, currentSite),
              AppSpacing.vGap20,
              _buildTimelineSection(context, currentSite),
              AppSpacing.vGap20,
              _buildBentoBody(context, currentSite),
            ],
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, Site site) {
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
                  const Text('Floor Operations & Incident Planner', style: AppTypography.titleLarge),
                  AppSpacing.hGap8,
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      site.code,
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color: AppColors.pillActiveFg,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap4,
              const Text(
                'On-premise edge telemetry, active safety zones, and real-time incident queue.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        Row(
          children: [
            AppButton(
              label: '+ ADD CAMERA / NVR IP',
              variant: ButtonVariant.primary,
              onPressed: () => context.push('/cameras/add'),
            ),
            AppSpacing.hGap8,
            AppButton(
              label: '+ ENROLL WORKER',
              variant: ButtonVariant.outlined,
              onPressed: () => context.go('/employees'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildKpiStrip(BuildContext context, Site site) {
    return BlocBuilder<CameraStreamCubit, CameraStreamState>(
      builder: (context, camState) {
        return BlocBuilder<AlertInboxCubit, AlertInboxState>(
          builder: (context, alertState) {
            return BlocBuilder<EmployeeCubit, EmployeeState>(
              builder: (context, empState) {
                final totalCams = camState is CameraStreamLoaded ? camState.cameras.length : 0;
                final onlineCams = camState is CameraStreamLoaded
                    ? camState.cameras.where((c) => c.healthStatus.toUpperCase() == 'HEALTHY' || c.isActive).length
                    : 0;
                final lostCams = totalCams - onlineCams;

                final alerts = alertState is AlertInboxLoaded
                    ? alertState.alerts
                    : (alertState is AlertInboxDegradedOffline ? alertState.cachedAlerts : <SurveillanceEvent>[]);
                final sev1Count = alerts.where((a) => a.severity.toUpperCase() == 'SEV1' && a.state.toUpperCase() != 'RESOLVED').length;

                final staffCount = empState is EmployeeLoaded ? empState.presence.length : 0;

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
                        // Card 1: Inverted dark charcoal (#1C1D1F) with mini sparkline
                        KpiCardWidget(
                          title: 'Active Streams',
                          value: '$onlineCams / $totalCams',
                          subtitle: lostCams > 0 ? '$lostCams LOST' : '100% HEALTHY',
                          subtitleColor: lostCams > 0 ? AppColors.amber : const Color(0xFF34D399),
                          isDark: true,
                          sparkline: const MiniSparkline(
                            data: [14.8, 15.0, 14.9, 15.0, 15.1, 15.0, 15.0, 14.8, 15.0, 15.0],
                            lineColor: Color(0xFF34D399),
                          ),
                        ),
                        // Card 2: Pale white card
                        KpiCardWidget(
                          title: 'Open SEV1 Alerts',
                          value: '$sev1Count',
                          valueColor: sev1Count > 0 ? AppColors.crimson : AppColors.textPrimary,
                          subtitle: sev1Count > 0 ? 'CRITICAL ACTION' : 'ZERO UNRESOLVED',
                          subtitleColor: sev1Count > 0 ? AppColors.crimson : AppColors.textMuted,
                        ),
                        // Card 3: Pale white card
                        KpiCardWidget(
                          title: 'Identified Staff',
                          value: '$staffCount',
                          subtitle: 'ON-SITE VERIFIED',
                          subtitleColor: AppColors.emerald,
                        ),
                        // Card 4: Pale white card
                        const KpiCardWidget(
                          title: 'Edge API Latency (p95)',
                          value: '3.6 ms',
                          valueColor: AppColors.emerald,
                          subtitle: 'TARGET <=10ms',
                          subtitleColor: AppColors.textMuted,
                        ),
                      ],
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildTimelineSection(BuildContext context, Site site) {
    return BlocBuilder<CameraStreamCubit, CameraStreamState>(
      builder: (context, camState) {
        return BlocBuilder<AlertInboxCubit, AlertInboxState>(
          builder: (context, alertState) {
            final cameras = camState is CameraStreamLoaded ? camState.cameras : <Camera>[];
            final alerts = alertState is AlertInboxLoaded
                ? alertState.alerts
                : (alertState is AlertInboxDegradedOffline ? alertState.cachedAlerts : <SurveillanceEvent>[]);

            return CamerasFloorTimelineWidget(
              cameras: cameras,
              alerts: alerts,
              site: site,
            );
          },
        );
      },
    );
  }

  Widget _buildBentoBody(BuildContext context, Site site) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final isWide = constraints.maxWidth > 1024;
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              flex: isWide ? 2 : 1,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildLatestCriticalAlertCard(context, site),
                  AppSpacing.vGap20,
                  _buildCameraFeedGrid(context, site),
                ],
              ),
            ),
            if (isWide) ...[
              AppSpacing.hGap16,
              SizedBox(
                width: 380,
                child: _buildRecentAlertsCard(context, site),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildLatestCriticalAlertCard(BuildContext context, Site site) {
    return BlocBuilder<AlertInboxCubit, AlertInboxState>(
      builder: (context, alertState) {
        SurveillanceEvent? latestSev1;
        if (alertState is AlertInboxLoaded && alertState.alerts.isNotEmpty) {
          latestSev1 = alertState.alerts.firstWhere(
            (a) => a.severity.toUpperCase() == 'SEV1',
            orElse: () => alertState.alerts.first,
          );
        }

        final eventTitle = latestSev1 != null
            ? '${latestSev1.eventType.replaceAll('_', ' ')}: Hazard Zone North'
            : 'ZONE_INTRUSION: Danger Perimeter North';
        final cameraId = latestSev1?.cameraId ?? 'bnf_cam_01';
        final alertId = latestSev1?.id ?? 'evt-001';

        return AppCard(
          isDark: true,
          padding: AppSpacing.p20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: const BoxDecoration(
                          color: AppColors.sev1Red,
                          borderRadius: AppSpacing.roundedFull,
                        ),
                        child: Text(
                          'NEXT UP: CRITICAL ALERT',
                          style: AppTypography.tabularMonoSmall.copyWith(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                            letterSpacing: 0.5,
                          ),
                        ),
                      ),
                      AppSpacing.hGap8,
                      Text(
                        '14m ago · 00:30 UTC',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.textOnDarkMuted,
                          fontSize: 11,
                        ),
                      ),
                    ],
                  ),
                  Text(
                    cameraId,
                    style: AppTypography.tabularMonoSmall.copyWith(
                      color: const Color(0xFF60A5FA),
                      fontWeight: FontWeight.bold,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
              AppSpacing.vGap12,
              Text(
                eventTitle,
                style: AppTypography.titleLarge.copyWith(
                  color: AppColors.textOnDark,
                  fontWeight: FontWeight.bold,
                ),
              ),
              AppSpacing.vGap6,
              Text(
                'Identified: Ahmed Hassan (EMP-1042) · Repeat Offender (4 in 7d)\nSubject entered crane exclusion sweep radius without field marshal escort. Optical flow detected boundary breach with 98% AI confidence.',
                style: AppTypography.bodySmall.copyWith(
                  color: const Color(0xFFD4D4D8),
                  height: 1.4,
                ),
              ),
              AppSpacing.vGap16,
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    icon: const Icon(Icons.security, size: 16, color: Color(0xFF1C1D1F)),
                    label: const Text('ACKNOWLEDGE & DISPATCH FIELD SECURITY'),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.white,
                      foregroundColor: const Color(0xFF1C1D1F),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      textStyle: AppTypography.labelLarge.copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: 11.5,
                      ),
                      shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                      elevation: 0,
                    ),
                    onPressed: () {
                      if (latestSev1 != null) {
                        context.push('/alerts/$alertId', extra: latestSev1);
                      }
                    },
                  ),
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.white,
                      side: const BorderSide(color: Color(0xFF3F3F46)),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                      textStyle: AppTypography.labelLarge.copyWith(
                        fontWeight: FontWeight.bold,
                        fontSize: 11.5,
                      ),
                      shape: const RoundedRectangleBorder(borderRadius: AppSpacing.roundedSm),
                    ),
                    onPressed: () => context.go('/camera-wall'),
                    child: const Text('OPEN LIVE WALL'),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCameraFeedGrid(BuildContext context, Site site) {
    return BlocBuilder<CameraStreamCubit, CameraStreamState>(
      builder: (context, state) {
        if (state is CameraStreamLoading || state is CameraStreamInitial) {
          return const Center(child: CircularProgressIndicator(color: AppColors.primary));
        }
        if (state is CameraStreamError) {
          return ErrorStateView(
            errorMessage: state.message,
            onRetry: () => context.read<CameraStreamCubit>().loadCameras(site.id),
          );
        }

        final cameras = (state as CameraStreamLoaded).cameras;
        if (cameras.isEmpty) {
          return AppCard(
            padding: AppSpacing.p24,
            child: Center(
              child: Column(
                children: [
                  const Icon(Icons.videocam_off_outlined, size: 40, color: AppColors.dim),
                  AppSpacing.vGap12,
                  const Text('No Cameras Onboarded for this Site', style: AppTypography.titleSmall),
                  AppSpacing.vGap8,
                  AppButton(
                    label: '+ ONBOARD FIRST CAMERA',
                    variant: ButtonVariant.primary,
                    onPressed: () => context.push('/cameras/add'),
                  ),
                ],
              ),
            ),
          );
        }

        return LayoutBuilder(
          builder: (context, constraints) {
            final cols = constraints.maxWidth > 640 ? 2 : 1;
            return GridView.builder(
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: cols,
                crossAxisSpacing: 12,
                mainAxisSpacing: 12,
                childAspectRatio: 1.45,
              ),
              itemCount: cameras.length,
              itemBuilder: (context, index) {
                final cam = cameras[index];
                return CameraFeedCardWidget(
                  camera: cam,
                  activeZone: 'Zone ${index + 1}',
                  identifiedSubject: null,
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildRecentAlertsCard(BuildContext context, Site site) {
    return BlocBuilder<AlertInboxCubit, AlertInboxState>(
      builder: (context, state) {
        List<SurveillanceEvent> alerts = [];
        if (state is AlertInboxLoaded) {
          alerts = state.alerts;
        } else if (state is AlertInboxDegradedOffline) {
          alerts = state.cachedAlerts;
        }

        final recentAlerts = alerts.take(5).toList();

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
                    const Text('Recent Site Alerts', style: AppTypography.titleSmall),
                    InkWell(
                      onTap: () => context.go('/inbox'),
                      child: Text(
                        'View All',
                        style: AppTypography.tabularMonoSmall.copyWith(
                          color: AppColors.cobalt,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 1, color: AppColors.borderline),
              if (recentAlerts.isEmpty)
                const Padding(
                  padding: AppSpacing.p32,
                  child: Center(
                    child: Text('No active incidents reported', style: AppTypography.bodySmall),
                  ),
                )
              else
                ListView.separated(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  itemCount: recentAlerts.length,
                  separatorBuilder: (_, __) => const Divider(height: 1, color: AppColors.borderline),
                  itemBuilder: (context, index) {
                    final a = recentAlerts[index];
                    return InkWell(
                      onTap: () => context.push('/alerts/${a.id}', extra: a),
                      child: Padding(
                        padding: AppSpacing.p12,
                        child: Row(
                          children: [
                            SeverityBadge(severity: a.severity),
                            AppSpacing.hGap12,
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    a.eventType,
                                    style: AppTypography.titleSmall,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  Text(
                                    '${a.cameraId} · ${a.state.toUpperCase()}',
                                    style: AppTypography.tabularMonoSmall,
                                  ),
                                ],
                              ),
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
      },
    );
  }
}
