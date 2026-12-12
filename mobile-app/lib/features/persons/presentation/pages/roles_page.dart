import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person_role.dart';
import '../cubit/roles_cubit.dart';
import '../widgets/role_form_dialog.dart';
import '../widgets/role_labels.dart';
import '../widgets/role_settings_card.dart';

/// The site's roles and how strictly they are enforced.
///
/// A role decides where each person may go and what PPE they must wear:
/// a Worker is restricted to their assigned places, Management is not
/// place-restricted, and every part of that is configurable here — role
/// defaults first, then per-zone-type and per-zone exceptions on each
/// role's Rules page. Enforcement itself is staged: Off, then Shadow
/// (evaluated and counted, nobody accused), then Enforce.
class RolesPage extends StatelessWidget {
  const RolesPage({super.key});

  @override
  Widget build(BuildContext context) {
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) {
          final cubit = context.read<RolesCubit>();
          final s = cubit.state;
          final loadedFor = s is RolesLoaded
              ? s.siteId
              : (s is RolesLoading ? s.siteId : null);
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
          return BlocBuilder<RolesCubit, RolesState>(
            builder: (context, state) {
              if (state is RolesInitial ||
                  (state is RolesLoaded && state.siteId != siteId) ||
                  (state is RolesLoading &&
                      state.siteId != null &&
                      state.siteId != siteId)) {
                context.read<RolesCubit>().load(siteId);
              }
              final loading = state is RolesInitial || state is RolesLoading;
              List<PersonRole> roles = const [];
              RoleRulesSettings? settings;
              ShadowSummary? shadow;
              String? shadowError;
              if (state is RolesLoaded) {
                roles = state.roles;
                settings = state.settings;
                shadow = state.shadow;
                shadowError = state.shadowError;
              }
              if (state is RolesLoading &&
                  (state.siteId == null || state.siteId == siteId)) {
                roles = state.roles;
                settings = state.settings;
                shadow = state.shadow;
              }
              final error = state is RolesError ? state.message : null;
              return ListView(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.xl,
                  AppSpacing.sm,
                  AppSpacing.xl,
                  AppSpacing.xxxl,
                ),
                children: [
                  Row(children: [
                    Expanded(
                      child: Text('Roles', style: AppTypography.displayLarge),
                    ),
                    IconButton(
                      key: const Key('roles-refresh'),
                      tooltip: 'Refresh',
                      onPressed: loading
                          ? null
                          : () => context.read<RolesCubit>().load(siteId),
                      icon: const Icon(AppIcons.refresh),
                    ),
                    const SizedBox(width: AppSpacing.sm),
                    FilledButton.icon(
                      key: const Key('roles-add'),
                      onPressed: () =>
                          showRoleFormDialog(context, siteId: siteId),
                      icon: const Icon(AppIcons.add),
                      label: const Text('New role'),
                    ),
                  ]),
                  const SizedBox(height: AppSpacing.sm),
                  Text(
                    'Roles decide where each person may go and what PPE '
                    'they must wear. A worker is restricted to their '
                    'assigned places, management is not place-restricted — '
                    'and every part of it is configurable: set a role\'s '
                    'defaults, then refine them per zone type or per zone '
                    'from its Rules.',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  if (error != null)
                    SoftCard(
                      padding: AppSpacing.p20,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            error,
                            key: const Key('roles-error'),
                            style: AppTypography.bodyMedium
                                .copyWith(color: AppColors.textSecondary),
                          ),
                          const SizedBox(height: AppSpacing.md),
                          OutlinedButton.icon(
                            onPressed: () =>
                                context.read<RolesCubit>().load(siteId),
                            icon: const Icon(AppIcons.refresh),
                            label: const Text('Try again'),
                          ),
                        ],
                      ),
                    )
                  else if (loading && roles.isEmpty && settings == null)
                    const LinearProgressIndicator()
                  else
                    _RolesContent(
                      siteId: siteId,
                      roles: roles,
                      settings: settings,
                      shadow: shadow,
                      shadowError: shadowError,
                    ),
                  if (loading && roles.isNotEmpty) ...[
                    const SizedBox(height: AppSpacing.md),
                    const LinearProgressIndicator(),
                  ],
                ],
              );
            },
          );
        },
      ),
    );
  }
}

