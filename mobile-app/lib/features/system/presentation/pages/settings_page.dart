import 'package:material_ui/material_ui.dart';
import 'package:shawaf_ai_mobile/features/system/domain/password_policy.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/errors/exceptions.dart';
import '../widgets/identity_settings_card.dart';
import '../widgets/shifts_settings_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  List<dynamic>? accounts;
  String? error;
  bool busy = false;
  IApiClient get api => sl<IApiClient>();
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    setState(() => error = null);
    try {
      final r = await api.get('/api/v1/admin/accounts');
      if (mounted) setState(() => accounts = (r as Map)['accounts'] as List);
    } catch (e) {
      if (mounted) {
        setState(() => error = e is ForbiddenException
            ? 'Only the IT admin can manage accounts.'
            : 'Cannot load accounts. Check the server and try again.');
      }
    }
  }

  Future<bool> action(Map<String, dynamic> body) async {
    setState(() => busy = true);
    try {
      await api.post('/api/v1/admin/accounts', body: body);
      await load();
      if (mounted) {
        AppToast.show(context,
            'Account updated. Existing sessions for changed accounts are invalidated.',
            icon: Icons.check_circle_outline);
      }
      return true;
    } catch (e) {
      if (mounted) {
        AppToast.show(context,
            'Account change failed. Check the details, permissions and connection.',
            icon: Icons.error_outline);
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> form({Map? account}) async {
    final user = TextEditingController();
    final pass = TextEditingController();
    final confirm = TextEditingController();
    String? message;
    bool sending = false;
    await showAppDialog(
        context: context,
        builder: (ctx) => StatefulBuilder(
            builder: (ctx, update) => AlertDialog(
                    title: Text(
                        account == null ? 'Create account' : 'Reset password'),
                    content: SizedBox(
                        width: 400,
                        child:
                            Column(mainAxisSize: MainAxisSize.min, children: [
                          if (account == null)
                            TextField(
                                controller: user,
                                decoration: const InputDecoration(
                                    labelText: 'Username')),
                          TextField(
                              controller: pass,
                              obscureText: true,
                              enableSuggestions: false,
                              autocorrect: false,
                              decoration: const InputDecoration(
                                  labelText:
                                      'New password (14-256 characters)')),
                          TextField(
                              controller: confirm,
                              obscureText: true,
                              enableSuggestions: false,
                              autocorrect: false,
                              decoration: const InputDecoration(
                                  labelText: 'Repeat password')),
                          if (message != null) Text(message!),
                          const Text(
                              'Only the IT admin can create accounts. New accounts cannot manage other accounts.'),
                        ])),
                    actions: [
                      TextButton(
                          onPressed: sending ? null : () => Navigator.pop(ctx),
                          child: const Text('Cancel')),
                      ElevatedButton(
                          onPressed: sending
                              ? null
                              : () async {
                                  if ((account == null &&
                                          !RegExp(r'^[A-Za-z0-9][A-Za-z0-9_.-]{2,63}$')
                                              .hasMatch(user.text)) ||
                                      pass.text != confirm.text ||
                                      pass.text.trim() != pass.text ||
                                      pass.text.length < 14 ||
                                      pass.text.length > 256) {
                                    update(() => message =
                                        'Use a valid username and matching passwords of 14-256 characters without surrounding spaces.');
                                    return;
                                  }
                                  final problem = passwordProblem(
                                      account == null
                                          ? user.text
                                          : '${account['username'] ?? ''}',
                                      pass.text);
                                  if (problem != null) {
                                    update(() => message = problem);
                                    return;
                                  }
                                  update(() => sending = true);
                                  final ok = await action({
                                    'action':
                                        account == null ? 'create' : 'reset',
                                    if (account == null) 'username': user.text,
                                    if (account != null) 'id': account['id'],
                                    'password': pass.text
                                  });
                                  if (ctx.mounted) {
                                    if (ok) {
                                      Navigator.pop(ctx);
                                      // Changing your own password ends this session on the server.
                                      if (account != null &&
                                          account['is_admin'] == true &&
                                          mounted) {
                                        context.read<AuthCubit>().logout(
                                            notice:
                                                'Password changed. Sign in again with the new password.');
                                        context.go('/login');
                                      }
                                    } else {
                                      update(() {
                                        sending = false;
                                        message =
                                            'Could not save. Check details and try again.';
                                      });
                                    }
                                  }
                                },
                          child: Text(sending ? 'Saving...' : 'Save'))
                    ])));
    user.dispose();
    pass.dispose();
    confirm.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
      body: ListView(
          padding: const EdgeInsets.all(24),
          children: Reveal.stagger([
            Text('Accounts',
                style: AppTypography.displayLarge.copyWith(fontSize: 34)),
            const SizedBox(height: 12),
            const Text(
                'One IT admin. No public signup and no role assignment. Passwords are stored only as Argon2id hashes.'),
            const IdentitySettingsCard(),
            const SizedBox(height: 16),
            Builder(builder: (context) {
              final site = context.watch<SiteCubit>().state;
              return ShiftsSettingsCard(key: ValueKey('shifts-${site is SiteLoaded ? site.selectedSite.id : ''}'), siteId: site is SiteLoaded ? site.selectedSite.id : null);
            }),
            const SizedBox(height: 16),
            if (error != null) ...[
              Text(error!),
              TextButton(onPressed: load, child: const Text('Retry'))
            ] else if (accounts == null)
              const Center(child: CircularProgressIndicator())
            else ...[
              Row(children: [
                ElevatedButton(
                    onPressed: busy ? null : () => form(),
                    child: const Text('CREATE ACCOUNT')),
                TextButton(onPressed: load, child: const Text('Refresh'))
              ]),
              if (accounts!.isEmpty) const Text('No accounts found.'),
              for (final dynamic a in accounts!)
                ListTile(
                    title: Text(a['username'] as String),
                    subtitle: Text(a['is_admin'] == true
                        ? 'IT admin'
                        : a['disabled'] == true
                            ? 'Disabled'
                            : 'Active account'),
                    trailing: Wrap(children: [
                      TextButton(
                          onPressed:
                              busy ? null : () => form(account: a as Map),
                          child: const Text('Reset password')),
                      if (a['is_admin'] != true)
                        TextButton(
                            onPressed: busy
                                ? null
                                : () async {
                                    final disabling = a['disabled'] != true;
                                    if (disabling) {
                                      // Disabling signs the operator out everywhere, so it needs a deliberate second step.
                                      final ok = await showAppDialog<bool>(
                                          context: context,
                                          builder: (ctx) => AlertDialog(
                                                icon: const Icon(Icons.block),
                                                title: Text(
                                                    'Disable ${a['username']}?'),
                                                content: const Text(
                                                    'They are signed out at once and cannot sign in until you enable the account again.'),
                                                actions: [
                                                  TextButton(
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, false),
                                                      child:
                                                          const Text('Cancel')),
                                                  FilledButton(
                                                      key: const Key(
                                                          'confirm-disable'),
                                                      onPressed: () =>
                                                          Navigator.pop(
                                                              ctx, true),
                                                      child: const Text(
                                                          'Disable account')),
                                                ],
                                              ));
                                      if (ok != true) return;
                                    }
                                    await action({
                                      'action': 'disable',
                                      'id': a['id'],
                                      'disabled': disabling
                                    });
                                  },
                            child: Text(
                                a['disabled'] == true ? 'Enable' : 'Disable'))
                    ])),
            ]
          ])));
}
