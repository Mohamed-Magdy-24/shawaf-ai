import 'package:go_router/go_router.dart';
import '../../../../core/ui/app_dialog.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:intl/intl.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/media_api.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/side_drawer.dart';
import '../../../../models/models.dart';
import '../../domain/entities/employee_profile.dart';
import '../../domain/repositories/employee_repository.dart';
import 'edit_employee_dialog.dart';
import 'employee_photo.dart';

/// Opens an employee's full record in the side drawer. The header is drawn at once from the
/// directory row; photos, violations and the audit trail arrive with the profile request.
Future<void> showEmployeeDrawer(BuildContext context, {required Employee employee, required bool isAdmin, VoidCallback? onChanged}) {
  final title = ValueNotifier<String>(employee.fullName);
  final subtitle = ValueNotifier<String>('${employee.department} · ${employee.employeeId}');
  return showSideDrawer<void>(
    context,
    title: employee.fullName,
    subtitle: subtitle.value,
    titleListenable: title,
    subtitleListenable: subtitle,
    width: 480,
    builder: (_) => EmployeeDrawerBody(
      employee: employee,
      isAdmin: isAdmin,
      onChanged: onChanged,
      onRenamed: (name, dept) {
        title.value = name;
        subtitle.value = '$dept · ${employee.employeeId}';
      },
    ),
  );
}

class EmployeeDrawerBody extends StatefulWidget {
  final Employee employee;
  final bool isAdmin;
  final VoidCallback? onChanged;
  final void Function(String fullName, String department)? onRenamed;
  const EmployeeDrawerBody({super.key, required this.employee, required this.isAdmin, this.onChanged, this.onRenamed});
  @override
  State<EmployeeDrawerBody> createState() => _EmployeeDrawerBodyState();
}

class _EmployeeDrawerBodyState extends State<EmployeeDrawerBody> {
  late Future<EmployeeProfile> _profile = _load();
  List<PhotoVerdict> _lastUpload = const [];
  bool _busy = false;

  IEmployeeProfileRepository get _repo => sl<IEmployeeProfileRepository>();
  String get _site => widget.employee.siteId;
  String get _id => widget.employee.employeeId;

  Future<EmployeeProfile> _load() => _repo.getProfile(_site, _id);
  void _reload() => setState(() => _profile = _load());

