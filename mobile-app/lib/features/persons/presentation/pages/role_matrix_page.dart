import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../zones/domain/entities/zone.dart';
import '../../../zones/presentation/widgets/schedule_editor.dart';
import '../../../zones/presentation/widgets/zone_labels.dart' show zoneTypeIcon;
import '../../domain/entities/person_role.dart';
import '../cubit/role_matrix_cubit.dart';
import '../widgets/role_labels.dart';

/// One role's rule matrix: exceptions per zone type, then per specific
/// zone, over the role's defaults.
///
/// Resolution order is specific zone, then zone type, then role default.
/// Every control can also be left on Inherit, and each card shows the
/// effective result so the operator never has to simulate the stack in
/// their head. Nothing is written until Save rules.
class RoleMatrixPage extends StatefulWidget {
  final String roleId;

  /// The role as opened from the Roles page. A deep link without it has
  /// nothing honest to show, so the page says so instead of guessing.
  final PersonRole? seed;

  const RoleMatrixPage({super.key, required this.roleId, this.seed});

  @override
  State<RoleMatrixPage> createState() => _RoleMatrixPageState();
}

class _RoleMatrixPageState extends State<RoleMatrixPage> {
  String? _loadedForSite;

  /// The save failure as returned by the cubit, shown in the save bar
  /// alongside (or instead of) the state's own copy.
  String? _saveError;

  void _maybeLoad(String siteId) {
    final seed = widget.seed;
    if (seed == null || _loadedForSite == siteId) return;
    _loadedForSite = siteId;
    context.read<RoleMatrixCubit>().load(siteId, seed);
  }

