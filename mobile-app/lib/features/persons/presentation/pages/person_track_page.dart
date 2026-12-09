import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person.dart';
import '../../domain/entities/track_session.dart';
import '../../domain/repositories/person_repository.dart';
import '../cubit/person_track_cubit.dart';
import '../widgets/person_formatters.dart';
import '../widgets/person_photo.dart';

/// Designated-person tracking (spec: PERSON_IDENTITY_AND_REPORTS.md):
/// the coordinator follows this person across the site's cameras and
/// this screen shows where they are now and the path they took.
///
/// The positions shown are the coordinator's own records. While the
/// server does not push live updates, the screen says so and refreshes
/// on demand — it never animates or invents a position between reads.
class PersonTrackPage extends StatelessWidget {
  final String personId;
  final Person? seed;

  const PersonTrackPage({super.key, required this.personId, this.seed});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => PersonTrackCubit(
          repository: sl<IPersonRepository>(), personId: personId),
      child: _PersonTrackView(personId: personId, seed: seed),
    );
  }
}

class _PersonTrackView extends StatefulWidget {
  final String personId;
  final Person? seed;

  const _PersonTrackView({required this.personId, this.seed});

  @override
  State<_PersonTrackView> createState() => _PersonTrackViewState();
}

class _PersonTrackViewState extends State<_PersonTrackView> {
  String? _loadedForSite;

  void _maybeLoad(String siteId) {
    if (_loadedForSite == siteId) return;
    _loadedForSite = siteId;
    context.read<PersonTrackCubit>().load(siteId);
  }

  Future<void> _start(String siteId) async {
    final message = await context.read<PersonTrackCubit>().start(siteId);
    if (!mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      AppToast.show(context, 'Tracking started. It stops on its own when its time box ends.',
          icon: AppIcons.success);
    }
  }