/// Mode + shadow cards and the role list, laid out two-up on wide (or
/// short-wide landscape) screens and as one column otherwise.
class _RolesContent extends StatelessWidget {
  final String siteId;
  final List<PersonRole> roles;
  final RoleRulesSettings? settings;
  final ShadowSummary? shadow;
  final String? shadowError;

  const _RolesContent({
    required this.siteId,
    required this.roles,
    required this.settings,
    required this.shadow,
    required this.shadowError,
  });

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, constraints) {
      final size = MediaQuery.sizeOf(context);
      final wide = constraints.maxWidth >= 900;
      final shortWide = size.height < 500 && size.width > size.height;
      final twoPane = wide || shortWide;
      final modeCard =
          _ModeCard(siteId: siteId, settings: settings, roles: roles);
      final shadowCard = _ShadowCard(
        siteId: siteId,
        shadow: shadow,
        shadowError: shadowError,
      );
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (twoPane)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Expanded(child: modeCard),
            const SizedBox(width: AppSpacing.lg),
            Expanded(child: shadowCard),
          ])
        else ...[
          modeCard,
          const SizedBox(height: AppSpacing.lg),
          shadowCard,
        ],
        const SizedBox(height: AppSpacing.lg),
        RoleSettingsCard(siteId: siteId, roles: roles, settings: settings),
        const SizedBox(height: AppSpacing.xl),
        Text('Site roles', style: AppTypography.titleLarge),
        const SizedBox(height: AppSpacing.md),
        if (roles.isEmpty)
          SoftCard(
            padding: AppSpacing.p20,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('No roles yet', style: AppTypography.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'Create the first role for this site, then assign '
                  'people to it from the registry.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpacing.md),
                FilledButton.icon(
                  onPressed: () => showRoleFormDialog(context, siteId: siteId),
                  icon: const Icon(AppIcons.add),
                  label: const Text('New role'),
                ),
              ],
            ),
          )
        else if (wide)
          Wrap(
            spacing: AppSpacing.lg,
            runSpacing: AppSpacing.lg,
            children: [
              for (final role in roles)
                SizedBox(
                  width: (constraints.maxWidth - AppSpacing.lg) / 2,
                  child: _RoleCard(siteId: siteId, role: role),
                ),
            ],
          )
        else
          Column(children: [
            for (final role in roles) ...[
              _RoleCard(siteId: siteId, role: role),
              const SizedBox(height: AppSpacing.sm),
            ],
          ]),
      ]);
    });
  }
}

/// The enforcement-mode switch, with what each mode actually does spelled
/// out before the operator picks it.
class _ModeCard extends StatelessWidget {
  final String siteId;
  final RoleRulesSettings? settings;
  final List<PersonRole> roles;

  const _ModeCard({
    required this.siteId,
    required this.settings,
    required this.roles,
  });

  static String _consequence(RoleMode mode) => switch (mode) {
        RoleMode.off =>
          'Rules are saved, but nothing is evaluated. The agent behaves '
              'exactly as it did before roles.',
        RoleMode.shadow =>
          'Rules are evaluated and counted, but nobody is accused — no '
              'violations, no alerts. The preview below shows what would '
              'have happened.',
        RoleMode.enforce =>
          'Role violations and unknown-person alerts are raised for real.',
      };

