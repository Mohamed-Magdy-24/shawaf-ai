import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'dart:async';
import 'package:flutter/material.dart';
import '../platform/alert_sound.dart';
import '../../models/models.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../theme/app_theme.dart';
import '../ui/app_toast.dart';
import '../ui/avatar.dart';
import '../ui/pill_nav.dart';
import '../ui/theme_reveal.dart';
import 'command_palette.dart';
import 'shortcut_listener.dart';

import '../widgets/degraded_banner.dart';
import '../../cubits/connectivity_cubit.dart';
import '../../features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../features/auth/presentation/cubit/auth_cubit.dart';
import '../../features/cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../features/employees/presentation/cubit/employee_cubit.dart';
import '../../features/employees/presentation/widgets/employee_drawer.dart';
import '../../features/sites/presentation/cubit/site_cubit.dart';
import '../../features/sites/presentation/widgets/site_error_view.dart';
import '../ui/press_scale.dart';

/// Navigation Shell: Compact top nav (brand left, pill tabs in center, search/operator profile on right).
/// Follows light, dense B2B SaaS planner design language.
class NavigationShell extends StatefulWidget {
  final Widget child;

  const NavigationShell({super.key, required this.child});

  @override
  State<NavigationShell> createState() => _NavigationShellState();
}

class _NavigationShellState extends State<NavigationShell> {
  void _loadSite(SiteLoaded state) {
    context.read<AlertInboxCubit>().loadAlerts(state.selectedSite.id);
    context.read<CameraStreamCubit>().loadCameras(state.selectedSite.id);
    context.read<EmployeeCubit>().load(state.selectedSite.id);
  }

  Timer? _liveTimer;
  StreamSubscription<List<SurveillanceEvent>>? _newAlertSub;

