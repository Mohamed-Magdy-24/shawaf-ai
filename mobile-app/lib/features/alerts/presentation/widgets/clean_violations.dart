import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/errors/error_message.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../models/models.dart';
import '../../domain/repositories/alert_repository.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../cubit/alert_inbox_cubit.dart';

/// Deleting evidence is for the IT admin only (the server enforces it as well).
bool isAdminUser(BuildContext context) {
  final a = context.read<AuthCubit>().state;
  return a is AuthAuthenticated && a.role == 'admin';
}

String _siteOf(BuildContext context) {
  final s = context.read<SiteCubit>().state;
  return s is SiteLoaded ? s.selectedSite.id : '';
}

String _message(Object e) => errorMessage(e);

/// Asks, then deletes one violation with its snapshot and clip. Returns true when it is gone.
Future<bool> confirmAndDeleteViolation(BuildContext context, SurveillanceEvent e, {IAlertRepository? repository}) async {
  final site = _siteOf(context);
  if (site.isEmpty) return false;
  final inbox = context.read<AlertInboxCubit>();
  final ok = await showAppDialog<bool>(
    context: context,
    builder: (ctx) => AlertDialog(
      backgroundColor: AppColors.panel,
      shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
      title: Text('Delete this violation?', style: AppTypography.titleLarge),
      content: SizedBox(
        width: 380,
        child: Text(
          'The violation, its snapshot and its video clip are deleted from the server for good. '
          'The audit trail keeps a record that you deleted it.',
          style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
        FilledButton(key: const Key('confirm-delete-violation'), onPressed: () => Navigator.pop(ctx, true), child: const Text('Delete')),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  try {
    await (repository ?? sl<IAlertRepository>()).deleteViolation(site, e.id);
  } catch (err) {
    if (context.mounted) AppToast.show(context, _message(err), icon: AppIcons.info);
    return false;
  }
  inbox.removeLocally([e.id]);
  if (context.mounted) AppToast.show(context, 'Violation deleted', icon: AppIcons.success);
  return true;
}

/// "Clean" button: delete all violations, or only the older ones, after a confirm step.
class CleanViolationsButton extends StatelessWidget {
  const CleanViolationsButton({super.key});
  @override
  Widget build(BuildContext context) {
    if (!isAdminUser(context)) return const SizedBox.shrink();
    return OutlinedButton.icon(
      key: const Key('clean-violations'),
      onPressed: () => showCleanViolationsDialog(context),
      icon: const Icon(AppIcons.clean, size: 16),
      label: const Text('Clean'),
    );
  }
}

Future<void> showCleanViolationsDialog(BuildContext context, {IAlertRepository? repository}) async {
  final site = _siteOf(context);
  if (site.isEmpty) return;
  final inbox = context.read<AlertInboxCubit>();
  int? days = 7;
  final choice = await showAppDialog<int?>(
    context: context,
    builder: (ctx) => StatefulBuilder(builder: (ctx, set) {
      return AlertDialog(
        backgroundColor: AppColors.panel,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.cardAll),
        title: Text('Clean violations', style: AppTypography.titleLarge),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              'Deletes the violations of this site together with their snapshots, video clips and timeline events, from the server disk. '
              'This cannot be undone. Accounts, cameras, employees and the audit trail are not touched, and the audit trail records this clean.',
              style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, children: [
              ChoiceChip(key: const Key('clean-older'), label: const Text('Older than 7 days'), selected: days == 7, onSelected: (_) => set(() => days = 7)),
              ChoiceChip(key: const Key('clean-all'), label: const Text('Everything'), selected: days == null, onSelected: (_) => set(() => days = null)),
            ]),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, -1), child: const Text('Cancel')),
          FilledButton(key: const Key('confirm-clean'), onPressed: () => Navigator.pop(ctx, days ?? 0), child: const Text('Delete')),
        ],
      );
    }),
  );
  if (choice == null || choice < 0 || !context.mounted) return;
  try {
    final r = await (repository ?? sl<IAlertRepository>()).cleanViolations(site, olderThanDays: choice == 0 ? null : choice);
    await inbox.loadAlerts(site);
    if (context.mounted) {
      final n = (r['violations'] as num?)?.toInt() ?? 0;
      final f = (r['files_removed'] as num?)?.toInt() ?? 0;
      AppToast.show(context, n == 0 ? 'Nothing to delete' : 'Deleted $n violation${n == 1 ? '' : 's'} and $f file${f == 1 ? '' : 's'}', icon: AppIcons.success);
    }
  } catch (err) {
    if (context.mounted) AppToast.show(context, _message(err), icon: AppIcons.info);
  }
}
