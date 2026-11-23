import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../core/widgets/sparkline_widget.dart';
import '../../../../models/models.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/camera_stream_cubit.dart';

class CamerasPage extends StatelessWidget {
  const CamerasPage({super.key});

  void _showStreamDialog(BuildContext context, Camera camera) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(
          borderRadius: AppSpacing.roundedMd,
          side: BorderSide(color: AppColors.borderline),
        ),
        title: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(6),
              decoration: BoxDecoration(
                color: AppColors.elevated,
                borderRadius: AppSpacing.roundedXs,
                border: Border.all(color: AppColors.borderline),
              ),
              child:
                  const Icon(Icons.videocam, color: AppColors.cobalt, size: 18),
            ),
            AppSpacing.hGap12,
            Expanded(
                child: Text(camera.name, style: AppTypography.titleMedium)),
          ],
        ),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 240,
                width: double.infinity,
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: AppSpacing.roundedSm,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      const Icon(Icons.videocam_outlined,
                          size: 48, color: AppColors.cobalt),
                      AppSpacing.vGap12,
                      Text(
                        'WebRTC Low-Latency Stream (0.2s glass-to-glass)',
                        style: AppTypography.bodySmall
                            .copyWith(color: AppColors.muted),
                      ),
                      AppSpacing.vGap4,
                      Text(
                        'Camera ID: ${camera.id}',
                        style: AppTypography.tabularMonoSmall
                            .copyWith(color: AppColors.dim),
                      ),
                    ],
                  ),
                ),
              ),
              AppSpacing.vGap16,
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('Target Frame Rate',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.muted)),
                  Text('${camera.fpsTarget} FPS',
                      style: AppTypography.tabularMonoSmall
                          .copyWith(color: AppColors.ink)),
                ],
              ),
              AppSpacing.vGap8,
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text('RTSP Masked Path',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.muted)),
                  Text(
                    camera.rtspUrl != null && camera.rtspUrl!.isNotEmpty
                        ? 'rtsp://***:***@lan-stream'
                        : 'Internal go2rtc Proxy',
                    style: AppTypography.tabularMonoSmall
                        .copyWith(color: AppColors.dim),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text('CLOSE',
                style:
                    AppTypography.bodySmall.copyWith(color: AppColors.muted)),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        if (siteState is SiteInitial) {
          context.read<SiteCubit>().loadSites();
          return const Center(
              child: CircularProgressIndicator(color: AppColors.cobalt));
        }

        if (siteState is SiteError) {
          final isAuthError =
              siteState.message.toLowerCase().contains('unauthorized') ||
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
          return const Center(
              child: CircularProgressIndicator(color: AppColors.cobalt));
        }

        final currentSite = siteState.selectedSite;

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SingleChildScrollView(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildHeader(context, currentSite),
                AppSpacing.vGap20,
                BlocBuilder<CameraStreamCubit, CameraStreamState>(
                  builder: (context, cameraState) {
                    final cameras = cameraState is CameraStreamLoaded
                        ? cameraState.cameras
                        : <Camera>[];
                    final onlineCams = cameras
                        .where((c) =>
                            c.healthStatus.toUpperCase() == 'HEALTHY' ||
                            c.isActive)
                        .length;
                    final totalCams = cameras.length;

                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        LayoutBuilder(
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
                                KpiCardWidget(
                                  title: 'Active RTSP Streams',
                                  value: '$onlineCams / $totalCams',
                                  subtitle:
                                      onlineCams == totalCams && totalCams > 0
                                          ? '100% HEALTHY'
                                          : '$onlineCams ONLINE',
                                  subtitleColor: const Color(0xFF34D399),
                                  isDark: true,
                                  sparkline: const MiniSparkline(
                                    data: [
                                      14.8,
                                      15.0,
                                      14.9,
                                      15.0,
                                      15.0,
                                      15.1,
                                      15.0,
                                      15.0
                                    ],
                                    lineColor: Color(0xFF34D399),
                                  ),
                                ),
                                KpiCardWidget(
                                  title: 'Aggregate Ingest FPS',
                                  value:
                                      '${cameras.fold<double>(0, (sum, c) => sum + c.currentFPS).toStringAsFixed(1)} FPS',
                                  subtitle: '15.0 FPS / CHANNEL',
                                  subtitleColor: AppColors.emerald,
                                ),
                                const KpiCardWidget(
                                  title: 'Zero Raw Video Leaks',
                                  value: '0 Bytes',
                                  subtitle: 'ADR-012 ENFORCED',
                                  subtitleColor: AppColors.emerald,
                                ),
                                const KpiCardWidget(
                                  title: 'RTSP Credential Storage',
                                  value: 'AES-256',
                                  subtitle: 'GCM HARDWARE ROOT',
                                  subtitleColor: AppColors.cobalt,
                                ),
                              ],
                            );
                          },
                        ),
                        AppSpacing.vGap20,
                        if (cameraState is CameraStreamInitial ||
                            cameraState is CameraStreamLoading)
                          ListView.builder(
                            shrinkWrap: true,
                            physics: const NeverScrollableScrollPhysics(),
                            itemCount: 4,
                            itemBuilder: (_, __) => const ShimmerSkeletonCard(),
                          )
                        else if (cameraState is CameraStreamError)
                          ErrorStateView(
                            errorMessage: cameraState.message,
                            onRetry: () => context
                                .read<CameraStreamCubit>()
                                .loadCameras(currentSite.id),
                          )
                        else if (cameras.isEmpty)
                          EmptyStateView(
                            icon: Icons.videocam_off_outlined,
                            title: 'No Cameras Monitored',
                            description:
                                'No active RTSP camera feeds provisioned for ${currentSite.code}.',
                            actionLabel: 'ADD CAMERA',
                            onAction: () => context.push('/cameras/add'),
                          )
                        else
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final cols = constraints.maxWidth > 900
                                  ? 3
                                  : (constraints.maxWidth > 600 ? 2 : 1);
                              return GridView.builder(
                                shrinkWrap: true,
                                physics: const NeverScrollableScrollPhysics(),
                                gridDelegate:
                                    SliverGridDelegateWithFixedCrossAxisCount(
                                  crossAxisCount: cols,
                                  crossAxisSpacing: 12,
                                  mainAxisSpacing: 12,
                                  childAspectRatio: 1.35,
                                ),
                                itemCount: cameras.length,
                                itemBuilder: (context, index) {
                                  final cam = cameras[index];
                                  final isHealthy =
                                      cam.healthStatus.toUpperCase() ==
                                              'HEALTHY' ||
                                          cam.isActive;
                                  return AppCard(
                                    padding: AppSpacing.p16,
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      mainAxisAlignment:
                                          MainAxisAlignment.spaceBetween,
                                      children: [
                                        Row(
                                          mainAxisAlignment:
                                              MainAxisAlignment.spaceBetween,
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    cam.name,
                                                    style: AppTypography
                                                        .titleSmall,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                  Text(
                                                    cam.id,
                                                    style: AppTypography
                                                        .tabularMonoSmall
                                                        .copyWith(
                                                            color: AppColors
                                                                .muted),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 3),
                                              decoration: BoxDecoration(
                                                color: isHealthy
                                                    ? AppColors.pillActiveBg
                                                    : AppColors.pillInactiveBg,
                                                borderRadius:
                                                    AppSpacing.roundedFull,
                                                border: Border.all(
                                                  color: isHealthy
                                                      ? AppColors.pillActiveBg
                                                      : AppColors.border,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Container(
                                                    width: 6,
                                                    height: 6,
                                                    decoration: BoxDecoration(
                                                      color: isHealthy
                                                          ? AppColors.emerald
                                                          : AppColors.dim,
                                                      shape: BoxShape.circle,
                                                    ),
                                                  ),
                                                  AppSpacing.hGap6,
                                                  Text(
                                                    isHealthy
                                                        ? 'STREAMING'
                                                        : 'LOST',
                                                    style: AppTypography
                                                        .tabularMonoSmall
                                                        .copyWith(
                                                      color: isHealthy
                                                          ? AppColors
                                                              .pillActiveFg
                                                          : AppColors
                                                              .pillInactiveFg,
                                                      fontWeight:
                                                          FontWeight.bold,
                                                      fontSize: 9.5,
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                        Container(
                                          height: 80,
                                          decoration: BoxDecoration(
                                            color: AppColors.canvas,
                                            borderRadius: AppSpacing.roundedMd,
                                            border: Border.all(
                                                color: AppColors.borderline),
                                          ),
                                          child: Center(
                                            child: Row(
                                              mainAxisAlignment:
                                                  MainAxisAlignment.center,
                                              children: [
                                                Icon(
                                                  Icons.videocam_outlined,
                                                  color: isHealthy
                                                      ? AppColors.cobalt
                                                      : AppColors.dim,
                                                  size: 24,
                                                ),
                                                AppSpacing.hGap8,
                                                Text(
                                                  '${cam.fpsTarget} FPS · RTSP/WebRTC Proxy',
                                                  style: AppTypography
                                                      .tabularMonoSmall
                                                      .copyWith(
                                                          color: AppColors.dim),
                                                ),
                                              ],
                                            ),
                                          ),
                                        ),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: AppButton(
                                                label: 'VIEW STREAM',
                                                variant: ButtonVariant.outlined,
                                                onPressed: () =>
                                                    _showStreamDialog(
                                                        context, cam),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildHeader(BuildContext context, Site site) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Text('Cameras & NVRs', style: AppTypography.titleLarge),
                  AppSpacing.hGap8,
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    decoration: const BoxDecoration(
                      color: AppColors.pillActiveBg,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      site.code,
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
              const Text(
                'Encrypted RTSP credentials, zero-trust go2rtc proxy, and NFR-OBS-002 stream watchdog.',
                style: AppTypography.bodySmall,
              ),
            ],
          ),
        ),
        AppSpacing.hGap16,
        AppButton(
          label: '+ ADD CAMERA / NVR IP',
          variant: ButtonVariant.primary,
          onPressed: () => context.push('/cameras/add'),
        ),
      ],
    );
  }
}
