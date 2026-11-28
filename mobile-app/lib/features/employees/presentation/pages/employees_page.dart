import 'package:material_ui/material_ui.dart';
import '../../../../core/errors/exceptions.dart';
import '../../../../core/ui/app_dialog.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/count_up.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../../core/widgets/error_state_view.dart';
import '../../../../core/widgets/shimmer_skeleton.dart';
import '../../../../models/models.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../sites/presentation/widgets/site_error_view.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../cubit/employee_cubit.dart';
import '../widgets/employee_drawer.dart';
import '../widgets/employee_photo.dart';
import '../../domain/import_rows.dart';

/// Team: enrolled employees as soft cards with department filter pills and search.
/// "Last seen" comes from stored presence records only. A card opens the employee record in the side drawer.
class EmployeesPage extends StatefulWidget {
  const EmployeesPage({super.key});
  @override
  State<EmployeesPage> createState() => _EmployeesPageState();
}

class _EmployeesPageState extends State<EmployeesPage> {
  String? _dept;
  String _q = '';

  void _enroll(BuildContext context, String siteId) {
    final id = TextEditingController(), name = TextEditingController(), dept = TextEditingController();
    showAppDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
        final ok = id.text.trim().isNotEmpty && name.text.trim().isNotEmpty && dept.text.trim().isNotEmpty;
        return AlertDialog(
          backgroundColor: AppColors.panel,
          shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
          title: Text('Enroll employee', style: AppTypography.titleLarge),
          content: SizedBox(
            width: 420,
            child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Add photos to the record after saving. They are encrypted on the server and only administrators can see them.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
              const SizedBox(height: 14),
              TextField(key: const Key('enroll-id'), controller: id, onChanged: (_) => set(() {}), decoration: const InputDecoration(labelText: 'Employee ID')),
              const SizedBox(height: 10),
              TextField(key: const Key('enroll-name'), controller: name, onChanged: (_) => set(() {}), decoration: const InputDecoration(labelText: 'Full name')),
              const SizedBox(height: 10),
              TextField(key: const Key('enroll-dept'), controller: dept, onChanged: (_) => set(() {}), decoration: const InputDecoration(labelText: 'Department')),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(
              key: const Key('enroll-save'),
              onPressed: !ok
                  ? null
                  : () async {
                      try {
                        final created = await context.read<EmployeeCubit>().enrollEmployee(siteId, {'employee_id': id.text.trim(), 'full_name': name.text.trim(), 'department': dept.text.trim()});
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (context.mounted) {
                          final auth = context.read<AuthCubit>().state;
                          final admin = auth is AuthAuthenticated && auth.role == 'admin';
                          showEmployeeDrawer(context, employee: created, isAdmin: admin, onChanged: () => context.read<EmployeeCubit>().load(siteId));
                        }
                      } on ServerException catch (e) {
                        if (ctx.mounted) {
                          AppToast.show(ctx, e.statusCode == 409 ? 'That employee ID is already in use at this site. Edit the existing employee instead.' : 'Enrollment failed. Check the fields and connection.', icon: Icons.error_outline);
                        }
                      } catch (_) {
                        if (ctx.mounted) AppToast.show(ctx, 'Enrollment failed. Check the fields and connection.', icon: Icons.error_outline);
                      }
                    },
              child: const Text('Enroll'),
            ),
          ],
        );
      }),
    );
  }

  void _import(BuildContext context, String siteId, {String? department, List<String> known = const []}) {
    final csv = TextEditingController();
    showAppDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(builder: (ctx, set) => AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
        title: Text('Import employees (CSV)', style: AppTypography.titleLarge),
        content: SizedBox(
          width: 480,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(department == null ? 'Paste rows from Excel or CSV as employee_id, full_name, department. A header row is optional. Rows with several departments are sorted into them.' : 'Paste rows from Excel or CSV as employee_id, full_name. Rows without a department are added to $department.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            const SizedBox(height: 12),
            TextField(key: const Key('import-csv'), controller: csv, maxLines: 6, onChanged: (_) => set(() {}), style: AppTypography.tabularMonoSmall),
            Builder(builder: (_) {
              final plan = parseImportRows(csv.text, defaultDepartment: department, known: known);
              if (plan.rows.isEmpty && plan.skipped == 0) return const SizedBox.shrink();
              final fresh = plan.newDepartments(known);
              return Padding(
                key: const Key('import-preview'),
                padding: const EdgeInsets.only(top: 12),
                child: Text(
                  '${plan.rows.length} row${plan.rows.length == 1 ? '' : 's'} ready: ${plan.perDepartment.entries.map((e) => '${e.key} ${e.value}').join(', ')}.'
                  '${fresh.isEmpty ? '' : ' New department${fresh.length == 1 ? '' : 's'} to add: ${fresh.join(', ')}.'}'
                  '${plan.skipped == 0 ? '' : ' ${plan.skipped} line${plan.skipped == 1 ? '' : 's'} skipped (id or name missing).'}',
                  style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                ),
              );
            }),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            key: const Key('import-save'),
            onPressed: parseImportRows(csv.text, defaultDepartment: department, known: known).rows.isEmpty
                ? null
                : () async {
                    try {
                      final n = await context.read<EmployeeCubit>().bulkImport(siteId, parseImportRows(csv.text, defaultDepartment: department, known: known).toCsv());
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) AppToast.show(context, 'Imported $n records. Existing IDs and invalid rows were skipped.');
                    } catch (_) {
                      if (ctx.mounted) AppToast.show(ctx, 'Import failed. Check the CSV columns and connection.', icon: Icons.error_outline);
                    }
                  },
            child: const Text('Import'),
          ),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context) {
    final siteState = context.watch<SiteCubit>().state;
    if (siteState is SiteInitial) {
      context.read<SiteCubit>().loadSites();
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (siteState is SiteError) return SiteErrorView(state: siteState);
    if (siteState is! SiteLoaded) return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    final site = siteState.selectedSite;
    final emp = context.watch<EmployeeCubit>().state;
    if (emp is EmployeeInitial) context.read<EmployeeCubit>().load(site.id);

    return LayoutBuilder(builder: (context, box) {
      final pad = box.maxWidth >= AppBreakpoints.compact ? 24.0 : 14.0;
      final cols = box.maxWidth >= AppBreakpoints.wide ? 4 : box.maxWidth >= AppBreakpoints.medium ? 3 : box.maxWidth >= AppBreakpoints.compact ? 2 : 1;
      final list = emp is EmployeeLoaded ? emp.employees : <Employee>[];
      final presence = {for (final p in (emp is EmployeeLoaded ? emp.presence : <EmployeePresence>[])) p.employeeId: p};
      final depts = {for (final e in list) e.department}.toList()..sort();
      final q = _q.trim().toLowerCase();
      final shown = list.where((e) => (_dept == null || e.department == _dept) && (q.isEmpty || e.fullName.toLowerCase().contains(q) || e.employeeId.toLowerCase().contains(q))).toList();
      return ListView(padding: EdgeInsets.fromLTRB(pad, 8, pad, 100), children: [
        Reveal(
          child: Wrap(crossAxisAlignment: WrapCrossAlignment.end, runSpacing: 12, spacing: 12, children: [
            SizedBox(
              width: box.maxWidth - 2 * pad - 330 > 260 ? box.maxWidth - 2 * pad - 330 : box.maxWidth - 2 * pad,
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Team', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
                const SizedBox(height: 4),
                Row(children: [
                  CountUp(value: list.length, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                  Text(' enrolled at ${site.code}, ${presence.length} seen on camera', style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
                ]),
              ]),
            ),
            Row(mainAxisSize: MainAxisSize.min, children: [
              OutlinedButton.icon(key: const Key('import-employees'), onPressed: () => _import(context, site.id, department: _dept, known: depts), icon: const Icon(Icons.upload_file_outlined, size: 18), label: Text(_dept == null ? 'Import from Excel / CSV' : 'Import into $_dept')),
              const SizedBox(width: 8),
              FilledButton.icon(key: const Key('enroll-employee'), onPressed: () => _enroll(context, site.id), icon: const Icon(Icons.person_add_alt_1, size: 18), label: const Text('Enroll')),
            ]),
          ]),
        ),
        const SizedBox(height: 16),
        Reveal(
          index: 1,
          child: Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            SizedBox(
              width: 240,
              height: 40,
              child: TextField(
                key: const Key('team-search'),
                onChanged: (v) => setState(() => _q = v),
                decoration: InputDecoration(hintText: 'Search name or ID', prefixIcon: const Icon(Icons.search_rounded, size: 18), isDense: true, border: OutlineInputBorder(borderRadius: AppRadius.pillAll, borderSide: BorderSide(color: AppColors.borderline))),
              ),
            ),
            FilterPill(label: 'All', count: list.length, active: _dept == null, onTap: () => setState(() => _dept = null)),
            for (final d in depts) FilterPill(label: d, count: list.where((e) => e.department == d).length, active: _dept == d, onTap: () => setState(() => _dept = d)),
          ]),
        ),
        const SizedBox(height: 18),
        if (emp is EmployeeInitial || (emp is EmployeeLoading && list.isEmpty))
          const ShimmerSkeletonCard()
        else if (emp is EmployeeError)
          ErrorStateView(errorMessage: emp.message, onRetry: () => context.read<EmployeeCubit>().load(site.id))
        else if (list.isEmpty)
          SoftCard(padding: const EdgeInsets.all(40), child: Center(child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.people_outline, size: 38, color: AppColors.textDisabled),
            const SizedBox(height: 12),
            Text('Nobody enrolled at ${site.code} yet', style: AppTypography.titleMedium),
            const SizedBox(height: 14),
            FilledButton(onPressed: () => _enroll(context, site.id), child: const Text('Enroll employee')),
          ])))
        else if (shown.isEmpty)
          Padding(padding: const EdgeInsets.all(40), child: Center(child: Text('No one matches.', style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))))
        else
          Wrap(spacing: 16, runSpacing: 16, children: [
            for (var i = 0; i < shown.length; i++)
              SizedBox(
                width: (box.maxWidth - 2 * pad - 16 * (cols - 1)) / cols,
                child: Reveal(index: i + 2, child: _Person(emp: shown[i], presence: presence[shown[i].employeeId], onChanged: () => context.read<EmployeeCubit>().load(site.id))),
              ),
          ]),
      ]);
    });
  }
}

