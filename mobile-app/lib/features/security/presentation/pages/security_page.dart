import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';

/// Real security counters from the server: sign-ins in the last 24 hours, account states and the lockout rule.
/// Nothing is simulated; if the server cannot answer, the page says so.
class SecurityPage extends StatefulWidget {
  const SecurityPage({super.key});
  @override
  State<SecurityPage> createState() => _SecurityPageState();
}

class _SecurityPageState extends State<SecurityPage> {
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;

  IApiClient get _api => sl<IApiClient>();

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final r = await _api.get('/api/v1/security/summary') as Map;
      if (!mounted) return;
      setState(() {
        _data = r.cast<String, dynamic>();
        _loading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = 'Security data could not be loaded. Only the IT admin can read it. Check the connection and try again.';
        });
      }
    }
  }

  Widget _stat(String label, Object? value, {String? note, Key? key}) => SoftCard(
        key: key,
        padding: const EdgeInsets.all(20),
        child: SizedBox(
          width: 200,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('$value', style: AppTypography.displayLarge.copyWith(fontSize: 34)),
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
    final d = _data;
    final accounts = (d?['accounts'] as Map?)?.cast<String, dynamic>() ?? const {};
    final policy = (d?['policy'] as Map?)?.cast<String, dynamic>() ?? const {};
    final lastFail = d?['last_login_failure_at'] as String?;
    return ListView(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
      children: [
        Row(children: [
          Expanded(child: Text('Security', style: AppTypography.displayLarge.copyWith(fontSize: 34))),
          IconButton(key: const Key('security-refresh'), tooltip: 'Refresh', onPressed: _loading ? null : _load, icon: const Icon(Icons.refresh)),
        ]),
        const SizedBox(height: 6),
        Text('Sign-in activity for the last ${d?['window_hours'] ?? 24} hours and the state of the accounts, read from the server.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 16),
        if (_error != null)
          SoftCard(padding: const EdgeInsets.all(20), child: Text(_error!, key: const Key('security-error'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)))
        else if (d == null)
          const LinearProgressIndicator()
        else ...[
          Wrap(spacing: 16, runSpacing: 16, children: [
            _stat('Successful sign-ins', d['login_success'], key: const Key('sec-login-success')),
            _stat('Failed sign-ins', d['login_failure'],
                key: const Key('sec-login-failure'),
                note: lastFail == null ? 'None recorded' : 'Last: ${DateFormat('MMM d, HH:mm').format(DateTime.parse(lastFail).toLocal())}'),
            _stat('Old token reuse', d['refresh_token_reuse'], key: const Key('sec-token-reuse'), note: 'A reused session token revokes that session'),
            _stat('Locked accounts', accounts['locked_now'], key: const Key('sec-locked')),
            _stat('Active accounts', accounts['active'], key: const Key('sec-active'), note: '${accounts['admins']} admin, ${accounts['disabled']} disabled'),
            _stat('Audit write failures', d['audit_write_failures'], key: const Key('sec-audit-failures'), note: 'Since the server started'),
          ]),
          const SizedBox(height: 16),
          SoftCard(
            padding: const EdgeInsets.all(22),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Sign-in protection', style: AppTypography.titleLarge),
              const SizedBox(height: 8),
              Text('An account is locked for ${policy['lockout_minutes']} minutes after ${policy['lockout_after_failed_logins']} failed sign-ins. Passwords are stored hashed, sessions can be revoked, and every sign-in is written to the audit trail.',
                  style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
              const SizedBox(height: 16),
              OutlinedButton(onPressed: () => context.go('/audit'), child: const Text('Open the audit trail')),
            ]),
          ),
        ],
        if (_loading && d != null) const Padding(padding: EdgeInsets.all(12), child: LinearProgressIndicator()),
      ],
    );
  }
}