  void _back() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/persons-roles');
    }
  }

  Future<void> _save(RoleMatrixLoaded state) async {
    final message = await context.read<RoleMatrixCubit>().save();
    if (!mounted) return;
    if (message != null) {
      setState(() => _saveError = message);
      return;
    }
    setState(() => _saveError = null);
    AppToast.show(context, 'Rules saved for ${state.role.name}.',
        icon: AppIcons.success);
  }

  @override
  Widget build(BuildContext context) {
    final seed = widget.seed;
    if (seed == null) {
      return Scaffold(
        backgroundColor: AppColors.canvas,
        appBar: AppBar(
          title: const Text('Role rules'),
          leading: IconButton(
            icon: const Icon(AppIcons.back),
            onPressed: _back,
          ),
        ),
        body: Padding(
          padding: AppSpacing.p20,
          child: SoftCard(
            padding: AppSpacing.p20,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Open this role from the Roles page.',
                    style: AppTypography.titleMedium),
                const SizedBox(height: AppSpacing.sm),
                Text(
                  'This link does not say which role\'s rules to edit, '
                  'so there is nothing safe to show here.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpacing.md),
                FilledButton.icon(
                  onPressed: () => context.go('/persons-roles'),
                  icon: const Icon(AppIcons.back),
                  label: const Text('Back to Roles'),
                ),
              ],
            ),
          ),
        ),
      );
    }
    return BlocListener<SiteCubit, SiteState>(
      listener: (context, siteState) {
        if (siteState is SiteLoaded) _maybeLoad(siteState.selectedSite.id);
      },
      child: BlocBuilder<SiteCubit, SiteState>(
        builder: (context, siteState) {
          if (siteState is! SiteLoaded) {
            return Scaffold(
              backgroundColor: AppColors.canvas,
              appBar: AppBar(
                title: Text('${seed.name} rules'),
                leading: IconButton(
                  icon: const Icon(AppIcons.back),
                  onPressed: _back,
                ),
              ),
              body: const Center(child: Text('Select a site first')),
            );
          }
          final siteId = siteState.selectedSite.id;
          _maybeLoad(siteId);
          return BlocBuilder<RoleMatrixCubit, RoleMatrixState>(
            builder: (context, state) {
              final loaded = state is RoleMatrixLoaded ? state : null;
              return Scaffold(
                backgroundColor: AppColors.canvas,
                appBar: AppBar(
                  title: Text('${loaded?.role.name ?? seed.name} rules'),
                  leading: IconButton(
                    icon: const Icon(AppIcons.back),
                    onPressed: _back,
                  ),
                ),
                body: _body(context, state, siteId, seed),
                bottomNavigationBar:
                    loaded == null ? null : _saveBar(context, loaded),
              );
            },
          );
        },
      ),
    );
  }

  Widget _body(
    BuildContext context,
    RoleMatrixState state,
    String siteId,
    PersonRole seed,
  ) {
    if (state is RoleMatrixError) {
      return Padding(
        padding: AppSpacing.p20,
        child: SoftCard(
          padding: AppSpacing.p20,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                state.message,
                key: const Key('matrix-error'),
                style: AppTypography.bodyMedium
                    .copyWith(color: AppColors.textSecondary),
              ),
              const SizedBox(height: AppSpacing.md),
              OutlinedButton.icon(
                onPressed: () {
                  _loadedForSite = null;
                  _maybeLoad(siteId);
                },
                icon: const Icon(AppIcons.refresh),
                label: const Text('Try again'),
              ),
            ],
          ),
        ),
      );
    }
    if (state is! RoleMatrixLoaded) {
      return const Center(child: CircularProgressIndicator());
    }
    return ListView(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.xl,
        AppSpacing.sm,
        AppSpacing.xl,
        AppSpacing.xxxl,
      ),
      children: [
        SoftCard(
          padding: AppSpacing.p20,
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('How these rules resolve', style: AppTypography.titleMedium),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'A specific-zone rule beats a zone-type rule, which beats '
              'the role default. Leave a control on Inherit to take the '
              'value from the level above — the Effective line on each '
              'card shows the result.',
              style: AppTypography.bodyMedium
                  .copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: AppSpacing.sm),
            Text(
              'Role defaults: ${state.role.defaultsSummary}',
              style:
                  AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
            ),
          ]),
        ),
        const SizedBox(height: AppSpacing.xl),
        Text('Zone-type rules', style: AppTypography.titleLarge),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Apply to every zone of that type, unless a specific zone below '
          'overrides them.',
          style:
              AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        LayoutBuilder(builder: (context, constraints) {
          final cards = [
            for (final type in ZoneType.values)
              _RuleCard(
                key: Key('matrix-type-${type.wire}'),
                title: zoneTypeEnglishLabel(type),
                icon: zoneTypeIcon(type),
                rule: state.ruleForType(type) ?? RoleZoneRule(zoneType: type),
                effective: state.effectiveForType(type),
                onChanged: (rule) =>
                    context.read<RoleMatrixCubit>().updateRule(rule),
              ),
          ];
          if (constraints.maxWidth < 900) {
            return Column(children: [
              for (final card in cards) ...[
                card,
                const SizedBox(height: AppSpacing.sm),
              ],
            ]);
          }
          return Wrap(
            spacing: AppSpacing.lg,
            runSpacing: AppSpacing.lg,
            children: [
              for (final card in cards)
                SizedBox(
                  width: (constraints.maxWidth - AppSpacing.lg) / 2,
                  child: card,
                ),
            ],
          );
        }),
        const SizedBox(height: AppSpacing.xl),
        Text('Specific zones', style: AppTypography.titleLarge),
        const SizedBox(height: AppSpacing.xs),
        Text(
          'Exceptions for one drawn zone. These win over the zone-type '
          'rules above.',
          style:
              AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: AppSpacing.md),
        if (state.zonesError != null)
          SoftCard(
            padding: AppSpacing.p20,
            child: Text(
              'The site\'s zones could not be loaded, so per-zone '
              'exceptions cannot be edited right now. The zone-type '
              'rules above still work. (${state.zonesError})',
              key: const Key('matrix-zones-error'),
              style: AppTypography.bodyMedium
                  .copyWith(color: AppColors.textSecondary),
            ),
          )
        else if (state.zones.isEmpty)
          SoftCard(
            padding: AppSpacing.p20,
            child: Text(
              'No zones drawn yet. Draw zones on the floor map, then set '
              'per-zone exceptions here.',
              style: AppTypography.bodyMedium
                  .copyWith(color: AppColors.textSecondary),
            ),
          )
        else
          LayoutBuilder(builder: (context, constraints) {
            final cards = [
              for (final zone in state.zones)
                _RuleCard(
                  key: Key('matrix-zone-${zone.id}'),
                  title: zone.name,
                  subtitle: zoneTypeEnglishLabel(zone.type),
                  icon: zoneTypeIcon(zone.type),
                  rule:
                      state.ruleForZone(zone) ?? RoleZoneRule(zoneId: zone.id),
                  effective: state.effectiveForZone(zone),
                  onChanged: (rule) =>
                      context.read<RoleMatrixCubit>().updateRule(rule),
                ),
            ];
            if (constraints.maxWidth < 900) {
              return Column(children: [
                for (final card in cards) ...[
                  card,
                  const SizedBox(height: AppSpacing.sm),
                ],
              ]);
            }
            return Wrap(
              spacing: AppSpacing.lg,
              runSpacing: AppSpacing.lg,
              children: [
                for (final card in cards)
                  SizedBox(
                    width: (constraints.maxWidth - AppSpacing.lg) / 2,
                    child: card,
                  ),
              ],
            );
          }),
      ],
    );
  }

  Widget _saveBar(BuildContext context, RoleMatrixLoaded state) {
    final error = state.saveError ?? _saveError;
    return Container(
      decoration: BoxDecoration(
        color: AppColors.panel,
        border: Border(top: BorderSide(color: AppColors.borderSubtle)),
      ),
      child: SafeArea(
        child: Padding(
          padding: AppSpacing.p16,
          child: Row(children: [
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    state.dirty ? 'Unsaved changes' : 'All changes saved',
                    style: AppTypography.titleSmall,
                  ),
                  if (error != null) ...[
                    const SizedBox(height: AppSpacing.xxs),
                    Text(
                      error,
                      key: const Key('matrix-save-error'),
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.crimson),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: AppSpacing.md),
            OutlinedButton(
              key: const Key('matrix-discard'),
              onPressed: state.dirty && !state.saving
                  ? () {
                      setState(() => _saveError = null);
                      context.read<RoleMatrixCubit>().discard();
                    }
                  : null,
              child: const Text('Discard'),
            ),
            const SizedBox(width: AppSpacing.sm),
            FilledButton.icon(
              key: const Key('matrix-save'),
              onPressed:
                  state.dirty && !state.saving ? () => _save(state) : null,
              icon: const Icon(AppIcons.save),
              label: Text(state.saving ? 'Saving…' : 'Save rules'),
            ),
          ]),
        ),
      ),
    );
  }
}