  Future<void> _changeMode(BuildContext context, RoleMode mode) async {
    if (settings == null || mode == settings!.mode) return;
    if (mode == RoleMode.enforce) {
      final workerCount = roles
          .where((r) => r.name == 'Worker')
          .fold<int>(0, (sum, r) => sum + r.assignedCount);
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.panel,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          title: Text('Switch to Enforce?', style: AppTypography.titleLarge),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'From now on, role violations and unknown-person alerts '
                'are raised for real.',
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.md),
              _ChecklistItem(
                workerCount == 1
                    ? '1 person is still on the Worker role and will be '
                        'held to its restrictions.'
                    : '$workerCount people are still on the Worker role '
                        'and will be held to its restrictions.',
              ),
              const _ChecklistItem(
                'Anyone not enrolled will raise an unknown-person alert '
                'with photo and video.',
              ),
              const _ChecklistItem(
                'Recommended: run Shadow first and check the preview '
                'below before enforcing.',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              key: const Key('roles-enforce-confirm'),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Switch to Enforce'),
            ),
          ],
        ),
      );
      if (confirmed != true || !context.mounted) return;
    }
    final message = await context.read<RolesCubit>().setMode(siteId, mode);
    if (!context.mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      AppToast.show(context, 'Enforcement mode: ${mode.label}.',
          icon: AppIcons.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final current = settings;
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Enforcement mode', style: AppTypography.titleMedium),
        const SizedBox(height: AppSpacing.sm),
        if (current == null) ...[
          Text(
            'The enforcement settings could not be loaded. Refresh to '
            'try again.',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            onPressed: () => context.read<RolesCubit>().load(siteId),
            icon: const Icon(AppIcons.refresh),
            label: const Text('Try again'),
          ),
        ] else ...[
          Segmented<RoleMode>(
            key: const Key('roles-mode'),
            options: RoleMode.values,
            selected: current.mode,
            label: (mode) => mode.label,
            onChanged: (mode) => _changeMode(context, mode),
          ),
          const SizedBox(height: AppSpacing.md),
          Text(
            _consequence(current.mode),
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.sm),
          Text(
            'The worker flag ROLE_RULES_ENABLED must also be on in the '
            'deployment for any mode to take effect.',
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ],
      ]),
    );
  }
}

class _ChecklistItem extends StatelessWidget {
  final String text;

  const _ChecklistItem(this.text);

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.sm),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(AppIcons.checkRounded,
            size: AppSpacing.lg, color: AppColors.textSecondary),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            text,
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
        ),
      ]),
    );
  }
}

/// What Shadow mode has seen: the violations and unknown-person alerts
/// that would have been raised, so Enforce is never switched on blind.
class _ShadowCard extends StatelessWidget {
  final String siteId;
  final ShadowSummary? shadow;
  final String? shadowError;

  const _ShadowCard({
    required this.siteId,
    required this.shadow,
    required this.shadowError,
  });

  @override
  Widget build(BuildContext context) {
    final summary = shadow;
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
            child: Text('Shadow preview (last 7 days)',
                style: AppTypography.titleMedium),
          ),
          IconButton(
            key: const Key('roles-shadow-refresh'),
            tooltip: 'Refresh shadow preview',
            onPressed: () => context.read<RolesCubit>().refreshShadow(siteId),
            icon: const Icon(AppIcons.refresh),
          ),
        ]),
        const SizedBox(height: AppSpacing.sm),
        if (summary == null && shadowError != null) ...[
          Text(
            shadowError!,
            key: const Key('roles-shadow-error'),
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            onPressed: () => context.read<RolesCubit>().refreshShadow(siteId),
            icon: const Icon(AppIcons.refresh),
            label: const Text('Try again'),
          ),
        ] else if (summary == null || summary.isEmpty)
          Text(
            'No shadow activity recorded yet. Switch to Shadow mode and '
            'let the agent observe before enforcing.',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          )
        else ...[
          Wrap(
            spacing: AppSpacing.xl,
            runSpacing: AppSpacing.md,
            children: [
              _Stat(
                label: 'Would-be violations',
                value: '${summary.totalWouldViolate}',
              ),
              _Stat(label: 'Suppressed', value: '${summary.suppressed}'),
              _Stat(
                label: 'Unknown-person alerts',
                value: '${summary.totalUnknown}',
              ),
            ],
          ),
          if (summary.wouldViolate.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            _Breakdown(
              title: 'Would-be violations by rule',
              counts: summary.wouldViolate,
              label: ruleCodeLabel,
            ),
          ],
          if (summary.unknownBySeverity.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            _Breakdown(
              title: 'Unknown-person alerts by severity',
              counts: summary.unknownBySeverity,
              label: severityLabel,
            ),
          ],
          if (summary.byRole.isNotEmpty) ...[
            const SizedBox(height: AppSpacing.lg),
            _Breakdown(
              title: 'Would-be violations by role',
              counts: summary.byRole,
              label: (role) => role,
            ),
          ],
        ],
      ]),
    );
  }
}

class _Stat extends StatelessWidget {
  final String label;
  final String value;