  Future<void> _stop(String siteId) async {
    final message = await context.read<PersonTrackCubit>().stop(siteId);
    if (!mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      AppToast.show(context, 'Tracking stopped.', icon: AppIcons.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) _maybeLoad(siteState.selectedSite.id);
      },
      child: BlocBuilder<SiteCubit, SiteState>(
        builder: (context, siteState) {
          if (siteState is! SiteLoaded) {
            return Scaffold(
              backgroundColor: AppColors.canvas,
              appBar: AppBar(title: const Text('Track person')),
              body: const Center(child: Text('Select a site first')),
            );
          }
          final siteId = siteState.selectedSite.id;
          _maybeLoad(siteId);
          return Scaffold(
            backgroundColor: AppColors.canvas,
            appBar: AppBar(
              title: const Text('Track person'),
              leading: IconButton(
                icon: const Icon(AppIcons.back),
                onPressed: () => context.canPop() ? context.pop() : context.go('/persons'),
              ),
              actions: [
                IconButton(
                  key: const Key('track-refresh'),
                  tooltip: 'Refresh',
                  onPressed: () => context.read<PersonTrackCubit>().load(siteId),
                  icon: const Icon(AppIcons.refresh),
                ),
              ],
            ),
            body: BlocBuilder<PersonTrackCubit, PersonTrackState>(
              builder: (context, state) {
                final session = switch (state) {
                  PersonTrackLoaded(:final session) => session,
                  PersonTrackLoading(:final session) => session,
                  _ => null,
                };
                final error = state is PersonTrackError ? state.message : null;
                return ListView(
                  padding: AppSpacing.p20,
                  children: [
                    if (widget.seed != null) _personHeader(siteId),
                    if (error != null)
                      SoftCard(
                        padding: const EdgeInsets.all(20),
                        child: Text(error,
                            key: const Key('track-error'),
                            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                      )
                    else if (session == null)
                      const LinearProgressIndicator()
                    else
                      _session(context, session, siteId),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _personHeader(String siteId) {
    final person = widget.seed!;
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      child: Row(children: [
        PersonPhoto(
          siteId: siteId,
          personId: person.id,
          name: person.fullName,
          hasPhoto: person.hasPhoto,
          size: 56,
        ),
        const SizedBox(width: AppSpacing.md),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(person.fullName, style: AppTypography.titleLarge),
          Text('ID ${person.businessId}',
              style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ]),
      ]),
    );
  }

  Widget _session(BuildContext context, TrackSession session, String siteId) {
    if (!session.isActive) {
      return SoftCard(
        key: const Key('track-inactive'),
        padding: AppSpacing.p20,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(AppIcons.radar, size: 16, color: AppColors.textSecondary),
            const SizedBox(width: AppSpacing.sm),
            Text('Not being tracked', style: AppTypography.titleLarge),
          ]),
          const SizedBox(height: AppSpacing.sm),
          Text(
            session.status == TrackStatus.ended
                ? 'The last tracking session for this person has ended.'
                : 'This person is not being tracked right now.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'Tracking is started by an operator, runs for a limited time, and is written to the audit trail. '
            'The agent follows the person across cameras by appearance and, for enrolled persons, by their registry photo.',
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
          const SizedBox(height: AppSpacing.lg),
          FilledButton.icon(
            key: const Key('track-start'),
            onPressed: () => _start(siteId),
            icon: const Icon(AppIcons.radar),
            label: const Text('Start tracking'),
          ),
          if (session.trail.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            _trail(session.trail),
          ],
        ]),
      );
    }
    final current = session.current;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SoftCard(
        key: const Key('track-current'),
        padding: AppSpacing.p20,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(AppIcons.cameraFilled, size: 16, color: AppColors.textSecondary),
            const SizedBox(width: AppSpacing.sm),
            Text('Now on', style: AppTypography.titleSmall),
            const Spacer(),
            if (session.liveFeedAvailable)
              Row(children: [
                Icon(AppIcons.success, size: 14, color: AppColors.textSecondary),
                const SizedBox(width: AppSpacing.xs),
                Text('Live', style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
              ])
            else
              Text('Last recorded position',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ]),
          const SizedBox(height: AppSpacing.sm),
          Text(
            current == null
                ? 'Not seen on any camera right now'
                : (current.cameraName.isEmpty ? current.cameraId : current.cameraName),
            style: AppTypography.headlineMedium,
          ),
          if (current?.enteredAt != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text('Since ${formatDateTime(current!.enteredAt)}',
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ],
          const SizedBox(height: AppSpacing.md),
          Text(
            switch (session.zoomMode) {
              TrackZoomMode.ptz => 'Zoom: this camera can move and zoom (PTZ); the live wall follows the person.',
              TrackZoomMode.crop => 'Zoom: fixed camera — the live view crops to the person\'s region.',
              TrackZoomMode.none => 'Zoom: not available on the current camera.',
            },
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
          if (session.expiresAt != null) ...[
            const SizedBox(height: AppSpacing.xs),
            Text('Tracking ends ${formatDateTime(session.expiresAt)} unless stopped earlier.',
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ],
          if (!session.liveFeedAvailable) ...[
            const SizedBox(height: AppSpacing.md),
            Container(
              key: const Key('track-live-pending'),
              padding: AppSpacing.p12,
              decoration: BoxDecoration(
                color: AppColors.elevated,
                borderRadius: AppSpacing.roundedMd,
                border: Border.all(color: AppColors.borderSubtle),
              ),
              child: Row(children: [
                Icon(AppIcons.info, size: 16, color: AppColors.textSecondary),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Text(
                    'Live position updates are not connected yet. What you see is the latest position the '
                    'coordinator recorded — use Refresh to read it again. Nothing here is simulated.',
                    style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                  ),
                ),
              ]),
            ),
          ],
          const SizedBox(height: AppSpacing.lg),
          OutlinedButton.icon(
            key: const Key('track-stop'),
            onPressed: () => _stop(siteId),
            icon: const Icon(AppIcons.blocked),
            label: const Text('Stop tracking'),
          ),
        ]),
      ),
      const SizedBox(height: AppSpacing.lg),
      SoftCard(
        padding: AppSpacing.p20,
        child: _trail(session.trail),
      ),
    ]);
  }

  Widget _trail(List<TrackSighting> trail) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(AppIcons.timeline, size: 16, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Text('Path across cameras', style: AppTypography.titleLarge),
      ]),
      const SizedBox(height: AppSpacing.md),
      if (trail.isEmpty)
        Text('No camera sightings recorded in this session yet.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))
      else
        for (final s in trail)
          Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(children: [
              Icon(s.isCurrent ? AppIcons.radioChecked : AppIcons.radioUnchecked,
                  size: 16, color: AppColors.textMuted),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(s.cameraName.isEmpty ? s.cameraId : s.cameraName,
                    style: AppTypography.bodyMedium),
              ),
              Text(
                s.exitedAt == null
                    ? '${formatTime(s.enteredAt)} – now'
                    : '${formatTime(s.enteredAt)} – ${formatTime(s.exitedAt)}',
                style: AppTypography.tabularMono,
              ),
            ]),
          ),
    ]);
  }
}
