import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../models/models.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person.dart';
import '../../domain/repositories/person_repository.dart';
import '../cubit/persons_cubit.dart';
import '../pages/person_form_page.dart';
import 'person_photo.dart';

/// The identity block on a violation: who the violation is attributed
/// to, or — while the person is unknown — the two ways to give them an
/// identity: assign an enrolled person, or enroll a new person from this
/// very violation (its snapshot becomes their photo).
///
/// An unattributed violation says "Unknown person", plainly. An identity
/// is never guessed to fill the space.
class ViolationIdentityActions extends StatelessWidget {
  final SurveillanceEvent event;

  /// Called after a successful assign/enroll, so the host page can close
  /// and let the refreshed violation speak for itself.
  final VoidCallback? onAttributed;

  const ViolationIdentityActions({super.key, required this.event, this.onAttributed});

  String get _personId {
    // Stored violations carry the registry id as `person_id` (the alert
    // repository also maps it to `employee_id`); live events carry
    // `employee_id`. Both name the same registry person.
    final raw = event.metadata['person_id'];
    if (raw is String && raw.isNotEmpty) return raw;
    final legacy = event.employeeId;
    if (legacy != null && legacy.isNotEmpty && legacy != 'unidentified') {
      return legacy;
    }
    return '';
  }

  String _siteId(BuildContext context) {
    final siteState = context.read<SiteCubit>().state;
    return siteState is SiteLoaded ? siteState.selectedSite.id : event.siteId;
  }

  Person? _knownPerson(BuildContext context) {
    if (_personId.isEmpty) return null;
    final state = context.read<PersonsCubit>().state;
    final persons = switch (state) {
      PersonsLoaded(:final persons) => persons,
      PersonsLoading(:final persons) => persons,
      _ => const <Person>[],
    };
    for (final p in persons) {
      if (p.id == _personId) return p;
    }
    return null;
  }

  Future<void> _enroll(BuildContext context, String siteId) async {
    final person = await Navigator.of(context).push<Person>(
      MaterialPageRoute(
        builder: (_) => PersonFormPage.enrollFromViolation(
          violationId: event.id,
          sourceEvent: event,
        ),
      ),
    );
    if (person != null && context.mounted) onAttributed?.call();
  }

  @override
  Widget build(BuildContext context) {
    final siteId = _siteId(context);
    if (_personId.isNotEmpty) {
      final known = _knownPerson(context);
      final name = known?.fullName ?? event.personName ?? 'Enrolled person';
      return Row(children: [
        Icon(AppIcons.idBadge, size: 16, color: AppColors.textMuted),
        const SizedBox(width: AppSpacing.sm),
        Expanded(
          child: Text(
            'Identified: $name (ID ${known?.businessId ?? _personId})',
            style: AppTypography.bodyMedium,
          ),
        ),
        OutlinedButton(
          key: const Key('violation-open-person'),
          onPressed: () => context.push('/persons/$_personId', extra: known),
          child: const Text('Open record'),
        ),
      ]);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Icon(AppIcons.person, size: 16, color: AppColors.textMuted),
        const SizedBox(width: AppSpacing.sm),
        Text('Unknown person', style: AppTypography.bodyMedium),
      ]),
      const SizedBox(height: AppSpacing.xs),
      Text(
        'This violation is not attributed to anyone in the registry yet.',
        style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
      ),
      const SizedBox(height: AppSpacing.md),
      Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
        OutlinedButton.icon(
          key: const Key('violation-assign-person'),
          onPressed: () async {
            final done = await showAssignPersonSheet(
              context,
              siteId: siteId,
              violationId: event.id,
              sourceEvent: event,
            );
            if (done == true && context.mounted) onAttributed?.call();
          },
          icon: const Icon(AppIcons.idBadge, size: 16),
          label: const Text('Assign person'),
        ),
        OutlinedButton.icon(
          key: const Key('violation-enroll-person'),
          onPressed: () => _enroll(context, siteId),
          icon: const Icon(AppIcons.addPerson, size: 16),
          label: const Text('Enroll new person'),
        ),
      ]),
    ]);
  }
}

