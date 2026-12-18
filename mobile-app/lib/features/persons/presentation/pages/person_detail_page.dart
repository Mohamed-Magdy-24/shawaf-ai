import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/pages/alert_detail_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person.dart';
import '../../domain/entities/person_detail.dart';
import '../../domain/repositories/person_repository.dart';
import '../cubit/person_detail_cubit.dart';
import '../cubit/persons_cubit.dart';
import '../widgets/person_formatters.dart';
import '../widgets/person_photo.dart';
import '../widgets/role_labels.dart';

/// One registry person's full record: who they are, every violation
/// attributed to them (each with its snapshot and clip), and their dwell
/// history at the site's dwell doors.
class PersonDetailPage extends StatelessWidget {
  final String personId;
  final Person? seed;

  const PersonDetailPage({super.key, required this.personId, this.seed});

  @override
  Widget build(BuildContext context) {
    return BlocProvider(
      create: (_) => PersonDetailCubit(
          repository: sl<IPersonRepository>(), personId: personId),
      child: _PersonDetailView(personId: personId, seed: seed),
    );
  }
}

class _PersonDetailView extends StatefulWidget {
  final String personId;
  final Person? seed;

  const _PersonDetailView({required this.personId, this.seed});

  @override
  State<_PersonDetailView> createState() => _PersonDetailViewState();
}

class _PersonDetailViewState extends State<_PersonDetailView> {
  String? _loadedForSite;
  final Set<String> _expandedViolations = {};

  void _maybeLoad(String siteId) {
    if (_loadedForSite == siteId) return;
    _loadedForSite = siteId;
    context.read<PersonDetailCubit>().load(siteId);
  }

  Future<void> _delete(BuildContext context, Person person, String siteId) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
        title: Text('Remove ${person.fullName} from the registry?', style: AppTypography.titleLarge),
        content: Text(
          'Their enrollment photo and record are removed. Violations already attributed to them keep the name and ID they were recorded with.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
            key: const Key('person-delete-confirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final message = await context.read<PersonsCubit>().deletePerson(siteId, person.id);
    if (!context.mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
      return;
    }
    PersonPhotoCache.forget(siteId, person.id);
    AppToast.show(context, 'Removed ${person.fullName} from the registry.', icon: AppIcons.success);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/persons');
    }
  }

  Future<void> _unlink(BuildContext context, String siteId, SurveillanceEvent violation) async {
    final message = await context.read<PersonDetailCubit>().unlinkViolation(siteId, violation.id);
    if (!context.mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      AppToast.show(context, 'Violation unlinked. It is back to unknown person.', icon: AppIcons.success);
    }
  }

