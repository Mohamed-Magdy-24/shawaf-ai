import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import '../../../cameras/presentation/widgets/camera_admin_actions.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../../core/ui/load_gate.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';

class CameraWallPage extends StatelessWidget {
  const CameraWallPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final siteCode = siteState is SiteLoaded ? siteState.selectedSite.code : '—';

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: SingleChildScrollView(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: Reveal.stagger([
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Text('Camera Wall Grid', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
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
                            'All cameras at once. A stream that drops reconnects on its own.',
                            style: AppTypography.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    AppSpacing.hGap12,
                    Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                          decoration: BoxDecoration(
                            color: AppColors.canvas,
                            borderRadius: AppSpacing.roundedFull,
                            border: Border.all(color: AppColors.borderline),
                          ),
                          child: BlocBuilder<CameraStreamCubit, CameraStreamState>(
                            builder: (context, camState) {
                              final n = camState is CameraStreamLoaded ? camState.cameras.length : 0;
                              return Text('$n CAMERA${n == 1 ? '' : 'S'}', style: AppTypography.tabularMonoSmall);
                            },
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
                AppSpacing.vGap20,
                BlocBuilder<CameraStreamCubit, CameraStreamState>(
                  builder: (context, camState) {
                    final cameras = camState is CameraStreamLoaded ? camState.cameras : [];
                    if (camState is CameraStreamInitial || camState is CameraStreamLoading) {
                      return const SizedBox(height: 280, child: LoadGate(ready: false, child: SizedBox.shrink()));
                    }
                    if (cameras.isEmpty) {
                      return EmptyStateView(
                        icon: Icons.grid_view_rounded,
                        title: 'No Cameras Available',
                        description: 'Attach cameras to populate the camera wall grid.',
                        actionLabel: 'Refresh',
                        onAction: () {
                          if (siteState is SiteLoaded) {
                            context.read<CameraStreamCubit>().loadCameras(siteState.selectedSite.id);
                          }
                        },
                      );
                    }

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        final cols = constraints.maxWidth >= 1200 ? 3 : (constraints.maxWidth >= 600 ? 2 : 1);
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
                            return AppCard(
                              padding: AppSpacing.p12,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  InkWell(
                                    onTap: () => context.push('/cameras/${cam.id}', extra: cam),
                                    borderRadius: AppSpacing.roundedXs,
                                    child: Row(
                                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                      children: [
                                        Flexible(
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Flexible(child: Text(cam.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.titleSmall)),
                                              AppSpacing.hGap6,
                                              Icon(Icons.open_in_new, size: 12, color: AppColors.muted),
                                            ],
                                          ),
                                        ),
                                        AppSpacing.hGap8,
                                        Flexible(
                                          child: Text(
                                            cam.fpsSummary.isEmpty ? 'Channel ${index + 1}' : 'Channel ${index + 1} · ${cam.fpsSummary}',
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.emerald),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  AppSpacing.vGap8,
                                  Expanded(
                                    child: WebRtcViewport(
                                      camera: cam,
                                      streamProfile: 'sub',
                                      showBoundingBoxes: true,
                                      showTelemetryHud: true,
                                      onToggleFullscreen: () => context.push('/cameras/${cam.id}', extra: cam),
                                    ),
                                  ),
                                  Align(
                                    alignment: Alignment.centerRight,
                                    child: CameraAdminActions(camera: cam, compact: true),
                                  ),
                                ],
                              ),
                            );
                          },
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
}