class _Person extends StatelessWidget {
  final Employee emp;
  final EmployeePresence? presence;
  final VoidCallback onChanged;
  const _Person({required this.emp, required this.presence, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final p = presence;
    return SoftCard(
      key: Key('person-${emp.employeeId}'),
      onTap: () {
        final auth = context.read<AuthCubit>().state;
        showEmployeeDrawer(context, employee: emp, isAdmin: auth is AuthAuthenticated && auth.role == 'admin', onChanged: onChanged);
      },
      padding: const EdgeInsets.all(18),
      child: Row(children: [
        EmployeePhoto(siteId: emp.siteId, employeeId: emp.employeeId, name: emp.fullName, photoId: emp.primaryPhotoId, size: 46),
        const SizedBox(width: 14),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(emp.fullName, maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.titleMedium),
            const SizedBox(height: 2),
            Text('${emp.department} · ${emp.employeeId}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            const SizedBox(height: 8),
            Row(children: [
              Container(width: 7, height: 7, decoration: BoxDecoration(shape: BoxShape.circle, color: p != null ? AppColors.emerald : AppColors.textDisabled)),
              const SizedBox(width: 6),
              Expanded(child: Text(p == null ? 'Not seen yet' : 'Seen ${DateFormat('d MMM, HH:mm').format(p.lastSeenAt.toLocal())}', maxLines: 1, overflow: TextOverflow.ellipsis, style: AppTypography.labelSmall.copyWith(color: AppColors.textSecondary))),
            ]),
          ]),
        ),
        Icon(Icons.chevron_right_rounded, color: AppColors.textMuted),
      ]),
    );
  }
}
