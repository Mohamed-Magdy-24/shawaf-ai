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
import '../../features/cameras/presentation/cubit/camera_stream_cubit.dart';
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
    context.read<CameraStreamCubit>().loadCameras(state.selectedSite.id);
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
        icon: Icons.badge_outlined,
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
    _Dest('Zones & Doors', Icons.map_outlined, '/zones-v2'),
    _Dest('Safety Rules', Icons.health_and_safety_outlined,
        '/settings?tab=detection'),
    _Dest('Heatmap and Gates', Icons.blur_on_outlined,
        '/analytics?section=heatmap'),
    _Dest('Response and Uptime', Icons.timer_outlined,
        '/analytics?section=response'),
    _Dest('Diagnostics', Icons.monitor_heart_outlined, '/diagnostics'),
    _Dest('Audit Trail', Icons.history_edu_outlined, '/audit'),
    _Dest('Production', Icons.factory_outlined, '/production'),
    _Dest('Security', Icons.shield_outlined, '/security'),
    _Dest('Model Learning', Icons.psychology_outlined, '/learning'),
    _Dest('Settings', Icons.settings_outlined, '/settings'),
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
    return context.read<AlertInboxCubit>().state.visibleAlerts;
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
        if (isAdminUser(context))
          PaletteEntry(
              'Create account',
              'Action',
              Icons.person_add_alt_outlined,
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
                // The badge listens to the inbox itself: it must fall the moment a violation is removed.
                return BlocBuilder<AlertInboxCubit, AlertInboxState>(
                  buildWhen: (a, b) => a.newCount != b.newCount,
                  builder: (context, inbox) {
                    final newCount = inbox.newCount;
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
                            // On a phone the floating bottom bar sits over the page: keep the last card reachable above it.
                            child: Padding(
                                padding:
                                    EdgeInsets.only(bottom: compact ? 84 : 0),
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
                                          badge: d.path == '/inbox'
                                              ? newCount
                                              : 0),
                                    // Team, Reports and every other page live behind "More" on a phone.
                                    const PillNavItem(
                                        'More', Icons.apps_rounded),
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