  const _Stat({required this.label, required this.value});

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(value, style: AppTypography.titleLarge),
      const SizedBox(height: AppSpacing.xxs),
      Text(label,
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
    ]);
  }
}

/// One counted breakdown of the shadow preview, largest first.
class _Breakdown extends StatelessWidget {
  final String title;
  final Map<String, int> counts;
  final String Function(String) label;

  const _Breakdown({
    required this.title,
    required this.counts,
    required this.label,
  });

  @override
  Widget build(BuildContext context) {
    final entries = counts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(title, style: AppTypography.titleSmall),
      const SizedBox(height: AppSpacing.sm),
      for (final entry in entries)
        Padding(
          padding: const EdgeInsets.only(bottom: AppSpacing.xs),
          child: Row(children: [
            Expanded(
              child: Text(
                label(entry.key),
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.textSecondary),
              ),
            ),
            Text('${entry.value}', style: AppTypography.titleSmall),
          ]),
        ),
    ]);
  }
}

/// One role: what it allows by default, how many people are on it, and
/// the way into its per-zone rules.
class _RoleCard extends StatelessWidget {
  final String siteId;
  final PersonRole role;

  const _RoleCard({required this.siteId, required this.role});

  Future<void> _delete(BuildContext context) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
        title: Text('Delete the ${role.name} role?',
            style: AppTypography.titleLarge),
        content: Text(
          'Its defaults and zone rules are removed. Nobody is assigned '
          'to it, so no person\'s role changes.',
          style:
              AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: Key('role-delete-confirm-${role.id}'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete role'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final message =
        await context.read<RolesCubit>().deleteRole(siteId, role.id);
    if (!context.mounted) return;
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      AppToast.show(context, 'Deleted the ${role.name} role.',
          icon: AppIcons.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    final description = role.description;
    final deleteBlockedReason = role.isSystem
        ? 'System roles cannot be deleted'
        : role.assignedCount > 0
            ? 'Reassign its ${role.assignedCount} '
                '${role.assignedCount == 1 ? 'person' : 'people'} first'
            : null;
    return SoftCard(
      key: Key('role-card-${role.id}'),
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(child: Text(role.name, style: AppTypography.titleMedium)),
          if (role.isSystem) const _SystemBadge(),
        ]),
        const SizedBox(height: AppSpacing.sm),
        Text(
          role.defaultsSummary,
          style:
              AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
        if (description.trim().isNotEmpty) ...[
          const SizedBox(height: AppSpacing.xs),
          Text(
            description.trim(),
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ],
        const SizedBox(height: AppSpacing.md),
        Row(children: [
          Icon(AppIcons.people,
              size: AppSpacing.lg, color: AppColors.textMuted),
          const SizedBox(width: AppSpacing.xs),
          Text(
            role.assignedCount == 1
                ? '1 person'
                : '${role.assignedCount} people',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const Spacer(),
          OutlinedButton.icon(
            key: Key('role-rules-${role.id}'),
            onPressed: () =>
                context.push('/persons-roles/${role.id}', extra: role),
            icon: const Icon(AppIcons.safetyRules),
            label: const Text('Rules'),
          ),
          const SizedBox(width: AppSpacing.xs),
          IconButton(
            key: Key('role-edit-${role.id}'),
            tooltip: 'Edit role',
            onPressed: () =>
                showRoleFormDialog(context, siteId: siteId, role: role),
            icon: const Icon(AppIcons.edit),
          ),
          Tooltip(
            message: deleteBlockedReason ?? 'Delete role',
            child: IconButton(
              key: Key('role-delete-${role.id}'),
              onPressed:
                  deleteBlockedReason == null ? () => _delete(context) : null,
              icon: const Icon(AppIcons.delete),
            ),
          ),
        ]),
      ]),
    );
  }
}

/// Marks a seeded role (Worker / Management / Visitor): editable, never
/// deletable.
class _SystemBadge extends StatelessWidget {
  const _SystemBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: AppSpacing.badgePadding,
      decoration: BoxDecoration(
        color: AppColors.pillInactiveBg,
        borderRadius: AppRadius.pillAll,
      ),
      child: Text(
        'System',
        style:
            AppTypography.labelSmall.copyWith(color: AppColors.pillInactiveFg),
      ),
    );
  }
}
