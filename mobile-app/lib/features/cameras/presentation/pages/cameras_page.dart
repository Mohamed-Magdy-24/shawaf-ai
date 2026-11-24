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
import '../../../../models/models.dart';
import '../../../overview/presentation/widgets/kpi_card_widget.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/camera_stream_cubit.dart';

class CamerasPage extends StatelessWidget {
  const CamerasPage({super.key});

  void _showStreamDialog(BuildContext context, Camera camera) {
    context.push('/cameras/${camera.id}', extra: camera);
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
                        .where(
                            (c) => c.healthStatus.toUpperCase() == 'STREAMING')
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
                                ),
                                KpiCardWidget(
                                  title: 'Aggregate Ingest FPS',
                                  value:
                                      '${cameras.fold<double>(0, (sum, c) => sum + c.currentFPS).toStringAsFixed(1)} FPS',
                                  subtitle: 'LAST STORED WORKER MEASUREMENT',
                                  subtitleColor: AppColors.emerald,
                                ),
                                const KpiCardWidget(
                                  title: 'Raw Video Egress',
                                  value: 'Not measured',
                                  subtitle: 'NO NETWORK CAPTURE HERE',
                                  subtitleColor: AppColors.emerald,
                                ),
                                const KpiCardWidget(
                                  title: 'RTSP Credential Storage',
                                  value: 'AES-GCM URL',
                                  subtitle: 'LOCAL DATABASE LIMITATION',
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
                                          'STREAMING';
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
                                                  'Configured target: ${cam.fpsTarget} FPS',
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
                'Camera inventory, explicit inference control and last stored worker health. Camera URLs are encrypted in the database; keep the local encryption key safe.',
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