  Future<void> _add() async {
    final picked = await FilePicker.platform.pickFiles(allowMultiple: true, type: FileType.image, withData: true);
    if (picked == null || picked.files.isEmpty) return;
    setState(() => _busy = true);
    try {
      final files = [for (final f in picked.files) if (f.bytes != null) UploadFile(f.name, f.bytes!)];
      final verdicts = await _repo.addPhotos(_site, _id, files);
      if (!mounted) return;
      _lastUpload = verdicts;
      widget.onChanged?.call();
      _reload();
    } catch (_) {
      if (mounted) AppToast.show(context, 'The photos could not be uploaded. Check your connection and try again.', icon: Icons.error_outline);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _removePhoto(PhotoMeta p) async {
    final ok = await _confirm('Delete this photo?', 'It is erased from the server and can no longer be used to recognise this person.');
    if (ok != true) return;
    try {
      await _repo.deletePhoto(_site, _id, p.id);
      EmployeePhotoCache.forget(_site, _id, p.id);
      widget.onChanged?.call();
      if (mounted) _reload();
    } catch (_) {
      if (mounted) AppToast.show(context, 'The photo could not be deleted.', icon: Icons.error_outline);
    }
  }

  Future<void> _edit(Employee e) async {
    final r = await showAppDialog<EmployeeEdit>(
      context: context,
      builder: (_) => EditEmployeeDialog(employeeId: e.employeeId, fullName: e.fullName, department: e.department),
    );
    if (r == null) return;
    try {
      await _repo.updateEmployee(_site, _id, fullName: r.fullName, department: r.department);
      widget.onChanged?.call();
      if (!mounted) return;
      widget.onRenamed?.call(r.fullName, r.department);
      _reload();
      AppToast.show(context, 'Saved.', icon: Icons.check_circle_outline);
    } catch (_) {
      if (mounted) AppToast.show(context, 'The changes could not be saved. Check your connection and try again.', icon: Icons.error_outline);
    }
  }

  Future<void> _removeEmployee() async {
    final ok = await _confirm('Delete ${widget.employee.fullName}?', 'Removes the employee and every photo. Past violations stay on record under the employee ID.');
    if (ok != true) return;
    try {
      await _repo.deleteEmployee(_site, _id);
      widget.onChanged?.call();
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) AppToast.show(context, 'The employee could not be deleted.', icon: Icons.error_outline);
    }
  }

  Future<bool?> _confirm(String title, String body) => showAppDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: AppColors.panel,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          title: Text(title, style: AppTypography.titleLarge),
          content: Text(body, style: AppTypography.bodyMedium),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(key: const Key('confirm-delete'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<EmployeeProfile>(
      future: _profile,
      builder: (context, snap) {
        final p = snap.data;
        final loading = snap.connectionState != ConnectionState.done;
        return ListView(padding: const EdgeInsets.fromLTRB(24, 8, 24, 32), children: [
          _Header(employee: p?.employee ?? widget.employee, photoId: p?.photos.isNotEmpty == true ? p!.photos.first.id : widget.employee.primaryPhotoId),
          if (widget.isAdmin && p != null) ...[
            const SizedBox(height: 12),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const Key('edit-employee'),
                onPressed: () => _edit(p.employee),
                icon: const Icon(Icons.edit_outlined, size: 18),
                label: const Text('Edit name and department'),
              ),
            ),
          ],
          const SizedBox(height: 22),
          if (snap.hasError)
            _Note(icon: Icons.cloud_off_outlined, text: 'The record could not be loaded.', action: TextButton(onPressed: _reload, child: const Text('Retry')))
          else ...[
            if (widget.isAdmin) ...[
              _SectionTitle('Photos', trailing: p == null ? null : '${p.photos.length}/8'),
              const SizedBox(height: 10),
              _Photos(profile: p, loading: loading, employee: widget.employee, onRemove: _removePhoto),
              const SizedBox(height: 10),
              Row(children: [
                OutlinedButton.icon(
                  key: const Key('add-photos'),
                  onPressed: _busy || loading || (p?.photos.length ?? 0) >= 8 ? null : _add,
                  icon: _busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Icon(Icons.add_a_photo_outlined, size: 18),
                  label: Text(_busy ? 'Checking photos' : 'Add photos'),
                ),
                const SizedBox(width: 10),
                Expanded(child: Text('Clear, front-facing, at least 160 px. JPEG or PNG, 5 MB each.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))),
              ]),
              if (_lastUpload.isNotEmpty) _UploadFeedback(verdicts: _lastUpload),
              const SizedBox(height: 26),
            ],
            _SectionTitle('Violations', trailing: p == null ? null : '${p.violations.length}'),
            const SizedBox(height: 10),
            if (loading)
              const Padding(padding: EdgeInsets.all(20), child: Center(child: CircularProgressIndicator(strokeWidth: 2)))
            else if (p!.violations.isEmpty)
              const _Note(icon: Icons.verified_outlined, text: 'No violations recorded for this person.')
            else
              for (final v in p.violations) _ViolationRow(v: v, siteId: _site),
            if (widget.isAdmin && p != null && p.audit.isNotEmpty) ...[
              const SizedBox(height: 26),
              const _SectionTitle('Access log'),
              const SizedBox(height: 8),
              for (final a in p.audit.take(8)) _AuditRow(a: a),
            ],
            if (widget.isAdmin) ...[
              const SizedBox(height: 28),
              OutlinedButton.icon(
                key: const Key('delete-employee'),
                onPressed: _removeEmployee,
                icon: Icon(Icons.delete_outline, size: 18, color: AppColors.crimson),
                label: Text('Delete employee', style: TextStyle(color: AppColors.crimson)),
              ),
            ],
          ],
        ]);
      },
    );
  }
}

class _Header extends StatelessWidget {
  final Employee employee;
  final String? photoId;
  const _Header({required this.employee, required this.photoId});
  @override
  Widget build(BuildContext context) {
    Widget row(String k, String v) => Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Row(children: [
            SizedBox(width: 92, child: Text(k, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))),
            Expanded(child: Text(v, style: AppTypography.bodyMedium)),
          ]),
        );
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      EmployeePhoto(siteId: employee.siteId, employeeId: employee.employeeId, name: employee.fullName, photoId: photoId, size: 84),
      const SizedBox(width: 18),
      Expanded(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          row('Name', employee.fullName),
          row('Employee ID', employee.employeeId),
          row('Department', employee.department),
          row('Source', employee.sourceType.replaceAll('_', ' ').toLowerCase()),
          row('Status', employee.isActive ? 'Active' : 'Inactive'),
        ]),
      ),
    ]);
  }
}

class _SectionTitle extends StatelessWidget {
  final String text;
  final String? trailing;
  const _SectionTitle(this.text, {this.trailing});
  @override
  Widget build(BuildContext context) => Row(children: [
        Text(text, style: AppTypography.titleMedium),
        if (trailing != null) ...[const SizedBox(width: 8), Text(trailing!, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted))],
      ]);
}

class _Note extends StatelessWidget {
  final IconData icon;
  final String text;
  final Widget? action;
  const _Note({required this.icon, required this.text, this.action});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(color: AppColors.elevated, borderRadius: BorderRadius.circular(AppRadius.card), border: Border.all(color: AppColors.borderline)),
        child: Row(children: [
          Icon(icon, size: 20, color: AppColors.textMuted),
          const SizedBox(width: 12),
          Expanded(child: Text(text, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))),
          if (action != null) action!,
        ]),
      );
}