  /// How often the app asks the backend for new violations. 3 s is cheap (one small
  /// request) and keeps the Violations page, Overview counters and the badge live.
  static const Duration liveRefreshInterval = Duration(seconds: 3);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final state = context.read<SiteCubit>().state;
      if (state is SiteLoaded) _loadSite(state);
      final cubit = context.read<AlertInboxCubit>();
      _newAlertSub = cubit.newAlerts.listen(_notifyNewAlerts);
      _liveTimer = Timer.periodic(liveRefreshInterval, (_) {
        if (!mounted) return;
        final site = context.read<SiteCubit>().state;
        if (site is SiteLoaded) cubit.refreshSilently(site.selectedSite.id);
      });
    });
  }

  @override
  void dispose() {
    _liveTimer?.cancel();
    _newAlertSub?.cancel();
    super.dispose();
  }

  void _notifyNewAlerts(List<SurveillanceEvent> events) {
    if (!mounted || events.isEmpty) return;
    playAlertSound();
    final first = events.first;
    final what = first.label;
    final cam = first.cameraName ?? first.cameraId;
    final text = events.length == 1
        ? 'New violation: $what on $cam'
        : '${events.length} new violations (latest: $what on $cam)';
    AppToast.show(context, text,
        icon: Icons.warning_amber_rounded,
        actionLabel: 'View',
        duration: const Duration(seconds: 8),
        onAction: () => _openViolation(first));
  }

  /// Identified violator: open their employee drawer. Unidentified: open the
  /// violation view (clip and details).
  Future<void> openViolationFor(SurveillanceEvent e) => _openViolation(e);

  Future<void> _openViolation(SurveillanceEvent e) async {
    final empId = e.employeeId;
    if (empId != null && empId.isNotEmpty) {
      final st = context.read<EmployeeCubit>().state;
      final match = st is EmployeeLoaded
          ? st.employees.where((x) => x.employeeId == empId)
          : const <Employee>[];
      if (match.isNotEmpty) {
        final auth = context.read<AuthCubit>().state;
        showEmployeeDrawer(context,
            employee: match.first,
            isAdmin: auth is AuthAuthenticated && auth.role == 'admin');
        return;
      }
    }
    final inc = e.incidentId;
    final site = e.metadata['site_id'] as String?;
    if (inc != null && inc.isNotEmpty && site != null && site.isNotEmpty) {
      context.push('/incident/$site/$inc');
      return;
    }
    context.push('/alerts/${e.id}', extra: e);
  }

  static const _primary = <_Dest>[
    _Dest('Overview', Icons.space_dashboard_outlined, '/overview'),
    _Dest('Live', Icons.smart_display_outlined, '/live-control'),
    _Dest('Violations', Icons.notifications_active_outlined, '/inbox'),
    _Dest('Timeline', Icons.view_timeline_outlined, '/timeline'),
    _Dest('Cameras', Icons.videocam_outlined, '/cameras'),
    _Dest('Team', Icons.people_alt_outlined, '/employees'),
    _Dest('Reports', Icons.insights_outlined, '/analytics'),
  ];
  static const _more = <_Dest>[
    _Dest('Camera Wall', Icons.grid_view_outlined, '/camera-wall'),
    _Dest('Presence', Icons.how_to_reg_outlined, '/employees/presence'),
    _Dest('NVRs', Icons.dns_outlined, '/nvrs'),
    _Dest('Sites', Icons.apartment_outlined, '/sites'),
    _Dest('Safety Zones', Icons.crop_square_rounded, '/zones'),
    _Dest('Diagnostics', Icons.monitor_heart_outlined, '/diagnostics'),
    _Dest('Audit Trail', Icons.history_edu_outlined, '/audit'),
    _Dest('Security', Icons.shield_outlined, '/security'),
    _Dest('Accounts', Icons.settings_outlined, '/settings'),
  ];

  /// Index into [_primary], or -1 when the current page lives in the More menu.
  int _selected(String loc) {
    if (loc.startsWith('/employees/presence')) return -1;
    if (loc.startsWith('/alerts')) return 2;
    for (var i = 0; i < _primary.length; i++) {
      if (loc.startsWith(_primary[i].path)) return i;
    }
    return -1;
  }

  void _switchSite(BuildContext context, String code, SiteState siteState) {
    context.read<SiteCubit>().selectSite(code);
    if (siteState is SiteLoaded) {
      final site = siteState.sites.firstWhere(
        (s) => s.code.toUpperCase() == code.toUpperCase(),
        orElse: () => siteState.selectedSite,
      );
      context.read<AlertInboxCubit>().loadAlerts(site.id);
      context.read<CameraStreamCubit>().loadCameras(site.id);
      context.read<EmployeeCubit>().load(site.id);
    }
  }

  List<SurveillanceEvent> _alerts(BuildContext context) {
    final s = context.read<AlertInboxCubit>().state;
    if (s is AlertInboxLoaded) return s.alerts;
    if (s is AlertInboxDegradedOffline) return s.cachedAlerts;
    return const [];
  }

  List<Camera> _cameras(BuildContext context) {
    final s = context.read<CameraStreamCubit>().state;
    return s is CameraStreamLoaded ? s.cameras : const [];
  }

  void _openPalette() {
    final router = GoRouter.of(context);
    showCommandPalette(
      context,
      pages: [
        for (final d in [..._primary, ..._more])
          PaletteEntry(d.label, 'Page', d.icon, () => router.go(d.path)),
        PaletteEntry('Add camera', 'Action', Icons.add_a_photo_outlined,
            () => router.go('/cameras/add')),
      ],
      cameras: _cameras(context),
      violations: _alerts(context),
    );
  }

  void _openMore(BuildContext context) {
    final dests = [..._primary.skip(5), ..._more];
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: AppColors.panel,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: ListView(shrinkWrap: true, children: [
            for (final d in dests)
              ListTile(
                key: Key('more-${d.path}'),
                minTileHeight: 52,
                leading: Icon(d.icon),
                title: Text(d.label),
                onTap: () {
                  Navigator.pop(ctx);
                  context.go(d.path);
                },
              ),
          ]),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final loc = GoRouterState.of(context).uri.toString();
    final selected = _selected(loc);

    return BlocConsumer<SiteCubit, SiteState>(
      listener: (context, state) {
        if (state is SiteLoaded) _loadSite(state);
      },
      builder: (context, siteState) {
        return BlocBuilder<ConnectivityCubit, ConnectivityState>(
          builder: (context, connState) {
            final isOffline = connState is ConnectivityOffline;
            return ShortcutListener(
              onSearch: _openPalette,
              child: LayoutBuilder(builder: (context, c) {
                final w = c.maxWidth;
                final compact = w < AppBreakpoints.shellCompact;
                final medium = w < AppBreakpoints.shellWide;
                final newCount = _alerts(context)
                    .where((a) => a.state.toUpperCase() == 'NEW')
                    .length;
                return Scaffold(
                  backgroundColor: AppColors.canvas,
                  body: Stack(children: [
                    Column(children: [
                      if (isOffline)
                        DegradedBanner(
                          message:
                              'EDGE UNREACHABLE: Daemon link lost. Operating on local cache. RLS enforced.',
                          isOffline: true,
                          onRetry: () =>
                              context.read<ConnectivityCubit>().setOnline(),
                        ),
                      SizedBox(height: compact ? 72 : 92),
                      Expanded(
                        child: AnimatedSwitcher(
                          // The page builds in: transparent first, then it rises and settles while its blocks stagger in.
                          duration: MediaQuery.disableAnimationsOf(context)
                              ? Duration.zero
                              : AppMotion.slow,
                          switchInCurve: AppMotion.emphasized,
                          switchOutCurve: Curves.easeIn,
                          transitionBuilder: (child, a) => FadeTransition(
                              opacity: a,
                              child: SlideTransition(
                                  position: Tween<Offset>(
                                          begin: const Offset(0, 0.025),
                                          end: Offset.zero)
                                      .animate(a),
                                  child: child)),
                          child: KeyedSubtree(
                              key: ValueKey(loc.split('?').first),
                              child: widget.child),
                        ),
                      ),
                    ]),
                    Positioned(
                      top: compact ? 10 : 18,
                      left: compact ? 10 : 24,
                      right: compact ? 10 : 24,
                      child: _FloatingBar(
                        compact: compact,
                        medium: medium,
                        selected: selected,
                        primary: _primary,
                        more: _more,
                        location: loc,
                        newCount: newCount,
                        isOffline: isOffline,
                        siteState: siteState,
                        onOpenViolation: _openViolation,
                        alerts: _alerts(context),
                        onSearch: _openPalette,
                        onSwitchSite: (code) =>
                            _switchSite(context, code, siteState),
                      ),
                    ),
                    if (compact)
                      Positioned(
                        bottom: 12,
                        left: 12,
                        right: 12,
                        child: Center(
                          child: _PillShell(
                            child: PillNav(
                              iconsOnly: true,
                              items: [
                                for (final d in _primary.take(5))
                                  PillNavItem(d.label, d.icon,
                                      badge: d.path == '/inbox' ? newCount : 0),
                                // Team, Reports and every other page live behind "More" on a phone.
                                const PillNavItem('More', Icons.apps_rounded),
                              ],
                              selected:
                                  selected >= 0 && selected < 5 ? selected : 5,
                              onSelect: (i) => i < 5
                                  ? context.go(_primary[i].path)
                                  : _openMore(context),
                            ),
                          ),
                        ),
                      ),
                  ]),
                );
              }),
            );
          },
        );
      },
    );
  }
}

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
  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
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
                      color:
                          widget.solid ? AppColors.ink : AppColors.borderline)),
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
            key: const Key('site-switcher'),
            tooltip: 'Switch site',
            offset: const Offset(0, 48),
            shape: RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
            color: AppColors.panel,
            onSelected: (v) {
              if (v == '__add') {
                showDialog<void>(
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
          child: _RoundButton(
              icon: Icons.notifications_none_rounded,
              tooltip: '',
              onTapWithOrigin: (_) {},
              solid: true,
              badge: newCount)),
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
        if (!tight) ...[const SizedBox(width: 8), bell],
        const SizedBox(width: 8),
        themeBtn,
        if (!tight) ...[const SizedBox(width: 8), newMenu],
        const SizedBox(width: 8),
        avatar,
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
          moreMenu,
        ]),
      ),
      const Spacer(),
      search,
      const SizedBox(width: 10),
      themeBtn,
      if (!narrowDesktop) ...[const SizedBox(width: 10), bell],
      const SizedBox(width: 12),
      avatar,
      const SizedBox(width: 12),
      newMenu,
    ]);
  }
}
