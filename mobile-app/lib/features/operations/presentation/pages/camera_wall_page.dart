import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/reveal.dart';
import '../../../cameras/presentation/widgets/camera_admin_actions.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_effects.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';
import '../../../../core/widgets/app_card.dart';
import '../../../../core/widgets/empty_state_view.dart';
import '../../../../models/models.dart';
import '../../../cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/operations_snapshot.dart';
import '../cubit/operations_cubit.dart';
import '../../../../core/ui/load_gate.dart';
import '../../../video/presentation/widgets/webrtc_viewport.dart';

/// The camera wall.
///
/// The grid is a true sliver grid inside a [CustomScrollView], so tiles are
/// built lazily as they approach the viewport and disposed once they scroll
/// past it (plus the scroll view's cache extent) — instead of every tile
/// being built up front by a shrink-wrapped grid inside a plain scroll view.
///
/// Building a tile is not the same as streaming it: a tile mounts its
/// [WebRtcViewport] — the peer connection, the 1 s clock, the 3 s
/// media-health timer and the detection overlay's 400 ms polling that live
/// inside it — only while the tile's laid-out rect actually intersects the
/// viewport. Scrolling a tile off screen unmounts the viewport, which
/// disposes all of that; scrolling it back reconnects. Off-viewport tiles
/// show the viewport's empty frame, so the wall's layout never changes
/// shape. No visibility package is used: the gate is the lazy builder's
/// build/dispose lifecycle plus each tile's own in-viewport check.
class CameraWallPage extends StatefulWidget {
  const CameraWallPage({super.key});

  @override
  State<CameraWallPage> createState() => _CameraWallPageState();
}

class _CameraWallPageState extends State<CameraWallPage> {
  /// The id-name-rate signature of a camera list. The wall compares it
  /// with the cameras the cameras feature's own cubit holds so a change
  /// there (an edit or delete from a tile's admin actions, a registration
  /// on the Cameras page) refreshes this page's snapshot, exactly as it
  /// did when the wall read that cubit directly.
  static String _signature(List<Camera> cameras) =>
      cameras.map((c) => '${c.id}:${c.name}:${c.fpsSummary}').join(',');

  final ScrollController _scrollController = ScrollController();

