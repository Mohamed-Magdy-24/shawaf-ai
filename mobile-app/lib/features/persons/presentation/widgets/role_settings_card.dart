import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../zones/domain/entities/zone.dart';
import '../../domain/entities/person_role.dart';
import '../cubit/roles_cubit.dart';
import 'role_labels.dart';

/// The visitor role and unknown-person severity settings, edited as
/// one draft with an explicit Save — the settings endpoint replaces
/// the record wholesale, so a half-edited state must never reach it.
///
/// The visitor role is the role a marked visit is held to while its
/// window runs. Severity decides how loudly an unknown person in each
/// kind of zone is raised; a zone type left on Default follows the
/// backend seed (restricted entry critical, PPE-required elevated,
/// everything else routine), named on each row so Default is never a
/// guess.
class RoleSettingsCard extends StatefulWidget {
  final String siteId;
  final List<PersonRole> roles;
  final RoleRulesSettings? settings;

  const RoleSettingsCard({
    super.key,
    required this.siteId,
    required this.roles,
    required this.settings,
  });

  @override
  State<RoleSettingsCard> createState() => _RoleSettingsCardState();
}

class _RoleSettingsCardState extends State<RoleSettingsCard> {
  /// Draft edits, keyed to the settings they were made against. When
  /// the server settings change under the card (mode switch, refresh,
  /// another site) the draft resets to the new truth instead of
  /// saving stale values over it.
  RoleRulesSettings? _base;
  String? _visitorRoleId;
  Map<ZoneType, AlertSeverity?> _severity = const {};
  bool _saving = false;

  void _syncDraft() {
    final settings = widget.settings;
    if (settings == _base) return;
    _base = settings;
    _visitorRoleId = settings?.visitorRoleId;
    _severity = {
      for (final type in ZoneType.values)
        type: settings?.severityOverrideFor(type),
    };
  }

  bool get _dirty {
    final base = _base;
    if (base == null) return false;
    if (_visitorRoleId != base.visitorRoleId) return true;
    for (final type in ZoneType.values) {
      if (_severity[type] != base.severityOverrideFor(type)) return true;
    }
    return false;
  }

  void _discard() {
    setState(() {
      _base = null;
      _syncDraft();
    });
  }

  Future<void> _save() async {
    final base = _base;
    if (base == null || _saving) return;
    // Merge the edited zone types over the loaded map: entries this
    // editor does not know (a future zone type, a hand-set value)
    // ride along untouched instead of being cleared by the
    // wholesale-replace endpoint.
    final merged = Map<String, String>.of(base.severityByZoneType);
    for (final type in ZoneType.values) {
      final pinned = _severity[type];
      if (pinned == null) {
        merged.remove(type.wire);
      } else {
        merged[type.wire] = pinned.wire;
      }
    }
    setState(() => _saving = true);
    final message = await context.read<RolesCubit>().saveVisitorAndSeverity(
          widget.siteId,
          visitorRoleId: _visitorRoleId,
          severityByZoneType: merged,
        );
    if (!mounted) return;
    setState(() => _saving = false);
    if (message != null) {
      AppToast.show(context, message, icon: AppIcons.error);
    } else {
      // The cubit emitted the saved settings; the next build re-syncs
      // the draft from them, which also clears the dirty state.
      AppToast.show(context, 'Visitor and severity settings saved.',
          icon: AppIcons.success);
    }
  }

