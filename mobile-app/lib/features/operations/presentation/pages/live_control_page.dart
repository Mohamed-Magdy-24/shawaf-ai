import '../../../../core/ui/adaptive_header.dart';
import '../../../../core/ui/reveal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_effects.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_button.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../../models/models.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/operations_snapshot.dart';
import '../cubit/operations_cubit.dart';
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
  /// The id-name-rate signature of a camera list. The page compares it
  /// with the cameras the cameras feature's own cubit holds so a change
  /// there (an edit or delete from the admin actions, a registration on
  /// the Cameras page) refreshes this page's snapshot, exactly as it did
  /// when the page read that cubit directly.
  static String _signature(List<Camera> cameras) =>
      cameras.map((c) => '${c.id}:${c.name}:${c.fpsSummary}').join(',');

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
            padding: AppSpacing.p24,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: Reveal.stagger([
                _buildHeader(context, siteCode),
                AppSpacing.vGap20,
                Builder(
                  builder: (context) {
                    final opsState = context.watch<OperationsCubit>().state;
                    final camState = context.watch<CameraStreamCubit>().state;

                    OperationsSnapshot? snapshot;
                    if (opsState is OperationsLoaded) snapshot = opsState.snapshot;
                    if (opsState is OperationsLoading) snapshot = opsState.snapshot;
                    final forSite =
                        site != null && snapshot != null && snapshot.siteId == site.id;

                    // The camera list the cameras feature's cubit holds,
                    // watched only as a change signal: null while that
                    // cubit has no settled list to compare against.
                    List<Camera>? streamCameras;
                    if (camState is CameraStreamLoaded) streamCameras = camState.cameras;
                    if (camState is CameraStreamEmpty) streamCameras = const [];

                    // First visit, a site switch and a changed camera list
                    // each (re)load the snapshot; a load already in flight
                    // is left alone, and after a failure the cubit itself
                    // refuses to retry the same site.
                    if (site != null &&
                        (opsState is OperationsInitial ||
                            opsState is OperationsError ||
                            (opsState is! OperationsLoading &&
                                (!forSite ||
                                    (opsState is OperationsLoaded &&
                                        streamCameras != null &&
                                        _signature(snapshot.cameras) !=
                                            _signature(streamCameras)))))) {
                      context.read<OperationsCubit>().load(site.id);
                    }

                    // Nothing is built until the snapshot for this site
                    // has answered, so a refresh never flashes the empty
                    // state. A failed read answers the way the page always
                    // answered one: the empty state, no invented error.
                    final cameras = forSite ? snapshot.cameras : const <Camera>[];
                    if (!forSite &&
                        (opsState is OperationsInitial || opsState is OperationsLoading)) {
                      return const SizedBox(height: 280, child: LoadGate(ready: false, child: SizedBox.shrink()));
                    }
                    if (cameras.isEmpty) {
                      return EmptyStateView(
                        icon: AppIcons.cameraOff,
                        title: 'No Cameras Monitored',
                        description:
                            'No active RTSP feeds attached to $siteCode.',
                        actionLabel: 'Add camera',
                        onAction: () => context.push('/cameras/add'),
                      );
                    }

                    final safeIndex =
                        _selectedCameraIndex.clamp(0, cameras.length - 1);
                    final activeCamera = cameras[safeIndex];

                    return LayoutBuilder(
                      builder: (context, constraints) {
                        // Side-by-side vs stacked, on the canonical
                        // breakpoint (was an inline 960 literal), and on
                        // short wide screens (landscape phones) even below
                        // that width: stacking the panel under the video
                        // would push it off a 400px-tall screen.
                        final isWide = constraints.maxWidth >
                                AppBreakpoints.shellCompact ||
                            AppBreakpoints.isShortWide(
                                MediaQuery.sizeOf(context));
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
                                                  'Stream state shows in the player',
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
                                              'Audio off',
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
            'Watch a camera live and open its zones and details.',
            style: AppTypography.bodySmall,
          ),
        ],
      ),
      trailing: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          AppButton(
            label: 'Camera wall',
            variant: ButtonVariant.outlined,
            icon: AppIcons.cameraWall,
            onPressed: () => context.go('/camera-wall'),
          ),
          AppButton(
            label: 'Add camera',
            variant: ButtonVariant.primary,
            icon: AppIcons.add,
            onPressed: () => context.push('/cameras/add'),
          ),
        ],
      ),
    );
  }

  Widget _buildDarkEmphasisCard(BuildContext context, Camera camera) {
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
                  'Selected camera',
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
                  color: AppColors.textOnDarkSecondary,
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
            'Detection runs separately from the video. Open Violations to see what it flagged.',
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
                icon: Icon(AppIcons.fullscreen,
                    size: 16, color: AppColors.fixedInk),
                label: const Text('Camera details'),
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
                icon: Icon(AppIcons.emergencyRecord,
                    size: 16, color: AppColors.onInk),
                label: const Text('Zones'),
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

  Widget _buildCameraSwitcherCard(List<Camera> cameras, int activeIndex) {
    return AppCard(
      padding: AppSpacing.p16,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text('Available cameras', style: AppTypography.titleSmall),
              Text(
                '${cameras.length} ${cameras.length == 1 ? 'camera' : 'cameras'}',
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
                                  color: AppColors.textPrimary,
                                  fontWeight: isSelected
                                      ? FontWeight.bold
                                      : FontWeight.w500,
                                ),
                              ),
                              Text(
                                c.fpsSummary.isEmpty ? c.id : '${c.id} · ${c.fpsSummary}',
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
                            isSelected ? 'Selected' : 'Select',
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