  /// Bumped (at most once per frame) whenever the wall scrolls, so tiles can
  /// re-check whether they are inside the viewport.
  final ValueNotifier<int> _scrollEpoch = ValueNotifier<int>(0);
  bool _epochQueued = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_queueScrollEpoch);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_queueScrollEpoch);
    _scrollController.dispose();
    _scrollEpoch.dispose();
    super.dispose();
  }

  void _queueScrollEpoch() {
    if (_epochQueued) return;
    _epochQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _epochQueued = false;
      if (mounted) _scrollEpoch.value++;
    });
  }

  @override
  Widget build(BuildContext context) {
    return BlocBuilder<SiteCubit, SiteState>(
      builder: (context, siteState) {
        final site = siteState is SiteLoaded ? siteState.selectedSite : null;
        final siteCode = site?.code ?? '—';

        return Scaffold(
          backgroundColor: AppColors.canvas,
          body: BlocBuilder<CameraStreamCubit, CameraStreamState>(
            builder: (context, camState) {
              final opsState = context.watch<OperationsCubit>().state;

              OperationsSnapshot? snapshot;
              if (opsState is OperationsLoaded) snapshot = opsState.snapshot;
              if (opsState is OperationsLoading) snapshot = opsState.snapshot;
              final forSite =
                  site != null && snapshot != null && snapshot.siteId == site.id;

              // The camera list the cameras feature's cubit holds, watched
              // only as a change signal: null while that cubit has no
              // settled list to compare against.
              List<Camera>? streamCameras;
              if (camState is CameraStreamLoaded) streamCameras = camState.cameras;
              if (camState is CameraStreamEmpty) streamCameras = const [];

              // First visit, a site switch and a changed camera list each
              // (re)load the snapshot; a load already in flight is left
              // alone, and after a failure the cubit itself refuses to
              // retry the same site (the Refresh action asks with force).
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

              // Nothing is built until the snapshot for this site has
              // answered, so a refresh never flashes an empty wall. A
              // failed read answers the way the page always answered one:
              // the empty state, no invented error.
              final cameras = forSite ? snapshot.cameras : const <Camera>[];
              final loading = !forSite &&
                  (opsState is OperationsInitial ||
                      opsState is OperationsLoading);

              if (!loading && cameras.isNotEmpty) {
                return CustomScrollView(
                  controller: _scrollController,
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpacing.xl, AppSpacing.xl, AppSpacing.xl, 0),
                      sliver: SliverToBoxAdapter(
                        child: Reveal(
                            index: 0,
                            child: _buildHeader(siteCode, cameras.length)),
                      ),
                    ),
                    const SliverToBoxAdapter(child: AppSpacing.vGap20),
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(
                          AppSpacing.xl, 0, AppSpacing.xl, AppSpacing.xl),
                      sliver: SliverLayoutBuilder(
                        builder: (context, constraints) {
                          // constraints.crossAxisExtent is the padded
                          // content width, exactly what the old LayoutBuilder
                          // measured. Column thresholds are the canonical
                          // AppBreakpoints, like every other responsive page:
                          // 3 columns from medium, 2 from compact. On a
                          // short, wide screen (landscape phone) the
                          // two-column band fits three across: height, not
                          // width, is the constraint there.
                          final cols = constraints.crossAxisExtent >=
                                  AppBreakpoints.medium
                              ? 3
                              : (constraints.crossAxisExtent >=
                                      AppBreakpoints.compact
                                  ? (AppBreakpoints.isShortWide(
                                          MediaQuery.sizeOf(context))
                                      ? 3
                                      : 2)
                                  : 1);
                          return SliverGrid(
                            gridDelegate:
                                SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: cols,
                              crossAxisSpacing: 12,
                              mainAxisSpacing: 12,
                              childAspectRatio: 1.45,
                            ),
                            delegate: SliverChildBuilderDelegate(
                              (context, index) => _CameraWallTile(
                                key: ValueKey(cameras[index].id),
                                camera: cameras[index],
                                index: index,
                                scrollEpoch: _scrollEpoch,
                              ),
                              childCount: cameras.length,
                            ),
                          );
                        },
                      ),
                    ),
                  ],
                );
              }

              return SingleChildScrollView(
                padding: AppSpacing.p24,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: Reveal.stagger([
                    _buildHeader(siteCode, cameras.length),
                    AppSpacing.vGap20,
                    if (loading)
                      const SizedBox(
                          height: 280,
                          child: LoadGate(
                              ready: false, child: SizedBox.shrink()))
                    else
                      EmptyStateView(
                        icon: AppIcons.gridRounded,
                        title: 'No Cameras Available',
                        description:
                            'Attach cameras to populate the camera wall grid.',
                        actionLabel: 'Refresh',
                        onAction: () {
                          if (siteState is SiteLoaded) {
                            context.read<OperationsCubit>().load(
                                siteState.selectedSite.id,
                                force: true);
                          }
                        },
                      ),
                  ]),
                ),
              );
            },
          ),
        );
      },
    );
  }

  Widget _buildHeader(String siteCode, int cameraCount) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Text('Camera Wall Grid',
                      style:
                          AppTypography.displayLarge.copyWith(fontSize: 34)),
                  AppSpacing.hGap8,
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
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
              child: Text(
                  '$cameraCount CAMERA${cameraCount == 1 ? '' : 'S'}',
                  style: AppTypography.tabularMonoSmall),
            ),
          ],
        ),
      ],
    );
  }
}

/// One wall tile: the same camera card as before, except that the live
/// viewport is mounted only while the tile is inside the viewport.
class _CameraWallTile extends StatefulWidget {
  final Camera camera;
  final int index;

  /// Bumped by the wall whenever it scrolls; a bump means "re-check whether
  /// you are on screen".
  final ValueListenable<int> scrollEpoch;

  const _CameraWallTile({
    super.key,
    required this.camera,
    required this.index,
    required this.scrollEpoch,
  });

  @override
  State<_CameraWallTile> createState() => _CameraWallTileState();
}

class _CameraWallTileState extends State<_CameraWallTile> {
  bool _active = false;
  bool _checkQueued = false;

