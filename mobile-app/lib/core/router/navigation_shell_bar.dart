part of 'navigation_shell.dart';

/// Width of the header dropdowns: wide enough that a label never sits in a sliver, narrow enough to stay a menu.
const BoxConstraints _menuWidth = BoxConstraints(minWidth: 240, maxWidth: 360);

/// Dropdown outline: a visible edge so the menu never melts into the page behind it.
RoundedRectangleBorder _menuShape() => RoundedRectangleBorder(
    borderRadius: AppRadius.innerAll,
    side: BorderSide(color: AppColors.borderStrong));

/// Notifications read as one line each, so this menu is wider than the others.
const BoxConstraints _notificationMenuWidth = BoxConstraints(minWidth: 380, maxWidth: 520);

class _Dest {
  final String label;
  final IconData icon;
  final String path;
  const _Dest(this.label, this.icon, this.path);
}

class _PillShell extends StatelessWidget {
  final Widget child;
  const _PillShell({required this.child});
  @override
  Widget build(BuildContext context) => Container(
        padding: const EdgeInsets.all(5),
        decoration: BoxDecoration(
            color: AppColors.panel,
            borderRadius: AppRadius.pillAll,
            boxShadow: AppShadows.floating),
        child: child,
      );
}

class _FloatingBar extends StatelessWidget {
  final bool compact, medium, isOffline;
  final int selected, newCount;
  final List<_Dest> primary, more;
  final String location;
  final SiteState siteState;
  final List<SurveillanceEvent> alerts;
  final VoidCallback onSearch;
  final void Function(String code) onSwitchSite;
  final void Function(SurveillanceEvent e) onOpenViolation;
  const _FloatingBar({
    required this.onOpenViolation,
    required this.compact,
    required this.medium,
    required this.selected,
    required this.primary,
    required this.more,
    required this.location,
    required this.newCount,
    required this.isOffline,
    required this.siteState,
    required this.alerts,
    required this.onSearch,
    required this.onSwitchSite,
  });

