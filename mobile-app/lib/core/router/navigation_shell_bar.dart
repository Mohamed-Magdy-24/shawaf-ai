part of 'navigation_shell.dart';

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

class _RoundButton extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final void Function(Offset center)? onTapWithOrigin;
  final int badge;

  /// Filled with the ink colour (black in light mode, white in dark mode) with an inverted glyph.
  final bool solid;
  const _RoundButton(
      {super.key,
      required this.icon,
      required this.tooltip,
      this.onTapWithOrigin,
      this.badge = 0,
      this.solid = false});
  @override
  State<_RoundButton> createState() => _RoundButtonState();
}

class _RoundButtonState extends State<_RoundButton> {
  bool _hover = false;
  bool _focused = false;

  void _activate() {
    if (widget.onTapWithOrigin != null) {
      final box = context.findRenderObject() as RenderBox;
      widget.onTapWithOrigin!(box.localToGlobal(box.size.center(Offset.zero)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: FocusableActionDetector(
        mouseCursor: SystemMouseCursors.click,
        onShowHoverHighlight: (v) => setState(() => _hover = v),
        onShowFocusHighlight: (v) => setState(() => _focused = v),
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(onInvoke: (_) {
            _activate();
            return null;
          }),
        },
        child: PressScale(
            child: GestureDetector(
          onTap: () {
            if (widget.onTapWithOrigin != null) {
              final box = context.findRenderObject() as RenderBox;
              widget.onTapWithOrigin!(
                  box.localToGlobal(box.size.center(Offset.zero)));
            }
          },
          child: Stack(clipBehavior: Clip.none, children: [
            AnimatedContainer(
              duration: AppMotion.fast,
              width: 38,
              height: 38,
              decoration: BoxDecoration(
                  color: widget.solid
                      ? (_hover
                          ? AppColors.ink.withValues(alpha: 0.86)
                          : AppColors.ink)
                      : (_hover ? AppColors.pillInactiveBg : AppColors.panel),
                  shape: BoxShape.circle,
                  border: Border.all(
                      width: _focused ? 2 : 1,
                      color: _focused
                          ? (widget.solid ? AppColors.onInk : AppColors.ink)
                          : (widget.solid
                              ? AppColors.ink
                              : AppColors.borderline))),
              child: Icon(widget.icon,
                  size: 18,
                  color: widget.solid ? AppColors.onInk : AppColors.ink),
            ),
            if (widget.badge > 0)
              Positioned(
                right: -3,
                top: -3,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                  constraints: const BoxConstraints(minWidth: 17),
                  // Reference: the badge is the inverse of the button it sits on, never a colour.
                  decoration: BoxDecoration(
                      color: widget.solid ? AppColors.onInk : AppColors.ink,
                      borderRadius: AppRadius.pillAll,
                      border: Border.all(color: AppColors.canvas, width: 2)),
                  child: Text(widget.badge > 99 ? '99+' : '${widget.badge}',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                          fontSize: 9.5,
                          fontWeight: FontWeight.w700,
                          color:
                              widget.solid ? AppColors.ink : AppColors.onInk)),
                ),
              ),
          ]),
        )),
      ),
    );
  }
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
                  color: Colors.white, fontSize: 15, letterSpacing: -0.2)),
        ],
      ]),
    );

    final sites = siteState is SiteLoaded ? (siteState as SiteLoaded) : null;
    final siteMenu = sites == null
        ? const SizedBox.shrink()
        : PopupMenuButton<String>(
            popUpAnimationStyle: const AnimationStyle(
              curve: Curves.easeOutCubic,
              duration: Duration(milliseconds: 180),
              reverseCurve: Curves.easeInCubic,
              reverseDuration: Duration(milliseconds: 120),
            ),
            key: const Key('site-switcher'),
            tooltip: 'Switch site',
            offset: const Offset(0, 48),
            shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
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
      popUpAnimationStyle: const AnimationStyle(
        curve: Curves.easeOutCubic,
        duration: Duration(milliseconds: 180),
        reverseCurve: Curves.easeInCubic,
        reverseDuration: Duration(milliseconds: 120),
      ),
      key: const Key('nav-more'),
      tooltip: 'More pages',
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
      onSelected: (p) => context.go(p),
      itemBuilder: (_) => [
        for (final d in more)
          PopupMenuItem(
              value: d.path,
              child: Row(children: [
                Icon(d.icon, size: 17, color: AppColors.textSecondary),
                const SizedBox(width: 12),
                Text(d.label, style: AppTypography.bodyMedium)
              ])),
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
      popUpAnimationStyle: const AnimationStyle(
        curve: Curves.easeOutCubic,
        duration: Duration(milliseconds: 180),
        reverseCurve: Curves.easeInCubic,
        reverseDuration: Duration(milliseconds: 120),
      ),
      key: const Key('bell'),
      tooltip: 'New violations',
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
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
                child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.label, style: AppTypography.titleSmall),
                      Text(e.cameraName ?? e.cameraId,
                          style: AppTypography.bodySmall
                              .copyWith(color: AppColors.textMuted)),
                    ])),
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
      popUpAnimationStyle: const AnimationStyle(
        curve: Curves.easeOutCubic,
        duration: Duration(milliseconds: 180),
        reverseCurve: Curves.easeInCubic,
        reverseDuration: Duration(milliseconds: 120),
      ),
      key: const Key('new-button'),
      tooltip: 'Create',
      offset: const Offset(0, 50),
      color: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
      onSelected: (p) => context.go(p),
      itemBuilder: (_) => [
        PopupMenuItem(
            value: '/cameras/add',
            child: Row(children: [
              const Icon(Icons.add_a_photo_outlined, size: 17),
              const SizedBox(width: 12),
              Text('Add camera', style: AppTypography.bodyMedium)
            ])),
        PopupMenuItem(
            value: '/employees/import',
            child: Row(children: [
              const Icon(Icons.upload_file_outlined, size: 17),
              const SizedBox(width: 12),
              Text('Import employees', style: AppTypography.bodyMedium)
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
      popUpAnimationStyle: const AnimationStyle(
        curve: Curves.easeOutCubic,
        duration: Duration(milliseconds: 180),
        reverseCurve: Curves.easeInCubic,
        reverseDuration: Duration(milliseconds: 120),
      ),
      key: const Key('account-menu'),
      tooltip: 'Account',
      offset: const Offset(0, 48),
      color: AppColors.panel,
      shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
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
          context.go(v);
        }
      },
      itemBuilder: (_) => [
        PopupMenuItem(
            enabled: false,
            child: Text(username.isEmpty ? 'Signed in' : username,
                style: AppTypography.titleSmall)),
        PopupMenuItem(
            value: '/settings',
            child: Text('Accounts', style: AppTypography.bodyMedium)),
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
        search,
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
      search,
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

/// Draws a 2px ink ring around a popup trigger while it has keyboard focus.
class _FocusOutline extends StatefulWidget {
  final Widget child;
  const _FocusOutline({required this.child});
  @override
  State<_FocusOutline> createState() => _FocusOutlineState();
}

class _FocusOutlineState extends State<_FocusOutline> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: (v) => setState(() => _focused = v),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(
            borderRadius: AppRadius.pillAll,
            border:
                _focused ? Border.all(color: AppColors.ink, width: 2) : null),
        child: widget.child,
      ),
    );
  }
}
