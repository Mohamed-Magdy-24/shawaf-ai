import '../app_version.dart';
import '../ui/app_dialog.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'dart:async';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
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
import '../../features/alerts/presentation/widgets/clean_violations.dart'
    show isAdminUser;
import '../../features/auth/presentation/cubit/auth_cubit.dart';
import '../../features/cameras/presentation/cubit/camera_management_cubit.dart';
import '../../features/employees/presentation/cubit/employee_cubit.dart';
import '../../features/employees/presentation/widgets/employee_drawer.dart';
import '../../features/sites/presentation/cubit/site_cubit.dart';
import '../../features/sites/presentation/widgets/site_error_view.dart';
import '../ui/press_scale.dart';

part 'navigation_shell_bar.dart';
part 'navigation_shell_buttons.dart';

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
    context.read<CameraManagementCubit>().loadCameras(state.selectedSite.id);
    context.read<EmployeeCubit>().load(state.selectedSite.id);
  }

  Timer? _liveTimer;
  StreamSubscription<List<SurveillanceEvent>>? _newAlertSub;
  StreamSubscription<List<SurveillanceEvent>>? _identifiedSub;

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
      _identifiedSub = cubit.identifiedAlerts.listen(_notifyIdentified);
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
    _identifiedSub?.cancel();
    super.dispose();
  }

  /// The follow-up once recording has stopped and the person is known: who, department, where, which rule.
  void _notifyIdentified(List<SurveillanceEvent> events) {
    if (!mounted || events.isEmpty) return;
    final e = events.first;
    final cam = e.cameraName ?? e.cameraId;
    final where = e.zoneName == null ? cam : '${e.zoneName} ($cam)';
    final who = e.personName ?? e.employeeId ?? 'Unknown';
    final id = e.employeeId ?? 'Unknown';
    final dept = e.department ?? 'Unknown';
    final text = events.length == 1
        ? 'Identified: $who, ID $id, $dept. ${e.ruleText ?? e.label} in $where. Clip and snapshot saved.'
        : '${events.length} violations identified (latest: $who, ID $id, $dept)';
    AppToast.show(context, text,
        icon: AppIcons.idBadge,
        actionLabel: 'View',
        duration: const Duration(seconds: 10),
        onAction: () => _openViolation(e));
  }

  void _notifyNewAlerts(List<SurveillanceEvent> events) {
    if (!mounted || events.isEmpty) return;
    playAlertSound();
    final first = events.first;
    final what = first.label;
    final cam = first.cameraName ?? first.cameraId;
    final where = first.zoneName == null ? cam : '${first.zoneName} ($cam)';
    final text = events.length == 1
        ? 'New violation: ${first.ruleText ?? what} on $where'
        : '${events.length} new violations (latest: $what on $cam)';
    AppToast.show(context, text,
        icon: AppIcons.warning,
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
    _Dest('Overview', AppIcons.overview, '/overview'),
    _Dest('Live', AppIcons.live, '/live-control'),
    _Dest('Violations', AppIcons.violations, '/inbox'),
    _Dest('Timeline', AppIcons.timeline, '/timeline'),
    _Dest('Cameras', AppIcons.camera, '/cameras'),
    _Dest('Team', AppIcons.team, '/employees'),
    _Dest('Reports', AppIcons.reports, '/analytics'),
  ];
  static const _more = <_Dest>[
    _Dest('Camera Wall', AppIcons.cameraWall, '/camera-wall'),
    _Dest('Presence', AppIcons.presence, '/employees/presence'),
    _Dest('NVRs', AppIcons.nvrs, '/nvrs'),
    _Dest('Sites', AppIcons.sites, '/sites'),
    _Dest('Safety Zones', AppIcons.safetyZones, '/zones'),
    _Dest('Zones & Doors', AppIcons.zonesDoors, '/zones-v2'),
    _Dest('Safety Rules', AppIcons.safetyRules,
        '/settings?tab=detection'),
    _Dest('Heatmap and Gates', AppIcons.heatmap,
        '/analytics?section=heatmap'),
    _Dest('Response and Uptime', AppIcons.responseUptime,
        '/analytics?section=response'),
    _Dest('Diagnostics', AppIcons.diagnostics, '/diagnostics'),
    _Dest('Audit Trail', AppIcons.auditTrail, '/audit'),
    _Dest('Production', AppIcons.production, '/production'),
    _Dest('Security', AppIcons.security, '/security'),
    _Dest('Model Learning', AppIcons.modelLearning, '/learning'),
    _Dest('Teach Shawaf', AppIcons.teaching, '/teaching'),
    _Dest('Ask Shawaf', AppIcons.assistant, '/assistant'),
    _Dest('Monitoring Agent', AppIcons.agent, '/agent'),
    _Dest('Persons', AppIcons.idBadge, '/persons'),
    _Dest('Unknown Persons', AppIcons.help, '/persons/unknown'),
    _Dest('Person Reports', AppIcons.tableChart, '/persons/reports'),
    _Dest('Settings', AppIcons.settings, '/settings'),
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
      context.read<CameraManagementCubit>().loadCameras(site.id);
      context.read<EmployeeCubit>().load(site.id);
    }
  }

  List<SurveillanceEvent> _alerts(BuildContext context) {
    return context.read<AlertInboxCubit>().state.visibleAlerts;
  }

  List<Camera> _cameras(BuildContext context) {
    final s = context.read<CameraManagementCubit>().state;
    return s is CameraManagementLoaded ? s.cameras : const [];
  }

  void _openPalette() {
    final router = GoRouter.of(context);
    showCommandPalette(
      context,
      pages: [
        for (final d in [..._primary, ..._more])
          PaletteEntry(d.label, 'Page', d.icon, () => router.go(d.path)),
        PaletteEntry('Add camera', 'Action', AppIcons.addCamera,
            () => router.go('/cameras/add')),
        if (isAdminUser(context))
          PaletteEntry(
              'Create account',
              'Action',
              AppIcons.createAccount,
              () => router.go('/settings?tab=accounts&new=1')),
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
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Text('Shawaf AI  v$appVersion',
                  key: const Key('app-version'),
                  style: TextStyle(color: AppColors.textMuted, fontSize: 12)),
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
                // Landscape on a short screen: the floating bottom bar
                // would eat a fifth of the height, so navigation moves
                // to a slim rail on the left edge instead.
                final rail =
                    AppBreakpoints.isShortWide(Size(w, c.maxHeight));
                // The badge listens to the inbox itself: it must fall the moment a violation is removed.
                return BlocBuilder<AlertInboxCubit, AlertInboxState>(
                  buildWhen: (a, b) => a.newCount != b.newCount,
                  builder: (context, inbox) {
                    final newCount = inbox.newCount;
                    return Scaffold(
                      backgroundColor: AppColors.canvas,
                      body: Stack(children: [
                        Padding(
                          padding: EdgeInsets.only(
                              left: rail ? AppSpacing.sidebarWidthCollapsed : 0),
                          child: Column(children: [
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
                            // On a phone the floating bottom bar sits over the page: keep the last card reachable above it.
                            child: Padding(
                                padding: EdgeInsets.only(
                                    bottom: compact && !rail ? 84 : 0),
                                child: AnimatedSwitcher(
                                  // The page builds in: transparent first, then it rises and settles while its blocks stagger in.
                                  duration:
                                      MediaQuery.disableAnimationsOf(context)
                                          ? Duration.zero
                                          : AppMotion.slow,
                                  // The old page leaves at once: two pages are never layered while one fades in.
                                  reverseDuration: Duration.zero,
                                  switchInCurve: AppMotion.emphasized,
                                  switchOutCurve: Curves.easeIn,
                                  transitionBuilder: (child, a) =>
                                      FadeTransition(
                                          opacity: a,
                                          child: SlideTransition(
                                              position: Tween<Offset>(
                                                      begin: const Offset(
                                                          0, 0.025),
                                                      end: Offset.zero)
                                                  .animate(a),
                                              child: child)),
                                  child: KeyedSubtree(
                                      key: ValueKey(loc.split('?').first),
                                      child: widget.child),
                                )),
                          ),
                          ]),
                        ),
                        if (rail)
                          Positioned(
                            left: 12,
                            top: 0,
                            bottom: 0,
                            child: Center(
                              child: _NavRail(
                                primary: _primary,
                                selected: selected >= 0 && selected < 5
                                    ? selected
                                    : 5,
                                newCount: newCount,
                                onSelect: (i) => i < 5
                                    ? context.go(_primary[i].path)
                                    : _openMore(context),
                              ),
                            ),
                          ),
                        Positioned(
                          top: compact ? 10 : 18,
                          left: (compact ? 10 : 24) +
                              (rail ? AppSpacing.sidebarWidthCollapsed : 0),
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
                        if (compact && !rail)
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
                                          badge: d.path == '/inbox'
                                              ? newCount
                                              : 0),
                                    // Team, Reports and every other page live behind "More" on a phone.
                                    const PillNavItem(
                                        'More', AppIcons.moreApps),
                                  ],
                                  selected: selected >= 0 && selected < 5
                                      ? selected
                                      : 5,
                                  onSelect: (i) => i < 5
                                      ? context.go(_primary[i].path)
                                      : _openMore(context),
                                ),
                              ),
                            ),
                          ),
                      ]),
                    );
                  },
                );
              }),
            );
          },
        );
      },
    );
  }
}