/// One editable rule — a zone type's or a specific zone's — with its
/// resolved effective values underneath.
class _RuleCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final IconData icon;
  final RoleZoneRule rule;
  final EffectiveRoleRule effective;
  final ValueChanged<RoleZoneRule> onChanged;

  const _RuleCard({
    super.key,
    required this.title,
    this.subtitle,
    required this.icon,
    required this.rule,
    required this.effective,
    required this.onChanged,
  });

  String get _effectiveLine {
    final dwell = effective.dwellLimitMin;
    return 'Effective: ${effective.access.label}'
        ' · Mask ${effective.maskRequired ? 'required' : 'not required'}'
        ' · Hairnet ${effective.hairnetRequired ? 'required' : 'not required'}'
        ' · Dwell ${dwellLimitLabel(dwell)}'
        ' · Schedule ${scheduleSummaryEnglish(effective.schedule)}';
  }

  Future<void> _editSchedule(BuildContext context) async {
    var windows = rule.schedule?.windows ?? const <ScheduleWindow>[];
    await showAppDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          backgroundColor: AppColors.panel,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          title: Text('Schedule — $title', style: AppTypography.titleLarge),
          content: ConstrainedBox(
            // Dialogs have no spacing token for width; this only caps how
            // wide the editor stretches on desktop.
            constraints: const BoxConstraints(maxWidth: 560),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'The windows when this rule applies. No windows means '
                    'the rule is always active.',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: AppSpacing.lg),
                  ScheduleEditor(
                    windows: windows,
                    onChanged: (next) => setDialogState(() => windows = next),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () {
                onChanged(rule.copyWith(clearSchedule: true));
                Navigator.pop(ctx);
              },
              child: const Text('Clear schedule'),
            ),
            FilledButton(
              onPressed: () {
                onChanged(rule.copyWith(schedule: ZoneSchedule(windows)));
                Navigator.pop(ctx);
              },
              child: const Text('Apply schedule'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Icon(icon, color: AppColors.textSecondary),
          const SizedBox(width: AppSpacing.sm),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: AppTypography.titleMedium),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textMuted),
                  ),
              ],
            ),
          ),
          if (rule.isEmpty)
            Text(
              'Inheriting',
              style:
                  AppTypography.labelSmall.copyWith(color: AppColors.textMuted),
            ),
        ]),
        const SizedBox(height: AppSpacing.lg),
        Wrap(
          spacing: AppSpacing.xl,
          runSpacing: AppSpacing.lg,
          children: [
            _ControlGroup(
              label: 'Access',
              child: AccessTriState(
                value: rule.access,
                onChanged: (access) => onChanged(access == null
                    ? rule.copyWith(clearAccess: true)
                    : rule.copyWith(access: access)),
              ),
            ),
            _ControlGroup(
              label: 'Mask',
              child: BoolTriState(
                value: rule.maskRequired,
                trueLabel: 'Mask required',
                falseLabel: 'Not required',
                onChanged: (required) => onChanged(required == null
                    ? rule.copyWith(clearMask: true)
                    : rule.copyWith(maskRequired: required)),
              ),
            ),
            _ControlGroup(
              label: 'Hairnet',
              child: BoolTriState(
                value: rule.hairnetRequired,
                trueLabel: 'Hairnet required',
                falseLabel: 'Not required',
                onChanged: (required) => onChanged(required == null
                    ? rule.copyWith(clearHairnet: true)
                    : rule.copyWith(hairnetRequired: required)),
              ),
            ),
            _ControlGroup(
              label: 'Dwell limit',
              child: _DwellEditor(
                value: rule.dwellLimitMin,
                onChanged: (dwell) => onChanged(dwell == null
                    ? rule.copyWith(clearDwell: true)
                    : rule.copyWith(dwellLimitMin: dwell)),
              ),
            ),
            _ControlGroup(
              label: 'Schedule',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    scheduleSummaryEnglish(rule.schedule),
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: AppSpacing.sm),
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _editSchedule(context),
                        icon: const Icon(AppIcons.responseUptime),
                        label: const Text('Edit schedule'),
                      ),
                      if (rule.schedule != null)
                        TextButton(
                          onPressed: () =>
                              onChanged(rule.copyWith(clearSchedule: true)),
                          child: const Text('Clear schedule'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: AppSpacing.lg),
        Text(
          _effectiveLine,
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
      ]),
    );
  }
}