  @override
  Widget build(BuildContext context) {
    final auth = context.watch<AuthCubit>().state;
    final username = auth is AuthAuthenticated ? auth.username : '';
    final isAdmin = auth is AuthAuthenticated && auth.role == 'admin';
    final moreActive =
        selected < 0 && more.any((d) => location.startsWith(d.path));

    final tight = MediaQuery.sizeOf(context).width < 480;
    final narrowDesktop = MediaQuery.sizeOf(context).width < 1180;
    final logo = Container(
      key: const Key('brand-logo'),
      height: 44,
      padding: EdgeInsets.symmetric(horizontal: tight ? 15 : 16),
      decoration: BoxDecoration(
          color: AppColors.surfaceDark, borderRadius: AppRadius.pillAll),
      alignment: Alignment.center,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Container(
            width: 8,
            height: 8,
            // Offline is a hollow ring, online a filled dot: readable without colour.
            decoration: BoxDecoration(
                color: isOffline ? Colors.transparent : AppColors.mintOnDark,
                border: isOffline
                    ? Border.all(color: AppColors.onInk, width: 2)
                    : null,
                shape: BoxShape.circle)),
        if (!tight && !narrowDesktop) ...[
          const SizedBox(width: 9),
          Text('Shawaf',
              style: AppTypography.titleMedium.copyWith(
                  color: AppColors.onInk, fontSize: 15, letterSpacing: -0.2)),
        ],
      ]),
    );

    final sites = siteState is SiteLoaded ? (siteState as SiteLoaded) : null;
    final siteMenu = sites == null
        ? const SizedBox.shrink()
        : PopupMenuButton<String>(
            key: const Key('site-switcher'),
            tooltip: 'Switch site',
            offset: const Offset(0, 48),
            shape: _menuShape(),
            color: AppColors.panel,
            onSelected: (v) {
              if (v == '__add') {
                showAppDialog<void>(
                  context: context,
                  builder: (dialogContext) => Dialog(
                      child: CreateSiteForm(
                          title: 'Add a site',
                          onCreated: () => Navigator.of(dialogContext).pop())),
                );
              } else {
                onSwitchSite(v);
              }
            },
            itemBuilder: (_) => [
              for (final s in sites.sites)
                PopupMenuItem(
                    value: s.code,
                    child: Row(children: [
                      Icon(
                          s.code == sites.selectedSite.code
                              ? Icons.check_rounded
                              : Icons.apartment_outlined,
                          size: 16),
                      const SizedBox(width: 10),
                      Text('${s.code}  ${s.name}',
                          style: AppTypography.bodyMedium),
                    ])),
              if (isAdmin)
                PopupMenuItem(
                    key: const Key('add-site-pill'),
                    value: '__add',
                    child: Row(children: [
                      const Icon(Icons.add, size: 16),
                      const SizedBox(width: 10),
                      Text('Add a site', style: AppTypography.bodyMedium)
                    ])),
            ],
            child: Container(
              height: 44,
              padding: const EdgeInsets.symmetric(horizontal: 14),
              decoration: BoxDecoration(
                  color: AppColors.panel,
                  borderRadius: AppRadius.pillAll,
                  border: Border.all(color: AppColors.borderline)),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(Icons.apartment_outlined,
                    size: 15, color: AppColors.textSecondary),
                const SizedBox(width: 7),
                Text(sites.selectedSite.code,
                    style: AppTypography.labelLarge
                        .copyWith(fontSize: 13, color: AppColors.ink)),
                Icon(Icons.keyboard_arrow_down_rounded,
                    size: 16, color: AppColors.textMuted),
              ]),
            ),
          );

    final moreMenu = PopupMenuButton<String>(
      key: const Key('nav-more'),
      tooltip: 'More pages',
      constraints: _menuWidth,
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: _menuShape(),
      onSelected: (p) => goAfterMenu(context, p),
      itemBuilder: (_) => [
        for (final d in more)
          PopupMenuItem(
              value: d.path,
              child: Row(children: [
                Icon(d.icon, size: 17, color: AppColors.textSecondary),
                const SizedBox(width: 12),
                Flexible(child: Text(d.label, style: AppTypography.bodyMedium))
              ])),
        PopupMenuItem<String>(
            enabled: false,
            key: const Key('app-version-desktop'),
            height: 32,
            child: Text('Shawaf AI  v$appVersion',
                softWrap: true,
                style: TextStyle(color: AppColors.textMuted, fontSize: 12))),
      ],
      child: AnimatedContainer(
        duration: AppMotion.base,
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 14),
        decoration: BoxDecoration(
            color: moreActive ? AppColors.pillActiveBg : Colors.transparent,
            borderRadius: AppRadius.pillAll),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.more_horiz_rounded,
              size: 16,
              color: moreActive
                  ? AppColors.pillActiveFg
                  : AppColors.textSecondary),
          if (!medium) ...[
            const SizedBox(width: 7),
            Text('More',
                style: AppTypography.labelLarge.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: moreActive
                        ? AppColors.pillActiveFg
                        : AppColors.textSecondary)),
          ],
        ]),
      ),
    );

    final bell = PopupMenuButton<SurveillanceEvent>(
      key: const Key('bell'),
      tooltip: 'New violations',
      constraints: _notificationMenuWidth,
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: _menuShape(),
      onSelected: onOpenViolation,
      itemBuilder: (menuContext) {
        // Read the inbox at open time so the list is never older than the badge.
        final st = context.read<AlertInboxCubit>().state;
        final live = st is AlertInboxLoaded
            ? st.alerts
            : st is AlertInboxDegradedOffline
                ? st.cachedAlerts
                : alerts;
        final fresh =
            live.where((a) => a.state.toUpperCase() == 'NEW').take(6).toList();
        if (fresh.isEmpty) {
          return [
            PopupMenuItem<SurveillanceEvent>(
                enabled: false,
                child: Text('No new violations',
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textMuted)))
          ];
        }
        return [
          for (final e in fresh)
            PopupMenuItem(
                value: e,
                child: Text.rich(TextSpan(children: [
                  TextSpan(text: e.label, style: AppTypography.titleSmall),
                  TextSpan(
                      text: '   ${e.cameraName ?? e.cameraId}',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.textMuted)),
                ]))),
        ];
      },
      child: IgnorePointer(
          child: ExcludeFocus(
              child: _RoundButton(
                  icon: Icons.notifications_none_rounded,
                  tooltip: '',
                  onTapWithOrigin: (_) {},
                  solid: true,
                  badge: newCount))),
    );

    final themeBtn = _RoundButton(
      key: const Key('theme-toggle'),
      icon:
          AppColors.dark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
      tooltip: AppColors.dark ? 'Light theme' : 'Dark theme',
      onTapWithOrigin: ThemeReveal.toggleWithReveal,
    );

    final newMenu = PopupMenuButton<String>(
      key: const Key('new-button'),
      tooltip: 'Create',
      constraints: _menuWidth,
      offset: const Offset(0, 50),
      color: AppColors.panel,
      shape: _menuShape(),
      onSelected: (p) => goAfterMenu(context, p),
      itemBuilder: (_) => [
        PopupMenuItem(
            value: '/cameras/add',
            child: Row(children: [
              const Icon(Icons.add_a_photo_outlined, size: 17),
              const SizedBox(width: 12),
              Flexible(child: Text('Add camera', style: AppTypography.bodyMedium))
            ])),
        PopupMenuItem(
            value: '/employees/import',
            child: Row(children: [
              const Icon(Icons.upload_file_outlined, size: 17),
              const SizedBox(width: 12),
              Flexible(child: Text('Import employees', style: AppTypography.bodyMedium))
            ])),
        if (isAdminUser(context))
          PopupMenuItem(
              value: '/settings?tab=accounts&new=1',
              child: Row(children: [
                const Icon(Icons.person_add_alt_outlined, size: 17),
                const SizedBox(width: 12),
                Flexible(child: Text('Create account', style: AppTypography.bodyMedium))
              ])),
      ],
      child: Container(
        height: 44,
        padding: EdgeInsets.symmetric(horizontal: compact ? 14 : 20),
        decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: AppRadius.pillAll,
            boxShadow: AppShadows.button),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.add_rounded, size: 18, color: AppColors.primaryTextOn),
          if (!compact) ...[
            const SizedBox(width: 6),
            Text('New',
                style: AppTypography.labelLarge
                    .copyWith(color: AppColors.primaryTextOn, fontSize: 14)),
          ],
        ]),
      ),
    );

    final avatar = PopupMenuButton<String>(
      key: const Key('account-menu'),
      tooltip: 'Account',
      constraints: _menuWidth,
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: _menuShape(),
      onSelected: (v) {
        if (v == 'out') {
          context.read<AuthCubit>().logout();
          context.go('/login');
        } else if (v == 'refresh') {
          final st = siteState;
          context.read<SiteCubit>().loadSites(
              preferredSiteCode:
                  st is SiteLoaded ? st.selectedSite.code : null);
        } else {
          goAfterMenu(context, v);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
            enabled: false,
            child: Text(username.isEmpty ? 'Signed in' : username,
                style: AppTypography.titleSmall)),
        PopupMenuItem(
            value: '/settings',
            child: Text('Settings', style: AppTypography.bodyMedium)),
        PopupMenuItem(
            value: 'refresh',
            child: Text('Refresh sites and data',
                style: AppTypography.bodyMedium)),
        PopupMenuItem(
            value: 'out',
            child: Text('Sign out', style: AppTypography.bodyMedium)),
      ],
      child: InitialsAvatar(name: username, size: 40, dark: true),
    );

    final search = GestureDetector(
      key: const Key('search-field'),
      onTap: onSearch,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          height: 44,
          width: medium ? 44 : 190,
          padding: EdgeInsets.symmetric(horizontal: medium ? 0 : 14),
          decoration: BoxDecoration(
              color: AppColors.panel,
              borderRadius: AppRadius.pillAll,
              border: Border.all(color: AppColors.borderline)),
          child: medium
              ? Icon(Icons.search_rounded,
                  size: 18, color: AppColors.textSecondary)
              : Row(children: [
                  Icon(Icons.search_rounded,
                      size: 16, color: AppColors.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                      child: Text('Search',
                          style: AppTypography.bodyMedium.copyWith(
                              color: AppColors.textMuted, fontSize: 13))),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                    decoration: BoxDecoration(
                        color: AppColors.pillInactiveBg,
                        borderRadius: BorderRadius.circular(7)),
                    child: Text(
                        defaultTargetPlatform == TargetPlatform.macOS
                            ? '⌘K'
                            : 'Ctrl K',
                        style: AppTypography.labelSmall.copyWith(
                            fontSize: 10.5, color: AppColors.textSecondary)),
                  ),
                ]),
        ),
      ),
    );

    if (compact) {
      return Row(children: [
        logo,
        const SizedBox(width: 8),
        siteMenu,
        const Spacer(),
        _FocusOutline(onActivate: onSearch, child: search),
        if (!tight) ...[const SizedBox(width: 8), _FocusOutline(child: bell)],
        const SizedBox(width: 8),
        themeBtn,
        if (!tight) ...[
          const SizedBox(width: 8),
          _FocusOutline(child: newMenu)
        ],
        const SizedBox(width: 8),
        _FocusOutline(child: avatar),
      ]);
    }
    return Row(children: [
      logo,
      const SizedBox(width: 10),
      siteMenu,
      const Spacer(),
      _PillShell(
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          PillNav(
            textOnly: medium,
            items: [
              for (final d in primary)
                PillNavItem(d.label, d.icon,
                    badge: d.path == '/inbox' ? newCount : 0)
            ],
            selected: selected,
            onSelect: (i) => context.go(primary[i].path),
          ),
          const SizedBox(width: 2),
          _FocusOutline(child: moreMenu),
        ]),
      ),
      const Spacer(),
      _FocusOutline(onActivate: onSearch, child: search),
      const SizedBox(width: 10),
      themeBtn,
      if (!narrowDesktop) ...[
        const SizedBox(width: 10),
        _FocusOutline(child: bell)
      ],
      const SizedBox(width: 12),
      _FocusOutline(child: avatar),
      const SizedBox(width: 12),
      _FocusOutline(child: newMenu),
    ]);
  }
}


/// Opens a page picked from a popup menu once the menu has finished closing.
/// Navigating in the same frame that pops the menu left the web build with a blank, frozen canvas.
void goAfterMenu(BuildContext context, String path) {
  final router = GoRouter.of(context);
  Future<void>.delayed(const Duration(milliseconds: 250), () => router.go(path));
}