  @override
  void initState() {
    super.initState();
    widget.scrollEpoch.addListener(_queueVisibilityCheck);
    _queueVisibilityCheck();
  }

  @override
  void didUpdateWidget(covariant _CameraWallTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.scrollEpoch != widget.scrollEpoch) {
      oldWidget.scrollEpoch.removeListener(_queueVisibilityCheck);
      widget.scrollEpoch.addListener(_queueVisibilityCheck);
    }
    _queueVisibilityCheck();
  }

  @override
  void dispose() {
    widget.scrollEpoch.removeListener(_queueVisibilityCheck);
    super.dispose();
  }

  void _queueVisibilityCheck() {
    if (_checkQueued) return;
    _checkQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkQueued = false;
      _updateVisibility();
    });
  }

  /// The tile streams only while its own laid-out rect (its grid item
  /// extent) intersects the scroll viewport's rect. Everything expensive —
  /// the peer connection, the viewport's 1 s and 3 s timers and the
  /// detection overlay's 400 ms polling — starts in the viewport's
  /// initState and stops in its dispose, so mounting is the whole gate.
  void _updateVisibility() {
    if (!mounted) return;
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final viewport = RenderAbstractViewport.of(box);
    // RenderAbstractViewport is an interface: the concrete viewport
    // (RenderViewportBase) is a RenderBox, but the compiler cannot promote
    // the interface type to RenderBox through an `is` check, so extract the
    // viewport rect with a pattern. A viewport that is not a sized
    // RenderBox yet means "not visible this frame" — return without
    // changing state; the check re-runs on the next scroll/layout frame.
    final viewportRect = switch (viewport) {
      RenderBox vb when vb.hasSize =>
        vb.localToGlobal(Offset.zero) & vb.size,
      _ => null,
    };
    if (viewportRect == null) return;
    final tileRect = box.localToGlobal(Offset.zero) & box.size;
    final visible = tileRect.overlaps(viewportRect);
    if (visible != _active) {
      setState(() => _active = visible);
    }
  }

  @override
  Widget build(BuildContext context) {
    // Layout changes that are not scrolls (window resize, a column-count
    // change) also move tiles in and out of the viewport.
    _queueVisibilityCheck();
    final cam = widget.camera;
    final index = widget.index;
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
                      Flexible(
                          child: Text(cam.name,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: AppTypography.titleSmall)),
                      AppSpacing.hGap6,
                      Icon(AppIcons.openExternal,
                          size: 12, color: AppColors.muted),
                    ],
                  ),
                ),
                AppSpacing.hGap8,
                Flexible(
                  child: Text(
                    cam.fpsSummary.isEmpty
                        ? 'Channel ${index + 1}'
                        : 'Channel ${index + 1} · ${cam.fpsSummary}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: AppTypography.tabularMonoSmall
                        .copyWith(color: AppColors.emerald),
                  ),
                ),
              ],
            ),
          ),
          AppSpacing.vGap8,
          Expanded(
            child: _active
                ? WebRtcViewport(
                    camera: cam,
                    streamProfile: 'sub',
                    showBoundingBoxes: true,
                    showTelemetryHud: true,
                    onToggleFullscreen: () =>
                        context.push('/cameras/${cam.id}', extra: cam),
                  )
                : const _OffscreenViewportFrame(),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: CameraAdminActions(camera: cam, compact: true),
          ),
        ],
      ),
    );
  }
}

/// The viewport's empty frame, shown while a tile is off screen and its
/// stream is paused. It mirrors the shell the live viewport draws itself
/// (canvas fill, hairline border, small radius, 16:9 picture area), so a
/// tile looks the same whether it is streaming or waiting off screen.
class _OffscreenViewportFrame extends StatelessWidget {
  const _OffscreenViewportFrame();

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: AppColors.canvas,
        borderRadius: AppSpacing.roundedSm,
        border: Border.all(color: AppColors.borderline, width: 1.0),
      ),
      child: ClipRRect(
        borderRadius: AppSpacing.roundedSm,
        child: AspectRatio(
          aspectRatio: 16.0 / 9.0,
          child: Center(
            child: Icon(AppIcons.camera,
                size: 28, color: AppColors.muted),
          ),
        ),
      ),
    );
  }
}
