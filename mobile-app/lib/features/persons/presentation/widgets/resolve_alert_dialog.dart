import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../domain/entities/unknown_alert.dart';
import '../cubit/unknown_alerts_cubit.dart';
import 'person_formatters.dart';

enum _ResolveAction { enroll, visit, dismiss }

/// Resolves one unknown alert the way Magdy decided: enroll the
/// person (with their role), mark a visit (with its expiry), or
/// dismiss with a reason. Returns true when the alert was resolved.
Future<bool?> showResolveAlertDialog(
  BuildContext context, {
  required UnknownAlert alert,
}) {
  final cubit = context.read<UnknownAlertsCubit>();
  return showAppDialog<bool>(
    context: context,
    builder: (ctx) => BlocProvider.value(
      value: cubit,
      child: _ResolveAlertDialog(alert: alert),
    ),
  );
}

class _ResolveAlertDialog extends StatefulWidget {
  final UnknownAlert alert;

  const _ResolveAlertDialog({required this.alert});

  @override
  State<_ResolveAlertDialog> createState() => _ResolveAlertDialogState();
}

class _ResolveAlertDialogState extends State<_ResolveAlertDialog> {
  _ResolveAction _action = _ResolveAction.enroll;
  bool _busy = false;
  String? _error;

  final _businessId = TextEditingController();
  final _fullName = TextEditingController();
  String? _roleId;

  final _visitorName = TextEditingController();
  final _hostName = TextEditingController();
  final _purpose = TextEditingController();
  late DateTime _validUntil;
  final Set<String> _allowedZoneIds = {};

