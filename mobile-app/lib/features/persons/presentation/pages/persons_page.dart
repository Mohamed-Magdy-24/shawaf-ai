import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person.dart';
import '../cubit/persons_cubit.dart';
import '../widgets/person_photo.dart';
import '../widgets/role_labels.dart';

/// The site's person registry: everyone an operator has enrolled, with
/// the ID the site knows them by and how many violations are attributed
/// to them. People appear here only through manual enrollment — the agent
/// never adds anyone on its own.
class PersonsPage extends StatelessWidget {
  const PersonsPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) {
          final cubit = context.read<PersonsCubit>();
          final s = cubit.state;
          final loadedFor = s is PersonsLoaded
              ? s.siteId
              : (s is PersonsLoading ? s.siteId : null);
          if (loadedFor != siteState.selectedSite.id) {
            cubit.load(siteState.selectedSite.id);
          }
        }
      },
      child: BlocBuilder<SiteCubit, SiteState>(
        builder: (context, siteState) {
          if (siteState is! SiteLoaded) {
            return const Center(child: Text('Select a site first'));
          }
          final siteId = siteState.selectedSite.id;
          return BlocBuilder<PersonsCubit, PersonsState>(
            builder: (context, state) {
              if (state is PersonsInitial ||
                  (state is PersonsLoaded && state.siteId != siteId)) {
                context.read<PersonsCubit>().load(siteId);
              }
              final loading = state is PersonsInitial || state is PersonsLoading;
              List<Person> persons = const [];
              if (state is PersonsLoaded) persons = state.persons;
              if (state is PersonsLoading) persons = state.persons;
              final error = state is PersonsError ? state.message : null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
                children: [
                  Row(children: [
                    Expanded(
                      child: Text('Persons',
                          style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
                    ),
                    IconButton(
                      key: const Key('persons-refresh'),
                      tooltip: 'Refresh',
                      onPressed: loading ? null : () => context.read<PersonsCubit>().load(siteId),
                      icon: const Icon(AppIcons.refresh),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    OutlinedButton.icon(
                      key: const Key('persons-roles'),
                      onPressed: () => context.push('/persons-roles'),
                      icon: const Icon(AppIcons.safetyRules),
                      label: const Text('Roles'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    OutlinedButton.icon(
                      key: const Key('persons-unknown-queue'),
                      onPressed: () => context.push('/persons/unknown'),
                      icon: const Icon(AppIcons.help),
                      label: const Text('Unknown persons'),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton.icon(
                      key: const Key('persons-add'),
                      onPressed: () => context.push('/persons/new'),
                      icon: const Icon(AppIcons.addPerson),
                      label: const Text('Enroll person'),
                    ),
                  ]),
                  const SizedBox(height: 6),
                  Text(
                    'Everyone enrolled in this site\'s registry, with the ID and name the site knows them by. '
                    'Violations the agent attributes to a person are counted on their record.',
                    style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 16),
                  if (error != null)
                    SoftCard(
                      padding: const EdgeInsets.all(20),
                      child: Text(error,
                          key: const Key('persons-error'),
                          style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                    )
                  else if (loading && persons.isEmpty)
                    const LinearProgressIndicator()
                  else if (persons.isEmpty)
                    SoftCard(
                      padding: const EdgeInsets.all(20),
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        Text('No one is enrolled yet', style: AppTypography.titleMedium),
                        const SizedBox(height: 6),
                        Text(
                          'Enroll a person with their ID, name and photo — here, or straight from a violation they committed — '
                          'and the agent will attribute their violations to them from then on.',
                          style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
                        ),
                      ]),
                    )
                  else ...[
                    for (final person in persons) ...[
                      _PersonRow(person: person, siteId: siteId),
                      const SizedBox(height: AppSpacing.sm),
                    ],
                  ],
                  if (loading && persons.isNotEmpty)
                    const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
                ],
              );
            },
          );
        },
      ),
    );
  }
}

class _PersonRow extends StatelessWidget {
  final Person person;
  final String siteId;

  const _PersonRow({required this.person, required this.siteId});

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      key: Key('person-row-${person.id}'),
      padding: AppSpacing.p16,
      onTap: () => context.push('/persons/${person.id}', extra: person),
      child: Row(children: [
        PersonPhoto(
          siteId: siteId,
          personId: person.id,
          name: person.fullName,
          hasPhoto: person.hasPhoto,
        ),
        const SizedBox(width: AppSpacing.md),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(person.fullName, style: AppTypography.titleMedium),
            const SizedBox(height: 2),
            Text('ID ${person.businessId}',
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            if (person.roleName != null) ...[
              const SizedBox(height: AppSpacing.xs),
              Align(
                alignment: Alignment.centerLeft,
                child: RoleChip(name: person.roleName!),
              ),
            ],
          ]),
        ),
        Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Text('${person.violationCount}',
              style: AppTypography.titleMedium, key: Key('person-violations-${person.id}')),
          Text(person.violationCount == 1 ? 'violation' : 'violations',
              style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
        ]),
        const SizedBox(width: AppSpacing.sm),
        Icon(AppIcons.chevronRight, color: AppColors.textMuted),
      ]),
    );
  }
}
