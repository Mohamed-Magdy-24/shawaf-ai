import '../../../../core/ui/adaptive_header.dart';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../../core/ui/load_gate.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';

/// Live Video Control Room Page: Light, dense B2B SaaS planner design language.
/// - Top nav & breadcrumb context with site pill.
/// - One dark charcoal filled card for Priority Focus Stream / PTZ Controls & Watchdog.
/// - High-density bento layout with camera switcher pills (black for active stream, muted gray for standby).
class LiveControlRoomPage extends StatefulWidget {
  const LiveControlRoomPage({super.key});

  @override
  State<LiveControlRoomPage> createState() => _LiveControlRoomPageState();
}

class _LiveControlRoomPageState extends State<LiveControlRoomPage> {
  int _selectedCameraIndex = 0;

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final site = siteState is SiteLoaded ? siteState.selectedSite : null;
        final siteCode = site?.code ?? '—';

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SingleChildScrollView(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: Reveal.stagger([
                _buildHeader(context, siteCode),
                AppSpacing.vGap20,
                BlocBuilder<CameraStreamCubit, CameraStreamState>(
                  builder: (context, camState) {
                    final cameras =
                        camState is CameraStreamLoaded ? camState.cameras : [];
                    if (camState is CameraStreamInitial || camState is CameraStreamLoading) {
                      return const SizedBox(height: 280, child: LoadGate(ready: false, child: SizedBox.shrink()));
                    }
                    if (cameras.isEmpty) {
                      return EmptyStateView(
                        icon: Icons.videocam_off_outlined,
                        title: 'No Cameras Monitored',
                        description:
                            'No active RTSP feeds attached to $siteCode.',
                        actionLabel: 'ADD CAMERA',
                        onAction: () => context.push('/cameras/add'),
                      );
                    }

                    final safeIndex =
                        _selectedCameraIndex.clamp(0, cameras.length - 1);
                    final activeCamera = cameras[safeIndex];

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final isWide = constraints.maxWidth > 960;
                        return Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Main Live Stream Viewport Column
                            Expanded(
                              flex: isWide ? 3 : 1,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  AppCard(
                                    padding: AppSpacing.p16,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        WebRtcViewport(
                                          camera: activeCamera,
                                          streamProfile: 'main',
                                          showBoundingBoxes: true,
                                          showTelemetryHud: true,
                                        ),
                                        AppSpacing.vGap16,
                                        Wrap(
                                          alignment: WrapAlignment.spaceBetween,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          spacing: 8,
                                          runSpacing: 4,
                                          children: [
                                            Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Container(
                                                  width: 8,
                                                  height: 8,
                                                  decoration: BoxDecoration(
                                                    color: AppColors.emerald,
                                                    shape: BoxShape.circle,
                                                  ),
                                                ),
                                                AppSpacing.hGap8,
                                                Text(
                                                  'STREAM STATUS: SEE PLAYER CONNECTION STATE',
                                                  style: AppTypography
                                                      .tabularMonoSmall
                                                      .copyWith(
                                                    color: AppColors.emerald,
                                                    fontWeight: FontWeight.bold,
                                                  ),
                                                ),
                                              ],
                                            ),
                                            Text(
                                              'AUDIO: DISABLED (SAFETY CONSOLE)',
                                              style: AppTypography
                                                  .tabularMonoSmall
                                                  .copyWith(
                                                      color: AppColors.dim),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  if (!isWide) ...[
                                    AppSpacing.vGap16,
                                    _buildDarkEmphasisCard(
                                        context, activeCamera),
                                    AppSpacing.vGap16,
                                    _buildCameraSwitcherCard(
                                        cameras, safeIndex),
                                  ],
                                ],
                              ),
                            ),
                            if (isWide) ...[
                              AppSpacing.hGap16,
                              SizedBox(
                                width: 340,
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    _buildDarkEmphasisCard(
                                        context, activeCamera),
                                    AppSpacing.vGap16,
                                    _buildCameraSwitcherCard(
                                        cameras, safeIndex),
                                  ],
                                ),
                              ),
                            ],
                          ],
                        );
                      },
                    );
                  },
                ),
              ]),
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, String siteCode) {
    return AdaptiveHeader(
      trailingWidth: 440,
      stackBelow: 900,
      lead: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Live Control Room', style: AppTypography.titleLarge),
              AppSpacing.hGap8,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.pillActiveBg,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Text(
                  siteCode,
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.pillActiveFg,
                    fontWeight: FontWeight.bold,
                    fontSize: 9.5,
                  ),
                ),
              ),
            ],
          ),
          AppSpacing.vGap4,
          Text(
            'Primary live video operations with low-latency WebRTC streaming and worker configuration reported separately.',
            style: AppTypography.bodySmall,
          ),
        ],
      ),
      trailing: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          AppButton(
            label: 'CAMERA WALL (GRID)',
            variant: ButtonVariant.outlined,
            icon: Icons.grid_view_outlined,
            onPressed: () => context.go('/camera-wall'),
          ),
          AppButton(
            label: '+ ONBOARD CAMERA',
            variant: ButtonVariant.primary,
            icon: Icons.add,
            onPressed: () => context.push('/cameras/add'),
          ),
        ],
      ),
    );
  }

  Widget _buildDarkEmphasisCard(BuildContext context, dynamic camera) {
    return AppCard(
      isDark: true,
      padding: AppSpacing.p20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 4,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                decoration: BoxDecoration(
                  color: AppColors.onDarkFaint,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Text(
                  'FOCUS CAMERA · LIVE PLAYER BELOW',
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.textOnDark,
                    fontSize: 9,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
              Text(
                camera.id,
                style: AppTypography.tabularMonoSmall.copyWith(
                  color: AppColors.cobaltLight,
                  fontWeight: FontWeight.bold,
                  fontSize: 10,
                ),
              ),
            ],
          ),
          AppSpacing.vGap12,
          Text(
            camera.name,
            style: AppTypography.titleMedium.copyWith(
              color: AppColors.textOnDark,
              fontWeight: FontWeight.bold,
            ),
          ),
          AppSpacing.vGap6,
          Text(
            'WebRTC displays video. Inference is a separate worker pipeline. Check worker runtime zones and event inbox for verified detection evidence.',
            style: AppTypography.bodySmall.copyWith(
              color: AppColors.textOnDarkSecondary,
              height: 1.4,
            ),
          ),
          AppSpacing.vGap16,
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              ElevatedButton.icon(
                icon: Icon(Icons.fullscreen,
                    size: 16, color: AppColors.fixedInk),
                label: const Text('CAMERA DETAILS'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.onInk,
                  foregroundColor: AppColors.fixedInk,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                  shape: const RoundedRectangleBorder(
                      borderRadius: AppSpacing.roundedSm),
                  elevation: 0,
                ),
                onPressed: () =>
                    context.push('/cameras/${camera.id}', extra: camera),
              ),
              OutlinedButton.icon(
                icon: Icon(Icons.emergency_recording,
                    size: 16, color: AppColors.onInk),
                label: const Text('WORKER ZONES'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.onInk,
                  backgroundColor: AppColors.onDarkFaint,
                  side: BorderSide(color: AppColors.darkBorder),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  textStyle: AppTypography.labelLarge.copyWith(
                    fontWeight: FontWeight.bold,
                    fontSize: 11,
                  ),
                  shape: const RoundedRectangleBorder(
                      borderRadius: AppSpacing.roundedSm),
                ),
                onPressed: () => context.push('/zones'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildCameraSwitcherCard(List<dynamic> cameras, int activeIndex) {
    return AppCard(
      padding: AppSpacing.p16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Available Cameras', style: AppTypography.titleSmall),
              Text(
                '${cameras.length} FEEDS',
                style: AppTypography.tabularMonoSmall.copyWith(
                  color: AppColors.textMuted,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ],
          ),
          AppSpacing.vGap12,
          ...cameras.asMap().entries.map((entry) {
            final idx = entry.key;
            final c = entry.value;
            final isSelected = idx == activeIndex;

            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => setState(() => _selectedCameraIndex = idx),
                  borderRadius: AppSpacing.roundedSm,
                  child: Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: isSelected ? AppColors.surface : AppColors.canvas,
                      borderRadius: AppSpacing.roundedSm,
                      border: Border.all(
                        color: isSelected
                            ? AppColors.primary
                            : AppColors.borderline,
                        width: isSelected ? 1.5 : 1.0,
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                c.name,
                                style: AppTypography.bodySmall.copyWith(
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                ),
                              ),
                              Text(
                                '${c.id} · ${c.fpsTargetLabel} FPS',
                                style: AppTypography.tabularMonoSmall.copyWith(
                                    fontSize: 10, color: AppColors.muted),
                              ),
                            ],
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: isSelected
                                ? AppColors.pillActiveBg
                                : AppColors.pillInactiveBg,
                            borderRadius: AppSpacing.roundedFull,
                          ),
                          child: Text(
                            isSelected ? 'LIVE' : 'STANDBY',
                            style: AppTypography.tabularMonoSmall.copyWith(
                              color: isSelected
                                  ? AppColors.pillActiveFg
                                  : AppColors.pillInactiveFg,
                              fontSize: 9,
                              fontWeight: FontWeight.bold,
                            ),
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
    );
  }
}