/// The landscape counterpart of the bottom pill bar: the same five
/// primary destinations plus More, stacked in a floating capsule on the
/// left edge. Shown only on short, wide viewports (see
/// [AppBreakpoints.isShortWide]), where vertical space is the scarce
/// dimension. Visual language mirrors PillNav: panel surface, pill
/// radius, floating shadow, ink indicator behind the active icon.
class _NavRail extends StatelessWidget {
  final List<_Dest> primary;
  final int selected;
  final int newCount;
  final ValueChanged<int> onSelect;

  const _NavRail({
    required this.primary,
    required this.selected,
    required this.newCount,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    final dests = primary.take(5).toList();
    return Container(
      key: const Key('nav-rail'),
      padding: const EdgeInsets.all(5),
      decoration: BoxDecoration(
          color: AppColors.panel,
          borderRadius: AppRadius.pillAll,
          boxShadow: AppShadows.floating),
      child: Column(mainAxisSize: MainAxisSize.min, children: [
        for (var i = 0; i < dests.length; i++)
          _RailButton(
            label: dests[i].label,
            icon: dests[i].icon,
            badge: dests[i].path == '/inbox' ? newCount : 0,
            active: i == selected,
            onTap: () => onSelect(i),
          ),
        _RailButton(
          label: 'More',
          icon: AppIcons.moreApps,
          badge: 0,
          active: selected == 5,
          onTap: () => onSelect(5),
        ),
      ]),
    );
  }
}

class _RailButton extends StatelessWidget {
  final String label;
  final IconData icon;
  final int badge;
  final bool active;
  final VoidCallback onTap;

  const _RailButton({
    required this.label,
    required this.icon,
    required this.badge,
    required this.active,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final fg = active ? AppColors.pillActiveFg : AppColors.textSecondary;
    return Semantics(
      button: true,
      selected: active,
      label: label,
      child: Tooltip(
        message: label,
        child: PressScale(
          scale: 0.94,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            child: Container(
              width: 40,
              height: 40,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                  color: active ? AppColors.pillActiveBg : AppColors.transparent,
                  borderRadius: AppRadius.pillAll),
              child: Stack(clipBehavior: Clip.none, children: [
                Icon(icon, size: 16, color: fg),
                if (badge > 0)
                  Positioned(
                    top: -6,
                    right: -10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 5, vertical: 1),
                      decoration: BoxDecoration(
                          color: active ? AppColors.onInk : AppColors.ink,
                          borderRadius: AppRadius.pillAll),
                      child: Text('$badge',
                          style: TextStyle(
                              fontSize: 9,
                              fontWeight: FontWeight.w700,
                              color: active
                                  ? AppColors.ink
                                  : AppColors.onInk)),
                    ),
                  ),
              ]),
            ),
          ),
        ),
      ),
    );
  }
}
