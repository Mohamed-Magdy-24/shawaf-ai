import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/di/service_locator.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../models/models.dart';
import '../../../alerts/presentation/pages/alert_detail_page.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../domain/entities/person.dart';
import '../../domain/repositories/person_repository.dart';
import '../cubit/persons_cubit.dart';
import '../widgets/person_photo.dart';
import '../widgets/role_picker.dart';

/// Enrolls a new person, edits an existing record, or enrolls a person
/// straight from a violation they committed.
///
/// Enrollment is manual by design (spec: PERSON_IDENTITY_AND_REPORTS.md):
/// the operator types the site's own ID and the person's name, and adds a
/// photo — picked from the device, or, when starting from a violation,
/// the violation's own snapshot, which the server stores as the
/// enrollment photo.
class PersonFormPage extends StatefulWidget {
  final String? personId;
  final Person? existing;

  /// Set when enrolling from a violation: its snapshot becomes the photo
  /// and the violation is attributed to the new person by the same save.
  final String? sourceViolationId;
  final SurveillanceEvent? sourceEvent;

  const PersonFormPage({super.key, this.personId, this.existing})
      : sourceViolationId = null,
        sourceEvent = null;

  const PersonFormPage.enrollFromViolation({
    super.key,
    required String violationId,
    this.sourceEvent,
  })  : personId = null,
        existing = null,
        sourceViolationId = violationId;

  bool get isNew => personId == null;
  bool get isEnrollFromViolation => sourceViolationId != null;

  @override
  State<PersonFormPage> createState() => _PersonFormPageState();
}