  String _dismissReason = 'False detection';
  final _dismissNote = TextEditingController();

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    // Default window: until the end of the operator's local day,
    // sent as explicit bounds (never a server-side guess).
    _validUntil = DateTime(now.year, now.month, now.day, 23, 59);
    final state = context.read<UnknownAlertsCubit>().state;
    if (state is UnknownAlertsLoaded) {
      for (final role in state.roles) {
        if (role.name.toLowerCase() == 'worker') _roleId = role.id;
      }
    }
  }

  @override
  void dispose() {
    _businessId.dispose();
    _fullName.dispose();
    _visitorName.dispose();
    _hostName.dispose();
    _purpose.dispose();
    _dismissNote.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final cubit = context.read<UnknownAlertsCubit>();
    setState(() {
      _busy = true;
      _error = null;
    });
    final outcome = switch (_action) {
      _ResolveAction.enroll => await cubit.enroll(
          widget.alert.id,
          businessId: _businessId.text.trim(),
          fullName: _fullName.text.trim(),
          roleId: _roleId,
        ),
      _ResolveAction.visit => await cubit.markAsVisit(
          widget.alert.id,
          visitorName: _visitorName.text.trim(),
          hostName: _hostName.text.trim(),
          purpose: _purpose.text.trim(),
          validFrom: DateTime.now(),
          validUntil: _validUntil,
          allowedZoneIds: _allowedZoneIds.toList(),
        ),
      _ResolveAction.dismiss => await cubit.dismiss(
          widget.alert.id,
          reason: _dismissNote.text.trim().isEmpty
              ? _dismissReason
              : '$_dismissReason — ${_dismissNote.text.trim()}',
        ),
    };
    if (!mounted) return;
    if (outcome.error != null) {
      setState(() {
        _busy = false;
        _error = outcome.error;
      });
      return;
    }
    AppToast.show(
      context,
      switch (_action) {
        _ResolveAction.enroll => 'Enrolled. Their violations will carry their record from now on.',
        _ResolveAction.visit => 'Marked as visit until ${DateFormat('MMM d, HH:mm').format(_validUntil)}.',
        _ResolveAction.dismiss => 'Alert dismissed.',
      },
      icon: AppIcons.success,
    );
    Navigator.of(context).pop(true);
  }

  bool get _canSubmit {
    if (_busy) return false;
    return switch (_action) {
      _ResolveAction.enroll =>
        _businessId.text.trim().isNotEmpty && _fullName.text.trim().isNotEmpty,
      _ResolveAction.visit => _validUntil.isAfter(DateTime.now()),
      _ResolveAction.dismiss => true,
    };
  }

  Future<void> _pickValidUntil() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _validUntil,
      firstDate: DateTime.now(),
      lastDate: DateTime.now().add(const Duration(days: 31)),
    );
    if (date == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(_validUntil),
    );
    if (!mounted) return;
    setState(() {
      _validUntil = DateTime(
        date.year,
        date.month,
        date.day,
        time?.hour ?? 23,
        time?.minute ?? 59,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final alert = widget.alert;
    final state = context.watch<UnknownAlertsCubit>().state;
    final roles = state is UnknownAlertsLoaded ? state.roles : const <RoleOption>[];
    final zones = state is UnknownAlertsLoaded ? state.zones : const [];
    return AlertDialog(
      title: Text(alertCauseLabel(alert.identityStatus)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                [
                  if (alert.zoneName.isNotEmpty) alert.zoneName,
                  if (alert.cameraName.isNotEmpty) alert.cameraName,
                  formatDateTime(alert.lastSeenAt ?? alert.firstSeenAt),
                ].join(' · '),
                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
              ),
              AppSpacing.vGap16,
              SegmentedButton<_ResolveAction>(
                key: const Key('resolve-action'),
                segments: const [
                  ButtonSegment(
                    value: _ResolveAction.enroll,
                    icon: Icon(AppIcons.addPerson),
                    label: Text('Enroll'),
                  ),
                  ButtonSegment(
                    value: _ResolveAction.visit,
                    icon: Icon(AppIcons.idBadge),
                    label: Text('Visit'),
                  ),
                  ButtonSegment(
                    value: _ResolveAction.dismiss,
                    icon: Icon(AppIcons.cancel),
                    label: Text('Dismiss'),
                  ),
                ],
                selected: {_action},
                onSelectionChanged: _busy
                    ? null
                    : (s) => setState(() => _action = s.first),
              ),
              AppSpacing.vGap16,
              if (_action == _ResolveAction.enroll) ...[
                TextField(
                  key: const Key('resolve-business-id'),
                  controller: _businessId,
                  decoration: const InputDecoration(labelText: 'ID'),
                  onChanged: (_) => setState(() {}),
                ),
                AppSpacing.vGap12,
                TextField(
                  key: const Key('resolve-full-name'),
                  controller: _fullName,
                  decoration: const InputDecoration(labelText: 'Full name'),
                  onChanged: (_) => setState(() {}),
                ),
                AppSpacing.vGap12,
                DropdownButtonFormField<String?>(
                  key: const Key('resolve-role'),
                  initialValue: _roleId,
                  decoration: const InputDecoration(labelText: 'Role'),
                  items: [
                    const DropdownMenuItem<String?>(
                      value: null,
                      child: Text('Default (Worker)'),
                    ),
                    for (final role in roles)
                      DropdownMenuItem<String?>(
                        value: role.id,
                        child: Text(role.name),
                      ),
                  ],
                  onChanged: _busy ? null : (v) => setState(() => _roleId = v),
                ),
                AppSpacing.vGap8,
                Text(
                  'The alert photo becomes their enrollment photo. '
                  'No violation is created for this sighting.',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
                ),
              ] else if (_action == _ResolveAction.visit) ...[
                TextField(
                  key: const Key('resolve-visitor-name'),
                  controller: _visitorName,
                  decoration: const InputDecoration(labelText: 'Visitor name (optional)'),
                ),
                AppSpacing.vGap12,
                TextField(
                  key: const Key('resolve-host-name'),
                  controller: _hostName,
                  decoration: const InputDecoration(labelText: 'Host (optional)'),
                ),
                AppSpacing.vGap12,
                TextField(
                  key: const Key('resolve-purpose'),
                  controller: _purpose,
                  decoration: const InputDecoration(labelText: 'Purpose (optional)'),
                ),
                AppSpacing.vGap12,
                Row(children: [
                  Expanded(
                    child: Text(
                      'Valid until ${DateFormat('MMM d, yyyy, HH:mm').format(_validUntil)}',
                      style: AppTypography.bodyMedium,
                    ),
                  ),
                  OutlinedButton.icon(
                    key: const Key('resolve-valid-until'),
                    onPressed: _busy ? null : _pickValidUntil,
                    icon: const Icon(AppIcons.schedule),
                    label: const Text('Change'),
                  ),
                ]),
                if (zones.isNotEmpty) ...[
                  AppSpacing.vGap12,
                  Text('Allowed zones (none selected = Visitor role rules)',
                      style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                  AppSpacing.vGap8,
                  Wrap(
                    spacing: AppSpacing.sm,
                    runSpacing: AppSpacing.sm,
                    children: [
                      for (final zone in zones)
                        FilterChip(
                          key: Key('resolve-zone-${zone.id}'),
                          label: Text(zone.name),
                          selected: _allowedZoneIds.contains(zone.id),
                          onSelected: _busy
                              ? null
                              : (selected) => setState(() {
                                    if (selected) {
                                      _allowedZoneIds.add(zone.id);
                                    } else {
                                      _allowedZoneIds.remove(zone.id);
                                    }
                                  }),
                        ),
                    ],
                  ),
                ],
                AppSpacing.vGap8,
                Text(
                  alert.hasEmbedding
                      ? 'They will be recognised until the visit ends and will not alert again. '
                          'The temporary photo record is deleted after.'
                      : 'No usable face was captured, so they may alert again on the next sighting '
                          'until a usable photo is added. The visit is still recorded.',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
                ),
              ] else ...[
                DropdownButtonFormField<String>(
                  key: const Key('resolve-dismiss-reason'),
                  initialValue: _dismissReason,
                  decoration: const InputDecoration(labelText: 'Reason'),
                  items: const [
                    DropdownMenuItem(value: 'False detection', child: Text('False detection')),
                    DropdownMenuItem(
                      value: 'Enrolled employee not recognised',
                      child: Text('Enrolled employee not recognised'),
                    ),
                    DropdownMenuItem(value: 'Other', child: Text('Other')),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) => setState(() => _dismissReason = v ?? _dismissReason),
                ),
                AppSpacing.vGap12,
                TextField(
                  key: const Key('resolve-dismiss-note'),
                  controller: _dismissNote,
                  decoration: const InputDecoration(labelText: 'Note (optional)'),
                ),
              ],
              if (_error != null) ...[
                AppSpacing.vGap12,
                Text(
                  _error!,
                  key: const Key('resolve-error'),
                  style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('resolve-submit'),
          onPressed: _canSubmit ? _submit : null,
          child: Text(_busy
              ? 'Working…'
              : switch (_action) {
                  _ResolveAction.enroll => 'Enroll person',
                  _ResolveAction.visit => 'Mark as visit',
                  _ResolveAction.dismiss => 'Dismiss alert',
                }),
        ),
      ],
    );
  }
}
