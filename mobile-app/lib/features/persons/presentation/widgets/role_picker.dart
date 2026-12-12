import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../domain/entities/person_role.dart';
import '../../domain/repositories/person_role_repository.dart';

/// Picks the role a person belongs to, from the site's own roles.
///
/// When no role is chosen yet, Worker is preselected (the restricted
/// default everyone starts on) and reported through [onChanged] once the
/// list arrives — a new enrollment is never silently role-less. If the
/// roles cannot be loaded the picker says so plainly and leaves the
/// choice null; the server applies the default Worker role in that case.
class RolePicker extends StatefulWidget {
  final String siteId;
  final String? roleId;
  final ValueChanged<String?> onChanged;
  final bool enabled;

  const RolePicker({
    super.key,
    required this.siteId,
    required this.roleId,
    required this.onChanged,
    this.enabled = true,
  });

  @override
  State<RolePicker> createState() => _RolePickerState();
}

class _RolePickerState extends State<RolePicker> {
  List<PersonRole>? _roles;
  bool _loading = true;
  bool _failed = false;

  /// Guards against a slow load for a previous site landing after the
  /// picker has already moved on to another one.
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _load(initial: true);
  }

  @override
  void didUpdateWidget(RolePicker oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.siteId != widget.siteId) _load();
  }

  Future<void> _load({bool initial = false}) async {
    final generation = ++_loadGeneration;
    if (!initial) {
      setState(() {
        _loading = true;
        _failed = false;
      });
    }
    if (!sl.isRegistered<IPersonRoleRepository>()) {
      if (mounted && generation == _loadGeneration) {
        setState(() {
          _loading = false;
          _failed = true;
        });
      }
      return;
    }
    try {
      final roles = await sl<IPersonRoleRepository>().getRoles(widget.siteId);
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _roles = roles;
        _loading = false;
      });
      _preselectIfNeeded(roles);
    } catch (_) {
      if (!mounted || generation != _loadGeneration) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  /// A null (or stale, no longer existing) choice falls back to Worker,
  /// else the first role, reported after this frame so the parent is not
  /// rebuilt mid-build.
  void _preselectIfNeeded(List<PersonRole> roles) {
    if (roles.isEmpty) return;
    final current = widget.roleId;
    if (current != null && roles.any((r) => r.id == current)) return;
    final fallback = roles.firstWhere(
      (r) => r.name == 'Worker',
      orElse: () => roles.first,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onChanged(fallback.id);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return DropdownButtonFormField<String>(
        initialValue: null,
        items: const [],
        onChanged: null,
        decoration: const InputDecoration(
          labelText: 'Role',
          hintText: 'Loading roles…',
        ),
      );
    }
    final roles = _roles ?? const <PersonRole>[];
    if (_failed || roles.isEmpty) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        DropdownButtonFormField<String>(
          initialValue: null,
          items: const [],
          onChanged: null,
          decoration: const InputDecoration(
            labelText: 'Role',
            hintText: 'Roles unavailable',
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Text(
          _failed
              ? 'Roles could not be loaded. The default Worker role will apply.'
              : 'No roles are set up for this site yet. The default Worker role will apply.',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
      ]);
    }
    final selectedId =
        roles.any((r) => r.id == widget.roleId) ? widget.roleId : null;
    final selected =
        selectedId == null ? null : roles.firstWhere((r) => r.id == selectedId);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      DropdownButtonFormField<String>(
        // Re-keyed on the selection so initialValue tracks preselection
        // and external changes (the deprecated value: did this itself).
        key: ValueKey('role-picker-$selectedId'),
        initialValue: selectedId,
        decoration: const InputDecoration(labelText: 'Role'),
        items: [
          for (final role in roles)
            DropdownMenuItem<String>(
              value: role.id,
              child: Text(role.name),
            ),
        ],
        onChanged: widget.enabled ? widget.onChanged : null,
      ),
      if (selected != null) ...[
        const SizedBox(height: AppSpacing.sm),
        Text(
          selected.defaultsSummary,
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
      ],
    ]);
  }
}