/// A labelled control cluster inside a rule card.
class _ControlGroup extends StatelessWidget {
  final String label;
  final Widget child;

  const _ControlGroup({required this.label, required this.child});

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: AppTypography.titleSmall),
        const SizedBox(height: AppSpacing.sm),
        child,
      ],
    );
  }
}

/// Dwell-limit override: inherit until the operator sets a number of
/// minutes (0 = no limit), clearable back to inherit. Only whole minutes in 0..1440 are
/// reported upward; anything else is explained inline and not saved.
class _DwellEditor extends StatefulWidget {
  final int? value;
  final ValueChanged<int?> onChanged;

  const _DwellEditor({required this.value, required this.onChanged});

  @override
  State<_DwellEditor> createState() => _DwellEditorState();
}

class _DwellEditorState extends State<_DwellEditor> {
  final TextEditingController _controller = TextEditingController();
  bool _editing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _editing = widget.value != null;
    _controller.text = widget.value?.toString() ?? '';
  }

  @override
  void didUpdateWidget(_DwellEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      final text = widget.value?.toString() ?? '';
      if (_controller.text != text) _controller.text = text;
      if (widget.value == null) _editing = false;
      _error = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _onTextChanged(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      setState(() => _error = 'Enter minutes, or clear to inherit.');
      return;
    }
    final parsed = int.tryParse(trimmed);
    if (parsed == null || parsed < 0 || parsed > 1440) {
      setState(() => _error = 'Use whole minutes, 0 (no limit) to 1440.');
      return;
    }
    setState(() => _error = null);
    widget.onChanged(parsed);
  }

  @override
  Widget build(BuildContext context) {
    if (!_editing) {
      return OutlinedButton(
        onPressed: () => setState(() => _editing = true),
        child: const Text('Dwell: Inherit door threshold'),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(
          // Wide enough for "1440" plus the suffix; derived from spacing
          // tokens because fields have no width token.
          width: AppSpacing.xxxl + AppSpacing.xl,
          child: TextField(
            controller: _controller,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              isDense: true,
              hintText: '0 = No limit',
              suffixText: 'min',
            ),
            onChanged: _onTextChanged,
          ),
        ),
        IconButton(
          tooltip: 'Inherit dwell limit',
          onPressed: () {
            setState(() {
              _editing = false;
              _error = null;
              _controller.clear();
            });
            widget.onChanged(null);
          },
          icon: const Icon(AppIcons.clear),
        ),
      ]),
      if (_error != null) ...[
        const SizedBox(height: AppSpacing.xs),
        Text(
          _error!,
          style: AppTypography.bodySmall.copyWith(color: AppColors.crimson),
        ),
      ],
    ]);
  }
}
