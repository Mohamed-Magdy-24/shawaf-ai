import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/password_field.dart';
import 'package:shawaf_ai_mobile/features/system/domain/password_policy.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../../../auth/presentation/cubit/auth_cubit.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/reveal.dart';
import '../../../../core/di/service_locator.dart';
import '../../domain/repositories/settings_repository.dart';
import '../cubit/accounts_cubit.dart';
import '../widgets/identity_settings_card.dart';
import '../widgets/training_guide_card.dart';
import '../widgets/shifts_settings_card.dart';
import '../widgets/retention_settings_card.dart';
import '../widgets/keep_clear_card.dart';
import '../widgets/safety_card.dart';
import '../../../sites/presentation/cubit/site_cubit.dart';
import '../../../../core/config/app_config.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../../../alerts/presentation/widgets/clean_violations.dart';

class SettingsPage extends StatefulWidget {
  /// Which tab opens first: site, detection, accounts, data or system.
  final String? initialTab;

  /// Opens the Create account form at once (used by the New menu).
  final bool openCreate;
  const SettingsPage({super.key, this.initialTab, this.openCreate = false});
  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  bool busy = false;
  @override
  void initState() {
    super.initState();
    context.read<AccountsCubit>().load();
    if (widget.openCreate) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) form();
      });
    }
  }

  Future<bool> action(Map<String, dynamic> body) async {
    final accountsCubit = context.read<AccountsCubit>();
    setState(() => busy = true);
    try {
      await sl<ISettingsRepository>().accountAction(body);
      await accountsCubit.load(force: true);
      if (mounted) {
        AppToast.show(context,
            'Account updated. Existing sessions for changed accounts are invalidated.',
            icon: AppIcons.success);
      }
      return true;
    } catch (e) {
      if (mounted) {
        AppToast.show(context,
            'Account change failed. Check the details, permissions and connection.',
            icon: AppIcons.error);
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
                          PasswordField(
                              controller: pass,
                              decoration: const InputDecoration(
                                  labelText:
                                      'New password (14-256 characters)')),
                          PasswordField(
                              controller: confirm,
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

  late _Tab _tab = _Tab.values.firstWhere((t) => t.name == widget.initialTab, orElse: () => _Tab.site);

  Widget _siteTab() => Builder(builder: (context) {
        final st = context.watch<SiteCubit>().state;
        final site = st is SiteLoaded ? st.selectedSite : null;
        Widget row(String k, String v) => Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Row(children: [
              SizedBox(width: 150, child: Text(k, style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary))),
              Expanded(child: SelectableText(v, style: AppTypography.bodyMedium)),
            ]));
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SoftCard(
              padding: const EdgeInsets.all(22),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('This site', style: AppTypography.titleLarge),
                const SizedBox(height: 4),
                Text('Reports and the timeline count days in this timezone.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
                const SizedBox(height: 12),
                if (site == null)
                  Text('No site yet. Create one on the Overview page.', key: const Key('settings-no-site'), style: AppTypography.bodyMedium.copyWith(color: AppColors.textMuted))
                else ...[
                  row('Name', site.name),
                  row('Code', site.code),
                  row('Timezone', site.timezone),
                ],
                row('Server', AppConfig.apiBaseUrl),
                const SizedBox(height: 10),
                Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                        key: const Key('settings-refresh'),
                        onPressed: () {
                          context.read<SiteCubit>().loadSites(preferredSiteCode: site?.code);
                          AppToast.show(context, 'Refreshing sites and data', icon: AppIcons.refreshRounded);
                        },
                        icon: const Icon(AppIcons.refreshRounded, size: 18),
                        label: const Text('Refresh sites and data'))),
              ])),
          const SizedBox(height: 16),
          const IdentitySettingsCard(),
          const SizedBox(height: 16),
          ShiftsSettingsCard(key: ValueKey('shifts-${site?.id ?? ''}'), siteId: site?.id),
          const SizedBox(height: 16),
          const TrainingGuideCard(),
        ]);
      });

  Widget _accountsTab() => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Text('One IT admin. No public signup and no role assignment. Passwords are stored only as Argon2id hashes.'),
        const SizedBox(height: 16),
        BlocBuilder<AccountsCubit, AccountsState>(builder: (context, state) {
          if (state is AccountsError) {
            return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(state.message),
              TextButton(onPressed: () => context.read<AccountsCubit>().load(force: true), child: const Text('Retry')),
            ]);
          }
          final snapshot = switch (state) {
            AccountsLoaded(snapshot: final s) => s,
            AccountsLoading(snapshot: final s) => s,
            _ => null,
          };
          if (snapshot == null) return const Center(child: CircularProgressIndicator());
          final accounts = snapshot.accounts;
          return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              ElevatedButton(onPressed: busy ? null : () => form(), child: const Text('Create account')),
              TextButton(onPressed: () => context.read<AccountsCubit>().load(force: true), child: const Text('Refresh'))
            ]),
            if (accounts.isEmpty) const Text('No accounts found.'),
            for (final a in accounts)
                Card(child: ListTile(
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
                                                icon: const Icon(AppIcons.blockFilled),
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
                                a['disabled'] == true ? 'Enable' : 'Disable')),
                      if (a['is_admin'] != true)
                        TextButton(
                            key: Key('delete-account-${a['username']}'),
                            onPressed: busy
                                ? null
                                : () async {
                                    final ok = await showAppDialog<bool>(
                                        context: context,
                                        builder: (ctx) => AlertDialog(
                                              icon: const Icon(AppIcons.delete),
                                              title: Text('Delete ${a['username']}?'),
                                              content: const Text(
                                                  'The account is removed for good and signed out at once. Past audit entries stay. To keep the account, choose Disable instead.'),
                                              actions: [
                                                TextButton(
                                                    onPressed: () => Navigator.pop(ctx, false),
                                                    child: const Text('Cancel')),
                                                FilledButton(
                                                    key: const Key('confirm-delete-account'),
                                                    onPressed: () => Navigator.pop(ctx, true),
                                                    child: const Text('Delete account')),
                                              ],
                                            ));
                                    if (ok != true) return;
                                    await action({'action': 'delete', 'id': a['id']});
                                  },
                            child: const Text('Delete'))
                    ]))),
          ]);
        }),
      ]);

  Widget _dataTab() => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Builder(builder: (context) {
          final st = context.watch<SiteCubit>().state;
          return RetentionSettingsCard(key: ValueKey('retention-${st is SiteLoaded ? st.selectedSite.id : ''}'), siteId: st is SiteLoaded ? st.selectedSite.id : null, isAdmin: isAdminUser(context));
        }),
        const SizedBox(height: 16),
        _evidenceCard(),
      ]);

  Widget _evidenceCard() => SoftCard(
      padding: const EdgeInsets.all(22),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Stored evidence', style: AppTypography.titleLarge),
        const SizedBox(height: 6),
        Text(
            'Snapshots and short video clips of violations are kept on the server disk, in the evidence folder of this site. '
            'Open a violation to watch its clip. The IT admin can delete one violation from its page or the card, or clean many at once.',
            style: AppTypography.bodyMedium.copyWith(color: AppColors.textSecondary)),
        const SizedBox(height: 14),
        if (isAdminUser(context))
          const Align(alignment: Alignment.centerLeft, child: CleanViolationsButton())
        else
          Text('Only the IT admin can delete evidence.', style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
      ]));

  Widget _detectionTab() => Builder(builder: (context) {
        final st = context.watch<SiteCubit>().state;
        final id = st is SiteLoaded ? st.selectedSite.id : null;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _link(context, AppIcons.safetyZones, 'Safety zones', 'Draw and edit the zones cameras watch', '/zones'),
          const SizedBox(height: 16),
          KeepClearCard(key: ValueKey('walkway-$id'), siteId: id),
          const SizedBox(height: 16),
          SafetyCard(key: ValueKey('safety-$id'), siteId: id),
        ]);
      });

  Widget _systemTab() => Builder(builder: (context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _link(context, AppIcons.camera, 'Cameras', 'Add, edit and test cameras', '/cameras'),
        _link(context, AppIcons.nvrs, 'NVRs', 'Recorders and their channels', '/nvrs'),
        _link(context, AppIcons.sites, 'Sites', 'Sites and facilities', '/sites'),
        _link(context, AppIcons.diagnostics, 'Diagnostics', 'Measured system status', '/diagnostics'),
        _link(context, AppIcons.auditTrail, 'Audit trail', 'Who did what, and when', '/audit'),
        _link(context, AppIcons.security, 'Security', 'Sign-in protection and sessions', '/security'),
      ]));

  Widget _link(BuildContext context, IconData icon, String title, String sub, String path) => Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: SoftCard(
          onTap: () => context.go(path),
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: Row(children: [
            Icon(icon, size: 20, color: AppColors.textSecondary),
            const SizedBox(width: 14),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: AppTypography.titleSmall),
              const SizedBox(height: 2),
              Text(sub, style: AppTypography.bodySmall.copyWith(color: AppColors.textMuted)),
            ])),
            Icon(AppIcons.chevronRightRounded, color: AppColors.textMuted),
          ])));

  @override
  Widget build(BuildContext context) => Scaffold(
      body: ListView(
          padding: const EdgeInsets.all(24),
          children: Reveal.stagger([
            Text('Settings', style: AppTypography.displayLarge.copyWith(fontSize: AppTypography.pageTitleSize)),
            const SizedBox(height: 14),
            Align(
                alignment: Alignment.centerLeft,
                // The tab bar keeps its natural 560px and scrolls sideways on
                // phone widths instead of squeezing five segments (the same
                // treatment ai_analytics_page gives its segmented controls).
                child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: SizedBox(
                        width: 560,
                        child: Segmented<_Tab>(
                        options: _Tab.values,
                        selected: _tab,
                        label: (t) => switch (t) { _Tab.site => 'Site', _Tab.detection => 'Detection', _Tab.accounts => 'Accounts', _Tab.data => 'Data', _Tab.system => 'System' },
                        onChanged: (t) => setState(() => _tab = t))))),
            const SizedBox(height: 18),
            switch (_tab) { _Tab.site => _siteTab(), _Tab.detection => _detectionTab(), _Tab.accounts => _accountsTab(), _Tab.data => _dataTab(), _Tab.system => _systemTab() },
          ])));
}

enum _Tab { site, detection, accounts, data, system }
