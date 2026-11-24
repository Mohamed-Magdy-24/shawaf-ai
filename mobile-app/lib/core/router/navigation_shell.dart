import 'dart:async';
import 'package:flutter/material.dart';
import '../platform/alert_sound.dart';
import '../../models/models.dart';
import '../widgets/refresh_icon_button.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import '../theme/app_typography.dart';
import '../widgets/degraded_banner.dart';
import '../../cubits/connectivity_cubit.dart';
import '../../features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../features/auth/presentation/cubit/auth_cubit.dart';
import '../../features/cameras/presentation/cubit/camera_stream_cubit.dart';
import '../../features/employees/presentation/cubit/employee_cubit.dart';
import '../../features/sites/presentation/cubit/site_cubit.dart';
import '../../features/sites/presentation/widgets/site_error_view.dart';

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
    final what = first.eventType.replaceAll('_', ' ').toLowerCase();
    final cam = first.cameraName ?? first.cameraId;
    final text = events.length == 1
        ? 'New violation: $what on $cam'
        : '${events.length} new violations (latest: $what on $cam)';
    final messenger = ScaffoldMessenger.of(context);
    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(SnackBar(
      key: const Key('new-violation-toast'),
      content: Text(text),
      backgroundColor: AppColors.crimson,
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: 'VIEW',
        textColor: Colors.white,
        onPressed: () => context.push('/alerts/${first.id}', extra: first),
      ),
    ));
  }

  int _calculateSelectedIndex(BuildContext context) {
    final location = GoRouterState.of(context).uri.toString();
    if (location == '/overview') return 0;
    if (location.startsWith('/live-control')) return 1;
    if (location.startsWith('/camera-wall')) return 2;
    if (location.startsWith('/inbox') || location.startsWith('/alerts'))
      return 3;
    if (location == '/employees') return 4;
    if (location.startsWith('/employees/presence')) return 5;
    if (location.startsWith('/cameras')) return 6;
    if (location.startsWith('/nvrs')) return 7;
    if (location.startsWith('/sites')) return 8;
    if (location.startsWith('/zones')) return 9;
    if (location.startsWith('/analytics')) return 10;
    if (location.startsWith('/diagnostics')) return 11;
    if (location.startsWith('/audit')) return 12;
    if (location.startsWith('/settings')) return 13;
    if (location.startsWith('/security')) return 14;
    return 0;
  }

  void _onNavigate(int index, BuildContext context) {
    switch (index) {
      case 0:
        context.go('/overview');
        break;
      case 1:
        context.go('/live-control');
        break;
      case 2:
        context.go('/camera-wall');
        break;
      case 3:
        context.go('/inbox');
        break;
      case 4:
        context.go('/employees');
        break;
      case 5:
        context.go('/employees/presence');
        break;
      case 6:
        context.go('/cameras');
        break;
      case 7:
        context.go('/nvrs');
        break;
      case 8:
        context.go('/sites');
        break;
      case 9:
        context.go('/zones');
        break;
      case 10:
        context.go('/analytics');
        break;
      case 11:
        context.go('/diagnostics');
        break;
      case 12:
        context.go('/audit');
        break;
      case 13:
        context.go('/settings');
        break;
      case 14:
        context.go('/security');
        break;
    }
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

  @override
  Widget build(BuildContext context) {
    final selectedIndex = _calculateSelectedIndex(context);

    return BlocConsumer<SiteCubit, SiteState>(
      listener: (context, state) {
        if (state is SiteLoaded) _loadSite(state);
      },
      builder: (context, siteState) {
        final activeSiteCode =
            siteState is SiteLoaded ? siteState.selectedSite.code : '';

        return BlocBuilder<ConnectivityCubit, ConnectivityState>(
          builder: (context, connState) {
            final isOffline = connState is ConnectivityOffline;

            return LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 768;

                return Scaffold(
                  backgroundColor: AppColors.canvas,
                  body: Column(
                    children: [
                      if (isOffline)
                        DegradedBanner(
                          message:
                              'EDGE UNREACHABLE: Daemon link lost. Operating on local cache. RLS enforced.',
                          isOffline: true,
                          onRetry: () =>
                              context.read<ConnectivityCubit>().setOnline(),
                        ),
                      if (isWide)
                        _buildCompactTopNav(context, selectedIndex,
                            activeSiteCode, isOffline, siteState)
                      else
                        _buildMobileHeader(
                            context, activeSiteCode, isOffline, siteState),
                      Expanded(child: widget.child),
                    ],
                  ),
                  bottomNavigationBar: isWide
                      ? null
                      : BottomNavigationBar(
                          currentIndex: selectedIndex.clamp(0, 4),
                          onTap: (idx) {
                            if (idx == 0) context.go('/overview');
                            if (idx == 1) context.go('/inbox');
                            if (idx == 2) context.go('/cameras');
                            if (idx == 3) context.go('/employees');
                            if (idx == 4) context.go('/security');
                          },
                          type: BottomNavigationBarType.fixed,
                          backgroundColor: AppColors.surface,
                          selectedItemColor: AppColors.primary,
                          unselectedItemColor: AppColors.textMuted,
                          elevation: 0,
                          selectedLabelStyle: AppTypography.labelSmall
                              .copyWith(fontWeight: FontWeight.bold),
                          unselectedLabelStyle: AppTypography.labelSmall,
                          items: const [
                            BottomNavigationBarItem(
                                icon: Icon(Icons.dashboard_outlined),
                                label: 'Overview'),
                            BottomNavigationBarItem(
                                icon: Icon(Icons.notifications_active_outlined),
                                label: 'Alerts'),
                            BottomNavigationBarItem(
                                icon: Icon(Icons.videocam_outlined),
                                label: 'Cameras'),
                            BottomNavigationBarItem(
                                icon: Icon(Icons.people_alt_outlined),
                                label: 'Staff'),
                            BottomNavigationBarItem(
                                icon: Icon(Icons.shield_outlined),
                                label: 'Security'),
                          ],
                        ),
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _buildCompactTopNav(
    BuildContext context,
    int selectedIndex,
    String activeSiteCode,
    bool isOffline,
    SiteState siteState,
  ) {
    final alertState = context.watch<AlertInboxCubit>().state;
    int alertCount = 0;
    if (alertState is AlertInboxLoaded) {
      alertCount =
          alertState.alerts.where((a) => a.state.toUpperCase() == 'NEW').length;
    } else if (alertState is AlertInboxDegradedOffline) {
      alertCount = alertState.cachedAlerts
          .where((a) => a.state.toUpperCase() == 'NEW')
          .length;
    }

    return Container(
      height: AppSpacing.topBarHeight,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border:
            Border(bottom: BorderSide(color: AppColors.borderline, width: 1.0)),
        boxShadow: [
          BoxShadow(
            color: AppColors.shadowFaint,
            blurRadius: 6,
            offset: Offset(0, 1),
          ),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          // Left: Brand + Site pills
          Row(
            children: [
              const Text(
                'SHAWAF AI',
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 14,
                  fontWeight: FontWeight.bold,
                  letterSpacing: -0.2,
                  color: AppColors.textPrimary,
                ),
              ),
              AppSpacing.hGap16,
              Container(
                width: 1,
                height: 18,
                color: AppColors.borderline,
              ),
              AppSpacing.hGap16,
              // Active Site Switcher Pills
              Container(
                padding: const EdgeInsets.all(2),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Sites come from the database, never a hard-coded list.
                    if (siteState is SiteLoaded)
                      for (final site in siteState.sites)
                        _buildSitePill(context, site.code,
                            site.code == activeSiteCode, siteState),
                    if (siteState is SiteLoaded &&
                        context.watch<AuthCubit>().state is AuthAuthenticated &&
                        (context.watch<AuthCubit>().state as AuthAuthenticated)
                                .role ==
                            'admin')
                      Tooltip(
                        message: 'Add a site (factory)',
                        child: InkWell(
                          key: const Key('add-site-pill'),
                          borderRadius: AppSpacing.roundedFull,
                          onTap: () => showDialog<void>(
                            context: context,
                            builder: (dialogContext) => Dialog(
                              child: CreateSiteForm(
                                title: 'Add a site',
                                onCreated: () => Navigator.of(dialogContext).pop(),
                              ),
                            ),
                          ),
                          child: const Padding(
                            padding:
                                EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                            child: Icon(Icons.add,
                                size: 14, color: AppColors.textSecondary),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),

          // Center: Pill Navigation Tabs
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  _buildNavPill(context, 0, 'Overview',
                      Icons.dashboard_outlined, selectedIndex == 0),
                  _buildNavPill(context, 1, 'Live Control',
                      Icons.smart_display_outlined, selectedIndex == 1),
                  _buildNavPill(context, 2, 'Camera Wall',
                      Icons.grid_view_outlined, selectedIndex == 2),
                  _buildNavPill(context, 3, 'Violations',
                      Icons.notifications_active_outlined, selectedIndex == 3,
                      badgeCount: alertCount),
                  _buildNavPill(context, 6, 'Cameras', Icons.videocam_outlined,
                      selectedIndex == 6),
                  _buildNavPill(context, 4, 'Staff', Icons.people_alt_outlined,
                      selectedIndex == 4),
                  _buildNavPill(context, 10, 'Analytics',
                      Icons.insights_outlined, selectedIndex == 10),
                  _buildNavPill(context, 11, 'Diagnostics',
                      Icons.monitor_heart_outlined, selectedIndex == 11),
                  _buildNavPill(context, 12, 'Audit',
                      Icons.history_edu_outlined, selectedIndex == 12),
                  _buildNavPill(context, 13, 'Accounts',
                      Icons.settings_outlined, selectedIndex == 13),
                  _buildNavPill(context, 14, 'Security', Icons.shield_outlined,
                      selectedIndex == 14),
                ],
              ),
            ),
          ),

          // Right: Search Shortcut + System Status + Operator Profile
          Row(
            children: [
              // Search shortcut pill
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: AppColors.canvas,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.search,
                        size: 13, color: AppColors.textMuted),
                    AppSpacing.hGap6,
                    Text(
                      'Search ⌘K',
                      style: AppTypography.labelSmall.copyWith(
                        fontSize: 10.5,
                        color: AppColors.textMuted,
                      ),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap12,
              // Live status pill
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color:
                      isOffline ? AppColors.sev1RedGlow : AppColors.successGlow,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(
                    color: isOffline
                        ? AppColors.sev1RedSoft
                        : AppColors.successSoft,
                  ),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: BoxDecoration(
                        color:
                            isOffline ? AppColors.sev1Red : AppColors.emerald,
                        shape: BoxShape.circle,
                      ),
                    ),
                    AppSpacing.hGap6,
                    Text(
                      isOffline ? 'OFFLINE' : 'ONLINE (3.6ms)',
                      style: AppTypography.tabularMonoSmall.copyWith(
                        color:
                            isOffline ? AppColors.sev1Red : AppColors.emerald,
                        fontWeight: FontWeight.bold,
                        fontSize: 9.5,
                      ),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap12,
              // Operator Profile
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: AppSpacing.roundedFull,
                  border: Border.all(color: AppColors.borderline),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 20,
                      height: 20,
                      decoration: const BoxDecoration(
                        color: AppColors.borderline,
                        shape: BoxShape.circle,
                      ),
                      alignment: Alignment.center,
                      child: const Text(
                        'U',
                        style: TextStyle(
                            fontSize: 8.5,
                            fontWeight: FontWeight.bold,
                            color: AppColors.textPrimary),
                      ),
                    ),
                    AppSpacing.hGap6,
                    const Text(
                      'ACCOUNT',
                      style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w600,
                          color: AppColors.textPrimary),
                    ),
                  ],
                ),
              ),
              AppSpacing.hGap6,
              RefreshIconButton(
                size: 16,
                color: AppColors.textMuted,
                tooltip: 'Refresh Sites & Cache',
                onRefresh: () async {
                  final keep = siteState is SiteLoaded
                      ? siteState.selectedSite.code
                      : null;
                  await context
                      .read<SiteCubit>()
                      .loadSites(preferredSiteCode: keep);
                  if (!context.mounted) return;
                  if (siteState is SiteLoaded) {
                    final id = siteState.selectedSite.id;
                    await Future.wait([
                      context.read<AlertInboxCubit>().loadAlerts(id),
                      context.read<CameraStreamCubit>().loadCameras(id),
                      context.read<EmployeeCubit>().load(id),
                    ]);
                  }
                },
              ),
              IconButton(
                icon: const Icon(Icons.logout,
                    size: 16, color: AppColors.textMuted),
                tooltip: 'Sign Out',
                onPressed: () {
                  context.read<AuthCubit>().logout();
                  context.go('/login');
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSitePill(
      BuildContext context, String code, bool isActive, SiteState siteState) {
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _switchSite(context, code, siteState),
        borderRadius: AppSpacing.roundedFull,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
          decoration: BoxDecoration(
            color: isActive ? AppColors.pillActiveBg : Colors.transparent,
            borderRadius: AppSpacing.roundedFull,
          ),
          child: Text(
            code,
            style: AppTypography.tabularMonoSmall.copyWith(
              color:
                  isActive ? AppColors.pillActiveFg : AppColors.textSecondary,
              fontWeight: FontWeight.bold,
              fontSize: 10.5,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildNavPill(
    BuildContext context,
    int index,
    String label,
    IconData icon,
    bool isSelected, {
    int? badgeCount,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2.0),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () => _onNavigate(index, context),
          borderRadius: AppSpacing.roundedFull,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            decoration: BoxDecoration(
              color: isSelected ? AppColors.pillActiveBg : Colors.transparent,
              borderRadius: AppSpacing.roundedFull,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 14,
                  color: isSelected
                      ? AppColors.pillActiveFg
                      : AppColors.textSecondary,
                ),
                AppSpacing.hGap6,
                Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'Inter',
                    fontSize: 11.5,
                    fontWeight:
                        isSelected ? FontWeight.w600 : FontWeight.normal,
                    color: isSelected
                        ? AppColors.pillActiveFg
                        : AppColors.textSecondary,
                  ),
                ),
                if (badgeCount != null && badgeCount > 0) ...[
                  AppSpacing.hGap6,
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: isSelected ? Colors.white : AppColors.sev1Red,
                      borderRadius: AppSpacing.roundedFull,
                    ),
                    child: Text(
                      '$badgeCount',
                      style: TextStyle(
                        fontSize: 9,
                        fontWeight: FontWeight.bold,
                        color: isSelected ? Colors.black : Colors.white,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildMobileHeader(
    BuildContext context,
    String activeSiteCode,
    bool isOffline,
    SiteState siteState,
  ) {
    return Container(
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      decoration: const BoxDecoration(
        color: AppColors.surface,
        border:
            Border(bottom: BorderSide(color: AppColors.borderline, width: 1.0)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              const Text(
                'SHAWAF AI',
                style: TextStyle(
                  fontFamily: 'Inter',
                  fontSize: 13,
                  fontWeight: FontWeight.bold,
                  color: AppColors.textPrimary,
                ),
              ),
              AppSpacing.hGap8,
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: const BoxDecoration(
                  color: AppColors.pillActiveBg,
                  borderRadius: AppSpacing.roundedFull,
                ),
                child: Text(
                  activeSiteCode,
                  style: AppTypography.tabularMonoSmall.copyWith(
                    color: AppColors.pillActiveFg,
                    fontWeight: FontWeight.bold,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
          ),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              color: isOffline ? AppColors.sev1Red : AppColors.emerald,
              shape: BoxShape.circle,
            ),
          ),
        ],
      ),
    );
  }
}