  Widget _stat(String label, String value) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(value, style: AppTypography.titleLarge),
          const SizedBox(height: 2),
          Text(label, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ],
      );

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
              appBar: AppBar(title: const Text('Person record')),
              body: const Center(child: Text('Select a site first')),
            );
          }
          final siteId = siteState.selectedSite.id;
          _maybeLoad(siteId);
          return Scaffold(
            backgroundColor: AppColors.canvas,
            appBar: AppBar(
              title: const Text('Person record'),
              leading: IconButton(
                icon: const Icon(AppIcons.back),
                onPressed: () => context.canPop() ? context.pop() : context.go('/persons'),
              ),
              actions: [
                IconButton(
                  key: const Key('person-detail-refresh'),
                  tooltip: 'Refresh',
                  onPressed: () => context.read<PersonDetailCubit>().load(siteId),
                  icon: const Icon(AppIcons.refresh),
                ),
              ],
            ),
            body: BlocBuilder<PersonDetailCubit, PersonDetailState>(
              builder: (context, state) {
                final detail = switch (state) {
                  PersonDetailLoaded(:final detail) => detail,
                  PersonDetailLoading(:final detail) => detail,
                  _ => null,
                };
                final error = state is PersonDetailError ? state.message : null;
                final person = detail?.person ?? widget.seed;
                if (error != null || person == null) {
                  return ListView(
                    padding: AppSpacing.p20,
                    children: [
                      if (error != null)
                        SoftCard(
                          padding: const EdgeInsets.all(20),
                          child: Text(error,
                              key: const Key('person-detail-error'),
                              style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                        )
                      else
                        const LinearProgressIndicator(),
                    ],
                  );
                }
                // At medium width and up the record splits into two
                // independently scrolling panes: identity and dwell on
                // the left, the violation history on the right. Below
                // medium the established single column is untouched.
                final twoPane = MediaQuery.sizeOf(context).width >=
                    AppBreakpoints.medium;
                if (!twoPane) {
                  return ListView(
                    padding: AppSpacing.p20,
                    children: [
                      _header(context, person, siteId, detail?.violations.length),
                      const SizedBox(height: AppSpacing.lg),
                      if (detail != null) ...[
                        _violations(context, detail.violations, siteId),
                        const SizedBox(height: AppSpacing.lg),
                        _dwell(context, detail),
                      ] else
                        const LinearProgressIndicator(),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 5,
                      child: ListView(
                        padding: AppSpacing.p20,
                        children: [
                          _header(context, person, siteId,
                              detail?.violations.length),
                          const SizedBox(height: AppSpacing.lg),
                          if (detail != null)
                            _dwell(context, detail)
                          else
                            const LinearProgressIndicator(),
                        ],
                      ),
                    ),
                    Expanded(
                      flex: 7,
                      child: ListView(
                        padding: AppSpacing.p20,
                        children: [
                          if (detail != null)
                            _violations(context, detail.violations, siteId),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          );
        },
      ),
    );
  }

  Widget _header(BuildContext context, Person person, String siteId, int? violationCount) {
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          PersonPhoto(
            siteId: siteId,
            personId: person.id,
            name: person.fullName,
            hasPhoto: person.hasPhoto,
            size: 72,
          ),
          const SizedBox(width: AppSpacing.lg),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(person.fullName, style: AppTypography.headlineMedium, key: const Key('person-detail-name')),
              const SizedBox(height: 4),
              Text('ID ${person.businessId}',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              if (person.roleName != null) ...[
                const SizedBox(height: AppSpacing.xs),
                Align(
                  alignment: Alignment.centerLeft,
                  child: RoleChip(name: person.roleName!),
                ),
              ],
              const SizedBox(height: 2),
              Text(
                person.createdAt == null
                    ? 'Enrolled by an operator'
                    : 'Enrolled ${formatDateTime(person.createdAt)}',
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
              ),
            ]),
          ),
          Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Text('${violationCount ?? person.violationCount}', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
            Text('violations', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ]),
        ]),
        const SizedBox(height: AppSpacing.lg),
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          FilledButton.icon(
            key: const Key('person-detail-track'),
            onPressed: () => context.push('/persons/${person.id}/track', extra: person),
            icon: const Icon(AppIcons.radar),
            label: const Text('Track'),
          ),
          OutlinedButton.icon(
            key: const Key('person-detail-edit'),
            onPressed: () => context.push('/persons/${person.id}/edit', extra: person),
            icon: const Icon(AppIcons.edit),
            label: const Text('Edit'),
          ),
          OutlinedButton.icon(
            key: const Key('person-detail-delete'),
            onPressed: () => _delete(context, person, siteId),
            icon: const Icon(AppIcons.delete),
            label: const Text('Remove'),
          ),
        ]),
      ]),
    );
  }

  Widget _violations(BuildContext context, List<SurveillanceEvent> violations, String siteId) {
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(AppIcons.violations, size: 16, color: AppColors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Text('Violations', style: AppTypography.titleLarge),
        ]),
        const SizedBox(height: AppSpacing.md),
        if (violations.isEmpty)
          Text('No violations are attributed to this person.',
              style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))
        else
          for (final v in violations) ...[
            _ViolationCard(
              event: v,
              expanded: _expandedViolations.contains(v.id),
              onToggle: () => setState(() {
                if (!_expandedViolations.remove(v.id)) _expandedViolations.add(v.id);
              }),
              onOpen: () => context.push('/alerts/${v.id}', extra: v),
              onUnlink: () => _unlink(context, siteId, v),
            ),
            const SizedBox(height: AppSpacing.sm),
          ],
      ]),
    );
  }

  Widget _dwell(BuildContext context, PersonDetail detail) {
    final dwell = detail.dwell;
    final summary = dwell.summary;
    return SoftCard(
      key: const Key('person-detail-dwell'),
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(AppIcons.responseUptime, size: 16, color: AppColors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Text('Dwell history', style: AppTypography.titleLarge),
        ]),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Time spent inside the site\'s dwell doors (for example the bathroom door), counted from door crossings only.',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
        const SizedBox(height: AppSpacing.md),
        Wrap(spacing: 32, runSpacing: AppSpacing.md, children: [
          _stat('Visits', '${summary.visits}'),
          _stat('Total time', formatDuration(summary.totalDurationSec)),
          _stat('Over the limit', '${summary.overThresholdCount}'),
          _stat('Longest stay', formatDuration(summary.longestDurationSec)),
        ]),
        if (dwell.episodes.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          for (final e in dwell.episodes) ...[
            Row(children: [
              Icon(AppIcons.door, size: 16, color: AppColors.textMuted),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  '${e.doorName.isEmpty ? 'Dwell door' : e.doorName} · ${formatDateTime(e.enteredAt)}'
                  '${e.stillInside ? ' · still inside' : ' · out ${formatTime(e.exitedAt)}'}',
                  style: AppTypography.bodyMedium,
                ),
              ),
              Text(formatDuration(e.durationSec), style: AppTypography.tabularMono),
              if (e.overThreshold) ...[
                const SizedBox(width: AppSpacing.sm),
                Icon(AppIcons.warning, size: 14, color: AppColors.textSecondary),
                const SizedBox(width: AppSpacing.xs),
                Text('Over the limit',
                    style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary)),
              ],
            ]),
            const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ]),
    );
  }
}