class _PersonFormPageState extends State<PersonFormPage> {
  final TextEditingController _businessId = TextEditingController();
  final TextEditingController _fullName = TextEditingController();
  PickedPhoto? _pickedPhoto;
  Person? _person;
  String? _roleId;
  bool _loadingPerson = false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _person = widget.existing;
    if (_person != null) {
      _businessId.text = _person!.businessId;
      _fullName.text = _person!.fullName;
      _roleId = _person!.roleId;
    } else if (!widget.isNew) {
      _loadPerson();
    }
  }

  @override
  void dispose() {
    _businessId.dispose();
    _fullName.dispose();
    super.dispose();
  }

  String? get _siteId {
    final siteState = context.read<SiteCubit>().state;
    if (siteState is SiteLoaded) return siteState.selectedSite.id;
    return _person?.siteId;
  }

  Future<void> _loadPerson() async {
    final siteId = _siteId;
    if (siteId == null || !sl.isRegistered<IPersonRepository>()) return;
    setState(() => _loadingPerson = true);
    try {
      final person = await sl<IPersonRepository>().getPerson(siteId, widget.personId!);
      if (!mounted) return;
      setState(() {
        _person = person;
        _businessId.text = person.businessId;
        _fullName.text = person.fullName;
        _roleId = person.roleId;
        _loadingPerson = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadingPerson = false;
          _error = 'This person record could not be loaded. Check the connection and try again.';
        });
      }
    }
  }

  Future<void> _pickPhoto() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.image,
      allowMultiple: false,
      withData: true,
    );
    final file = picked?.files.singleOrNull;
    final bytes = file?.bytes;
    if (file == null || bytes == null) return;
    setState(() => _pickedPhoto = (name: file.name, bytes: Uint8List.fromList(bytes)));
  }

  Future<void> _save() async {
    final siteId = _siteId;
    final businessId = _businessId.text.trim();
    final fullName = _fullName.text.trim();
    String? error;
    if (siteId == null) {
      error = 'Select a site first.';
    } else if (businessId.isEmpty) {
      error = 'Enter the person\'s ID.';
    } else if (fullName.isEmpty) {
      error = 'Enter the person\'s full name.';
    }
    if (error != null) {
      setState(() => _error = error);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final cubit = context.read<PersonsCubit>();
    if (widget.isEnrollFromViolation) {
      final outcome = await cubit.enrollFromViolation(
        siteId!,
        widget.sourceViolationId!,
        businessId: businessId,
        fullName: fullName,
        roleId: _roleId,
      );
      if (!mounted) return;
      if (outcome.error != null) {
        setState(() {
          _saving = false;
          _error = outcome.error;
        });
        return;
      }
      AppToast.show(context, 'Enrolled ${outcome.person!.fullName}. The violation is now attributed to them.',
          icon: AppIcons.success);
      Navigator.of(context).pop(outcome.person);
      return;
    }
    final message = widget.isNew
        ? await cubit.createPerson(siteId!, businessId: businessId, fullName: fullName, roleId: _roleId, photo: _pickedPhoto)
        : await cubit.updatePerson(siteId!, widget.personId!,
            businessId: businessId, fullName: fullName, roleId: _roleId, photo: _pickedPhoto);
    if (!mounted) return;
    if (message != null) {
      setState(() {
        _saving = false;
        _error = message;
      });
      return;
    }
    if (_pickedPhoto != null && !widget.isNew) {
      PersonPhotoCache.forget(siteId, widget.personId!);
    }
    AppToast.show(context, widget.isNew ? 'Enrolled $fullName.' : 'Saved $fullName.', icon: AppIcons.success);
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/persons');
    }
  }

  Widget _photoSection(String? siteId) {
    if (widget.isEnrollFromViolation) {
      return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Photo', style: AppTypography.titleSmall),
        const SizedBox(height: AppSpacing.sm),
        Text(
          'The snapshot of the violation becomes the enrollment photo. The agent matches this person from it from now on.',
          style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
        ),
        const SizedBox(height: AppSpacing.sm),
        if (widget.sourceEvent != null)
          ViolationSnapshot(event: widget.sourceEvent!)
        else
          Text('The violation snapshot is stored as the photo when you save.',
              style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
      ]);
    }
    final picked = _pickedPhoto;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('Photo', style: AppTypography.titleSmall),
      const SizedBox(height: AppSpacing.sm),
      Row(children: [
        if (picked != null)
          ClipOval(
            child: Image.memory(picked.bytes,
                width: 72, height: 72, fit: BoxFit.cover, cacheWidth: 144),
          )
        else if (_person != null && siteId != null)
          PersonPhoto(
            siteId: siteId,
            personId: _person!.id,
            name: _person!.fullName,
            hasPhoto: _person!.hasPhoto,
            size: 72,
          )
        else
          const InitialsAvatarPlaceholder(),
        const SizedBox(width: AppSpacing.md),
        Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          OutlinedButton.icon(
            key: const Key('person-form-pick-photo'),
            onPressed: _saving ? null : _pickPhoto,
            icon: const Icon(AppIcons.photoCamera, size: 16),
            label: Text(picked != null || (_person?.hasPhoto ?? false) ? 'Replace photo' : 'Add photo'),
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            'One clear photo of the person. It is stored encrypted and only '
            'used to match this person\'s violations.',
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted),
          ),
        ]),
      ]),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final siteId = _siteId;
    return Scaffold(
      backgroundColor: AppColors.canvas,
      appBar: AppBar(
        title: Text(widget.isEnrollFromViolation
            ? 'Enroll new person'
            : widget.isNew
                ? 'Enroll person'
                : 'Edit person'),
        leading: IconButton(
          icon: const Icon(AppIcons.back),
          onPressed: () => context.canPop() ? context.pop() : context.go('/persons'),
        ),
      ),
      body: _loadingPerson
          ? const Center(child: CircularProgressIndicator())
          : SingleChildScrollView(
              padding: AppSpacing.p20,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: SoftCard(
                    padding: AppSpacing.p20,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      if (widget.isEnrollFromViolation) ...[
                        Text(
                          'This person is not in the registry yet. Enroll them with the ID and name the site knows them by — '
                          'the violation is attributed to them as soon as you save.',
                          style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
                        ),
                        const SizedBox(height: AppSpacing.lg),
                      ],
                      TextField(
                        key: const Key('person-form-business-id'),
                        controller: _businessId,
                        decoration: const InputDecoration(labelText: 'Person ID'),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      TextField(
                        key: const Key('person-form-full-name'),
                        controller: _fullName,
                        decoration: const InputDecoration(labelText: 'Full name'),
                      ),
                      const SizedBox(height: AppSpacing.lg),
                      if (siteId != null)
                        RolePicker(
                          siteId: siteId,
                          roleId: _roleId,
                          enabled: !_saving,
                          onChanged: (id) => setState(() => _roleId = id),
                        ),
                      const SizedBox(height: AppSpacing.lg),
                      _photoSection(siteId),
                      if (_error != null) ...[
                        const SizedBox(height: AppSpacing.lg),
                        Row(children: [
                          Icon(AppIcons.info, color: AppColors.crimson),
                          const SizedBox(width: AppSpacing.sm),
                          Expanded(
                            child: Text(_error!,
                                key: const Key('person-form-error'),
                                style: AppTypography.bodyMedium.copyWith(color: AppColors.crimson)),
                          ),
                        ]),
                      ],
                      const SizedBox(height: AppSpacing.xl),
                      Row(children: [
                        FilledButton.icon(
                          key: const Key('person-form-save'),
                          onPressed: _saving ? null : _save,
                          icon: const Icon(AppIcons.save),
                          label: Text(_saving
                              ? 'Saving…'
                              : widget.isEnrollFromViolation
                                  ? 'Enroll and attribute'
                                  : 'Save'),
                        ),
                        const SizedBox(width: AppSpacing.sm),
                        OutlinedButton(
                          onPressed: () => context.canPop() ? context.pop() : context.go('/persons'),
                          child: const Text('Cancel'),
                        ),
                      ]),
                    ]),
                  ),
                ),
              ),
            ),
    );
  }
}

/// The initials disc shown before any photo exists, in the same shape as
/// a loaded [PersonPhoto] so the form does not jump when one is picked.
class InitialsAvatarPlaceholder extends StatelessWidget {
  const InitialsAvatarPlaceholder({super.key});

  @override
  Widget build(BuildContext context) => Container(
        width: 72,
        height: 72,
        alignment: Alignment.center,
        decoration: BoxDecoration(
          color: AppColors.pillInactiveBg,
          shape: BoxShape.circle,
          border: Border.all(color: AppColors.panel, width: 2),
        ),
        child: Icon(AppIcons.person, size: 32, color: AppColors.textSecondary),
      );
}