class _Photos extends StatelessWidget {
  final EmployeeProfile? profile;
  final bool loading;
  final Employee employee;
  final void Function(PhotoMeta) onRemove;
  const _Photos({required this.profile, required this.loading, required this.employee, required this.onRemove});
  @override
  Widget build(BuildContext context) {
    if (loading) return const SizedBox(height: 96, child: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    final photos = profile!.photos;
    if (photos.isEmpty) {
      return const _Note(icon: Icons.face_retouching_off_outlined, text: 'No photos enrolled. Without a photo this person is shown as "person" when seen on camera.');
    }
    return Wrap(spacing: 10, runSpacing: 10, children: [
      for (final p in photos)
        Stack(clipBehavior: Clip.none, children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 96,
              height: 96,
              child: FutureBuilder(
                future: EmployeePhotoCache.load(employee.siteId, employee.employeeId, p.id),
                builder: (_, s) => s.hasData && s.data!.isNotEmpty ? Image.memory(s.data!, fit: BoxFit.cover, cacheWidth: 192) : ColoredBox(color: AppColors.pillInactiveBg),
              ),
            ),
          ),
          Positioned(
            right: -6,
            top: -6,
            child: Material(
              color: AppColors.panel,
              shape: CircleBorder(side: BorderSide(color: AppColors.borderline)),
              child: InkWell(
                key: Key('delete-photo-${p.id}'),
                customBorder: const CircleBorder(),
                onTap: () => onRemove(p),
                child: const Padding(padding: EdgeInsets.all(5), child: Icon(Icons.close_rounded, size: 14)),
              ),
            ),
          ),
          Positioned(left: 6, bottom: 6, child: Text('${p.width}×${p.height}', style: AppTypography.labelSmall.copyWith(color: Colors.white, shadows: const [Shadow(blurRadius: 4)]))),
        ]),
    ]);
  }
}

class _UploadFeedback extends StatelessWidget {
  final List<PhotoVerdict> verdicts;
  const _UploadFeedback({required this.verdicts});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final v in verdicts)
            Padding(
              padding: const EdgeInsets.only(bottom: 4),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Icon(v.ok ? Icons.check_circle_outline : Icons.error_outline, size: 16, color: v.ok ? AppColors.emerald : AppColors.crimson),
                const SizedBox(width: 8),
                Expanded(child: Text(v.ok ? '${v.name} added' : '${v.name}: ${v.reason ?? 'refused'}', style: AppTypography.bodySmall)),
              ]),
            ),
        ]),
      );
}

class _ViolationRow extends StatelessWidget {
  final EmployeeViolation v;
  final String siteId;
  const _ViolationRow({required this.v, required this.siteId});
  @override
  Widget build(BuildContext context) {
    final label = v.type.replaceAll('_', ' ').toLowerCase();
    final inc = v.incidentId;
    final row = Container(
      key: Key('violation-${v.id}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(color: AppColors.elevated, borderRadius: BorderRadius.circular(AppRadius.card), border: Border.all(color: AppColors.borderline)),
      child: Row(children: [
        Icon(Icons.warning_amber_rounded, size: 20, color: AppColors.amber),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label[0].toUpperCase() + label.substring(1), style: AppTypography.titleSmall),
            const SizedBox(height: 2),
            Text('${v.cameraName} · ${DateFormat('d MMM yyyy, HH:mm').format(v.createdAt.toLocal())}', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
          ]),
        ),
        if (v.hasClip) Padding(padding: const EdgeInsets.only(right: 8), child: Icon(Icons.videocam_outlined, size: 18, color: AppColors.textMuted)),
        Text(v.status.toLowerCase(), style: AppTypography.labelSmall.copyWith(color: AppColors.textSecondary)),
        if (inc != null) Padding(padding: const EdgeInsets.only(left: 8), child: Icon(Icons.chevron_right, size: 18, color: AppColors.textMuted)),
      ]),
    );
    if (inc == null) return row;
    return InkWell(
      key: Key('open-incident-${v.id}'),
      borderRadius: BorderRadius.circular(AppRadius.card),
      onTap: () {
        final router = GoRouter.of(context);
        Navigator.of(context, rootNavigator: true).maybePop();
        router.push('/incident/$siteId/$inc');
      },
      child: row,
    );
  }
}

class _AuditRow extends StatelessWidget {
  final AuditEntry a;
  const _AuditRow({required this.a});
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Text('${DateFormat('d MMM, HH:mm').format(a.at.toLocal())}  ${a.action.replaceAll('_', ' ').toLowerCase()}',
            style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
      );
}