class _ViolationCard extends StatelessWidget {
  final SurveillanceEvent event;
  final bool expanded;
  final VoidCallback onToggle;
  final VoidCallback onOpen;
  final VoidCallback onUnlink;

  const _ViolationCard({
    required this.event,
    required this.expanded,
    required this.onToggle,
    required this.onOpen,
    required this.onUnlink,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      key: Key('person-violation-${event.id}'),
      decoration: BoxDecoration(
        color: AppColors.elevated,
        borderRadius: AppSpacing.roundedMd,
        border: Border.all(color: AppColors.borderSubtle),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        InkWell(
          onTap: onToggle,
          child: Padding(
            padding: AppSpacing.p12,
            child: Row(children: [
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(event.label, style: AppTypography.titleSmall),
                  const SizedBox(height: 2),
                  Text(
                    '${DateFormat('MMM d, yyyy, HH:mm').format(event.occurredAt.toLocal())}'
                    ' · ${event.cameraName ?? event.cameraId}'
                    ' · ${event.state}',
                    style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
                  ),
                ]),
              ),
              Icon(expanded ? AppIcons.collapseUp : AppIcons.expandDown, color: AppColors.textMuted),
            ]),
          ),
        ),
        if (expanded)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              ViolationSnapshot(event: event),
              const SizedBox(height: AppSpacing.md),
              ViolationClip(eventId: event.id),
              const SizedBox(height: AppSpacing.md),
              Row(children: [
                OutlinedButton(
                  key: Key('person-violation-open-${event.id}'),
                  onPressed: onOpen,
                  child: const Text('Open violation'),
                ),
                const SizedBox(width: AppSpacing.sm),
                TextButton(
                  key: Key('person-violation-unlink-${event.id}'),
                  onPressed: onUnlink,
                  child: const Text('Unlink from this person'),
                ),
              ]),
            ]),
          ),
      ]),
    );
  }
}
