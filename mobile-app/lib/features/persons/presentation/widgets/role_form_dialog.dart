import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/segmented.dart';
import '../../domain/entities/person_role.dart';
import '../cubit/roles_cubit.dart';

/// Creates a role, or edits an existing one's name and defaults.
///
/// Defaults are the floor of the rule stack: they apply wherever neither a
/// zone-type rule nor a specific-zone rule overrides them (those live on
/// the role's Rules page). System roles are editable here — they can be
/// renamed and re-ruled; only deletion is reserved.
///
/// Returns true when a role was saved, false when the operator backed out.
Future<bool> showRoleFormDialog(
  BuildContext context, {
  required String siteId,
  PersonRole? role,
}) async {
  final cubit = context.read<RolesCubit>();
  final saved = await showAppDialog<bool>(
    context: context,
    builder: (_) => _RoleFormDialog(cubit: cubit, siteId: siteId, role: role),
  );
  return saved ?? false;
}

class _RoleFormDialog extends StatefulWidget {
  final RolesCubit cubit;
  final String siteId;
  final PersonRole? role;

  const _RoleFormDialog({
    required this.cubit,
    required this.siteId,
    required this.role,
  });

  @override
  State<_RoleFormDialog> createState() => _RoleFormDialogState();
}

class _RoleFormDialogState extends State<_RoleFormDialog> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _description = TextEditingController();
  final TextEditingController _dwell = TextEditingController();

  // A brand-new role starts restricted, like Worker: the operator loosens
  // it deliberately rather than discovering it was open by default.
  RoleAccess _defaultAccess = RoleAccess.denied;
  bool _defaultMaskRequired = true;
  bool _defaultHairnetRequired = true;
  bool _saving = false;
  String? _error;

  bool get _isNew => widget.role == null;

  @override
  void initState() {
    super.initState();
    final role = widget.role;
    if (role != null) {
      _name.text = role.name;
      _description.text = role.description;
      _dwell.text = role.dwellLimitMin?.toString() ?? '';
      _defaultAccess = role.defaultAccess;
      _defaultMaskRequired = role.defaultMaskRequired;
      _defaultHairnetRequired = role.defaultHairnetRequired;
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _dwell.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final name = _name.text.trim();
    final dwellText = _dwell.text.trim();
    final dwell = dwellText.isEmpty ? null : int.tryParse(dwellText);
    String? error;
    if (name.isEmpty) {
      error = 'Give the role a name.';
    } else if (name.length > 100) {
      error = 'Role names can be at most 100 characters.';
    } else if (dwellText.isNotEmpty &&
        (dwell == null || dwell < 0 || dwell > 1440)) {
      error =
          'The dwell limit must be a whole number of minutes between 0 and 1440 (0 means No limit), or empty to Inherit door threshold.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final description = _description.text.trim();
    final message = _isNew
        ? await widget.cubit.createRole(
            widget.siteId,
            name: name,
            description: description,
            defaultAccess: _defaultAccess,
            defaultMaskRequired: _defaultMaskRequired,
            defaultHairnetRequired: _defaultHairnetRequired,
            dwellLimitMin: dwell,
          )
        : await widget.cubit.updateRole(
            widget.siteId,
            widget.role!.id,
            name: name,
            description: description,
            defaultAccess: _defaultAccess,
            defaultMaskRequired: _defaultMaskRequired,
            defaultHairnetRequired: _defaultHairnetRequired,
            dwellLimitMin: dwell,
          );
    if (!mounted) return;
    if (message != null) {
      setState(() {
        _saving = false;
        _error = message;
      });
      return;
    }
    Navigator.of(context).pop(true);
  }

  @override
  Widget build(BuildContext context) {
    final role = widget.role;
    return AlertDialog(
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
      title: Text(_isNew ? 'New role' : 'Edit role',
          style: AppTypography.titleLarge),
      content: ConstrainedBox(
        // Dialogs have no spacing token for width; this only caps how wide
        // the form stretches on desktop.
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (role != null && role.isSystem) ...[
                Text(
                  'This is a system role. You can rename it and change its '
                  'defaults and rules, but it cannot be deleted.',
                  style: AppTypography.bodyMedium
                      .copyWith(color: AppColors.textSecondary),
                ),
                const SizedBox(height: AppSpacing.lg),
              ],
              TextField(
                key: const Key('role-form-name'),
                controller: _name,
                enabled: !_saving,
                maxLength: 100,
                decoration: const InputDecoration(labelText: 'Role name'),
              ),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                key: const Key('role-form-description'),
                controller: _description,
                enabled: !_saving,
                minLines: 1,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Description (optional)',
                  hintText: 'Who this role is for',
                ),
              ),
              const SizedBox(height: AppSpacing.lg),
              Text('Default access', style: AppTypography.titleSmall),
              const SizedBox(height: AppSpacing.xs),
              Text(
                'Where people in this role may go when no zone rule says '
                'otherwise. Denied keeps them to the zones you explicitly '
                'allow on the Rules page.',
                style: AppTypography.bodySmall
                    .copyWith(color: AppColors.textMuted),
              ),
              const SizedBox(height: AppSpacing.sm),
              Segmented<RoleAccess>(
                options: RoleAccess.values,
                selected: _defaultAccess,
                label: (access) => access.label,
                onChanged: _saving
                    ? (_) {}
                    : (access) => setState(() => _defaultAccess = access),
              ),
              const SizedBox(height: AppSpacing.lg),
              SwitchListTile(
                key: const Key('role-form-mask'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Mask required by default'),
                value: _defaultMaskRequired,
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _defaultMaskRequired = v),
              ),
              SwitchListTile(
                key: const Key('role-form-hairnet'),
                contentPadding: EdgeInsets.zero,
                title: const Text('Hairnet required by default'),
                value: _defaultHairnetRequired,
                onChanged: _saving
                    ? null
                    : (v) => setState(() => _defaultHairnetRequired = v),
              ),
              const SizedBox(height: AppSpacing.lg),
              TextField(
                key: const Key('role-form-dwell'),
                controller: _dwell,
                enabled: !_saving,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'Dwell limit (minutes, optional)',
                  hintText: 'Empty: Inherit door threshold · 0: No limit',
                  helperText:
                      'Longest a person in this role may stay in one zone.',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: AppSpacing.lg),
                Row(children: [
                  Icon(AppIcons.info, color: AppColors.crimson),
                  const SizedBox(width: AppSpacing.sm),
                  Expanded(
                    child: Text(
                      _error!,
                      key: const Key('role-form-error'),
                      style: AppTypography.bodyMedium
                          .copyWith(color: AppColors.crimson),
                    ),
                  ),
                ]),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton.icon(
          key: const Key('role-form-save'),
          onPressed: _saving ? null : _save,
          icon: const Icon(AppIcons.save),
          label: Text(_saving ? 'Saving…' : 'Save role'),
        ),
      ],
    );
  }
}
