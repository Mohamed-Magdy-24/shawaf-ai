import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/security_summary.dart';
import '../cubit/security_cubit.dart';

/// Real security counters from the server: sign-ins in the last 24 hours, account states and the lockout rule.
/// Nothing is simulated; if the server cannot answer, the page says so.
class SecurityPage extends StatelessWidget {
  const SecurityPage({super.key});

  Widget _stat(String label, Object? value, {String? note, Key? key}) => SoftCard(
        key: key,
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          width: 200,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$value', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
            const SizedBox(height: 4),
            Text(label, style: AppTypography.titleSmall),
            if (note != null) ...[
              const SizedBox(height: 4),
              Text(note, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            ],
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final state = context.watch<SecurityCubit>().state;
    if (state is SecurityInitial) {
      context.read<SecurityCubit>().load();
    }
    final loading = state is SecurityInitial || state is SecurityLoading;
    SecuritySummary? d;
    if (state is SecurityLoaded) d = state.summary;
    if (state is SecurityLoading) d = state.summary;
    final error = state is SecurityError ? state.message : null;
    final accounts = d?.accounts;
    final policy = d?.policy;
    final lastFail = d?.lastLoginFailureAt;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Row(children: [
          Expanded(child: Text('Security', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize))),
          IconButton(key: const Key('security-refresh'), tooltip: 'Refresh', onPressed: loading ? null : () => context.read<SecurityCubit>().load(), icon: const Icon(AppIcons.refresh)),
        ]),
        const SizedBox(height: 6),
        Text('Sign-in activity for the last ${d?.windowHours ?? 24} hours and the state of the accounts, read from the server.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 16),
        if (error != null)
          SoftCard(padding: const EdgeInsets.all(20), child: Text(error, key: const Key('security-error'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
        else if (d == null)
          const LinearProgressIndicator()
        else ...[
          Wrap(spacing: 16, runSpacing: 16, children: [
            _stat('Successful sign-ins', d.loginSuccess, key: const Key('sec-login-success')),
            _stat('Failed sign-ins', d.loginFailure,
                key: const Key('sec-login-failure'),
                note: lastFail == null ? 'None recorded' : 'Last: ${DateFormat('MMM d, HH:mm').format(DateTime.parse(lastFail).toLocal())}'),
            _stat('Old token reuse', d.refreshTokenReuse, key: const Key('sec-token-reuse'), note: 'A reused session token revokes that session'),
            _stat('Locked accounts', accounts?.lockedNow, key: const Key('sec-locked')),
            _stat('Active accounts', accounts?.active, key: const Key('sec-active'), note: '${accounts?.admins} admin, ${accounts?.disabled} disabled'),
            _stat('Audit write failures', d.auditWriteFailures, key: const Key('sec-audit-failures'), note: 'Since the server started'),
          ]),
          const SizedBox(height: 16),
          SoftCard(
            padding: const EdgeInsets.all(22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Sign-in protection', style: AppTypography.titleLarge),
              const SizedBox(height: 8),
              Text('An account is locked for ${policy?.lockoutMinutes} minutes after ${policy?.lockoutAfterFailedLogins} failed sign-ins. Passwords are stored hashed, sessions can be revoked, and every sign-in is written to the audit trail.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: () => context.go('/audit'), child: const Text('Open the audit trail')),
            ]),
          ),
        ],
        if (loading && d != null) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
      ],
    );
  }
}
