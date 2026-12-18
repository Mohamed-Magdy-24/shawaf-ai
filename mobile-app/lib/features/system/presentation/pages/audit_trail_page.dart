import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/segmented.dart' show FilterPill;
import '../../../../core/ui/soft_card.dart';
import '../../domain/audit_entry.dart';
import '../cubit/audit_cubit.dart';

/// Read-only view of the append-only audit trail. Only the IT admin can load it; nothing here edits or deletes a record.
class AuditTrailPage extends StatefulWidget {
  const AuditTrailPage({super.key});
  @override
  State<AuditTrailPage> createState() => _AuditTrailPageState();
}

class _AuditTrailPageState extends State<AuditTrailPage> {
  (String, String?) _filter = auditFilters.first;

  @override
  void initState() {
    super.initState();
    context.read<AuditCubit>().load(action: _filter.$2);
  }

  @override
  Widget build(BuildContext context) {
    final stamp = DateFormat('MMM d, HH:mm:ss');
    return BlocBuilder<AuditCubit, AuditState>(builder: (context, state) {
      final snapshot = switch (state) {
        AuditLoaded(snapshot: final s) => s,
        AuditLoading(snapshot: final s) => s,
        _ => null,
      };
      // A snapshot is only ever rendered under the filter it was loaded
      // for; a different filter starts from nothing.
      final shown = snapshot != null && snapshot.action == _filter.$2 ? snapshot : null;
      final entries = shown?.entries ?? const <AuditEntry>[];
      final nextBeforeId = shown?.nextBeforeId ?? 0;
      final loading = state is AuditInitial || state is AuditLoading;
      final error = state is AuditError;
      return ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
        children: [
          Row(children: [
            Expanded(child: Text('Audit trail', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize))),
            IconButton(
                key: const Key('audit-refresh'),
                tooltip: 'Refresh',
                onPressed: loading ? null : () => context.read<AuditCubit>().load(action: _filter.$2, force: true),
                icon: const Icon(AppIcons.refresh)),
          ]),
          const SizedBox(height: 6),
          Text('Every sign-in and every change recorded by the server. Records are append-only: they cannot be edited or deleted.',
              style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final f in auditFilters)
              FilterPill(
                label: f.$1,
                active: f == _filter,
                onTap: () {
                  setState(() => _filter = f);
                  context.read<AuditCubit>().load(action: f.$2, force: true);
                },
              ),
          ]),
          const SizedBox(height: 16),
          if (error)
            SoftCard(
                padding: const EdgeInsets.all(20),
                child: Text('The audit trail could not be loaded. Only the IT admin can read it. Check the connection and try again.',
                    key: const Key('audit-error'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
          else if (!loading && entries.isEmpty)
            SoftCard(padding: const EdgeInsets.all(20), child: Text('No records for this filter yet.', key: const Key('audit-empty'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
          else
            SoftCard(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(children: [
                for (final e in entries) ...[
                  Padding(
                    key: Key('audit-row-${e.id}'),
                    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      SizedBox(width: 130, child: Text(stamp.format(e.at), style: AppTypography.tabularMonoSmall.copyWith(color: AppColors.textMuted))),
                      SizedBox(width: 210, child: Text(e.label, style: AppTypography.titleSmall)),
                      Expanded(
                        child: SelectableText(
                          [if (e.actorLabel.isNotEmpty) e.actorLabel, if (e.summary.isNotEmpty) e.summary].join('  ·  '),
                          style: AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
                        ),
                      ),
                    ]),
                  ),
                  if (e != entries.last) Divider(height: 1, color: AppColors.border),
                ],
              ]),
            ),
          if (loading) const Padding(padding: EdgeInsets.all(20), child: LinearProgressIndicator()),
          if (!loading && !error && nextBeforeId > 0)
            Padding(
              padding: const EdgeInsets.only(top: 16),
              child: Align(alignment: Alignment.centerLeft, child: OutlinedButton(key: const Key('audit-older'), onPressed: () => context.read<AuditCubit>().loadOlder(force: true), child: const Text('Show older'))),
            ),
        ],
      );
    });
  }
}