/// Picks the enrolled person a violation belongs to. Returns true when
/// the violation was attributed (by assignment or by a fresh enrollment
/// from this violation).
Future<bool?> showAssignPersonSheet(
  BuildContext context, {
  required String siteId,
  required String violationId,
  SurveillanceEvent? sourceEvent,
}) {
  return showAppDialog<bool>(
    context: context,
    builder: (ctx) => _AssignPersonDialog(
      siteId: siteId,
      violationId: violationId,
      sourceEvent: sourceEvent,
    ),
  );
}

class _AssignPersonDialog extends StatefulWidget {
  final String siteId;
  final String violationId;
  final SurveillanceEvent? sourceEvent;

  const _AssignPersonDialog({
    required this.siteId,
    required this.violationId,
    this.sourceEvent,
  });

  @override
  State<_AssignPersonDialog> createState() => _AssignPersonDialogState();
}

class _AssignPersonDialogState extends State<_AssignPersonDialog> {
  late final Future<List<Person>> _persons;
  bool _busy = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final state = context.read<PersonsCubit>().state;
    if (state is PersonsLoaded && state.siteId == widget.siteId) {
      _persons = Future.value(state.persons);
    } else if (sl.isRegistered<IPersonRepository>()) {
      _persons = sl<IPersonRepository>().getPersons(widget.siteId);
    } else {
      _persons = Future.value(const <Person>[]);
    }
  }

  Future<void> _assign(Person person) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    final message = await context
        .read<PersonsCubit>()
        .assignViolation(widget.siteId, widget.violationId, person.id);
    if (!mounted) return;
    if (message != null) {
      setState(() {
        _busy = false;
        _error = message;
      });
      return;
    }
    AppToast.show(context, 'Violation attributed to ${person.fullName}.', icon: AppIcons.success);
    Navigator.of(context).pop(true);
  }

  Future<void> _enrollNew() async {
    final person = await Navigator.of(context).push<Person>(
      MaterialPageRoute(
        builder: (_) => PersonFormPage.enrollFromViolation(
          violationId: widget.violationId,
          sourceEvent: widget.sourceEvent,
        ),
      ),
    );
    if (person != null && mounted) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
      title: Text('Assign person', style: AppTypography.titleLarge),
      content: SizedBox(
        width: 420,
        child: FutureBuilder<List<Person>>(
          future: _persons,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const Padding(
                padding: EdgeInsets.symmetric(vertical: 24),
                child: Center(child: CircularProgressIndicator()),
              );
            }
            if (snap.hasError) {
              return Text('The registry could not be loaded. Check the connection and try again.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary));
            }
            final persons = snap.data ?? const <Person>[];
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (persons.isEmpty)
                  Text(
                    'No one is enrolled in this site yet. Enroll this person from the violation instead.',
                    style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
                  )
                else
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 320),
                    child: ListView(
                      shrinkWrap: true,
                      children: [
                        for (final person in persons)
                          ListTile(
                            key: Key('assign-person-${person.id}'),
                            contentPadding: EdgeInsets.zero,
                            leading: PersonPhoto(
                              siteId: widget.siteId,
                              personId: person.id,
                              name: person.fullName,
                              hasPhoto: person.hasPhoto,
                              size: 40,
                            ),
                            title: Text(person.fullName, style: AppTypography.titleSmall),
                            subtitle: Text('ID ${person.businessId}',
                                style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                            onTap: _busy ? null : () => _assign(person),
                          ),
                      ],
                    ),
                  ),
                if (_error != null) ...[
                  const SizedBox(height: AppSpacing.sm),
                  Text(_error!,
                      key: const Key('assign-person-error'),
                      style: AppTypography.bodySmall.copyWith(color: AppColors.crimson)),
                ],
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          key: const Key('assign-enroll-new'),
          onPressed: _busy ? null : _enrollNew,
          child: const Text('Enroll new person'),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
      ],
    );
  }
}