  @override
  Widget build(BuildContext context) {
    _syncDraft();
    final settings = widget.settings;
    return SoftCard(
      padding: AppSpacing.p20,
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Visitors and unknown-person severity',
            style: AppTypography.titleMedium),
        const SizedBox(height: AppSpacing.sm),
        if (settings == null) ...[
          Text(
            'The role settings could not be loaded. Refresh to try '
            'again.',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.md),
          OutlinedButton.icon(
            onPressed: () => context.read<RolesCubit>().load(widget.siteId),
            icon: const Icon(AppIcons.refresh),
            label: const Text('Try again'),
          ),
        ] else ...[
          Text(
            'A marked visit is held to the visitor role while its '
            'window runs. Severity decides how loudly an unknown '
            'person in each kind of zone is raised.',
            style: AppTypography.bodyMedium
                .copyWith(color: AppColors.textSecondary),
          ),
          const SizedBox(height: AppSpacing.lg),
          _VisitorRolePicker(
            roles: widget.roles,
            visitorRoleId: _visitorRoleId,
            enabled: !_saving,
            onChanged: (id) => setState(() => _visitorRoleId = id),
          ),
          const SizedBox(height: AppSpacing.lg),
          Text('Unknown-person severity by zone type',
              style: AppTypography.titleSmall),
          const SizedBox(height: AppSpacing.sm),
          for (final type in ZoneType.values) ...[
            _SeverityRow(
              type: type,
              pinned: _severity[type],
              enabled: !_saving,
              onChanged: (severity) =>
                  setState(() => _severity = {..._severity, type: severity}),
            ),
            const SizedBox(height: AppSpacing.md),
          ],
          if (_dirty)
            Row(children: [
              FilledButton.icon(
                key: const Key('roles-settings-save'),
                onPressed: _saving ? null : _save,
                icon: const Icon(AppIcons.success),
                label: Text(_saving ? 'Saving…' : 'Save settings'),
              ),
              const SizedBox(width: AppSpacing.sm),
              TextButton(
                key: const Key('roles-settings-discard'),
                onPressed: _saving ? null : _discard,
                child: const Text('Discard'),
              ),
            ]),
        ],
      ]),
    );
  }
}

/// Which role a marked visit is held to, or none designated. A saved
/// id whose role no longer exists stays selectable (named honestly)
/// so saving an unrelated severity edit cannot silently clear it.
class _VisitorRolePicker extends StatelessWidget {
  final List<PersonRole> roles;
  final String? visitorRoleId;
  final bool enabled;
  final ValueChanged<String?> onChanged;

  const _VisitorRolePicker({
    required this.roles,
    required this.visitorRoleId,
    required this.enabled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final staleId = visitorRoleId != null &&
            !roles.any((r) => r.id == visitorRoleId)
        ? visitorRoleId
        : null;
    final selected = visitorRoleId == null || staleId != null
        ? null
        : roles.firstWhere((r) => r.id == visitorRoleId);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      DropdownButtonFormField<String?>(
        // Re-keyed on the selection so initialValue tracks draft
        // edits and discards (the deprecated value: did this itself).
        key: ValueKey('visitor-role-$visitorRoleId'),
        initialValue: visitorRoleId,
        decoration: const InputDecoration(labelText: 'Visitor role'),
        items: [
          const DropdownMenuItem<String?>(
            value: null,
            child: Text('None designated'),
          ),
          if (staleId != null)
            DropdownMenuItem<String?>(
              value: staleId,
              child: Text('Unknown role ($staleId)'),
            ),
          for (final role in roles)
            DropdownMenuItem<String?>(
              value: role.id,
              child: Text(role.name),
            ),
        ],
        onChanged: enabled ? onChanged : null,
      ),
      const SizedBox(height: AppSpacing.sm),
      Text(
        staleId != null
            ? 'The saved visitor role no longer exists. Pick a role, '
                'or None designated, then save.'
            : selected == null
                ? 'No visitor role is designated; marked visits are '
                    'not held to a role\'s restrictions.'
                : selected.defaultsSummary,
        style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
      ),
    ]);
  }
}

/// One zone type's severity: Default (the backend seed, named) or a
/// pinned routine / elevated / critical override.
class _SeverityRow extends StatelessWidget {
  final ZoneType type;
  final AlertSeverity? pinned;
  final bool enabled;
  final ValueChanged<AlertSeverity?> onChanged;

  const _SeverityRow({
    required this.type,
    required this.pinned,
    required this.enabled,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final seed = defaultAlertSeverity(type);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(
          child: Text(zoneTypeEnglishLabel(type),
              style: AppTypography.bodyMedium),
        ),
        Text(
          'Effective: ${(pinned ?? seed).label}',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
      ]),
      const SizedBox(height: AppSpacing.xs),
      Wrap(
        spacing: AppSpacing.xs,
        runSpacing: AppSpacing.xs,
        children: [
          FilterPill(
            label: 'Default (${seed.label})',
            active: pinned == null,
            onTap: enabled ? () => onChanged(null) : () {},
          ),
          for (final severity in AlertSeverity.values)
            FilterPill(
              label: severity.label,
              active: pinned == severity,
              onTap: enabled ? () => onChanged(severity) : () {},
            ),
        ],
      ),
    ]);
  }
}
