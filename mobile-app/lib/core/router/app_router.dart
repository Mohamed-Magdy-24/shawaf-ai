import '../../features/alerts/presentation/pages/incident_page.dart';
import '../ui/deep_link.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../features/alerts/domain/repositories/alert_repository.dart';
import '../../features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import '../../features/cameras/presentation/cubit/camera_management_cubit.dart';
import '../../features/employees/presentation/cubit/employee_cubit.dart';
import '../../features/alerts/presentation/pages/violations_board_page.dart';
import '../../features/timeline/presentation/pages/timeline_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';
import '../di/service_locator.dart';
import '../../features/auth/domain/repositories/auth_repository.dart';
import '../../features/auth/presentation/pages/login_page.dart';
import '../../features/alerts/presentation/pages/alert_detail_page.dart';
import '../../features/cameras/presentation/pages/cameras_page.dart';
import '../../features/cameras/presentation/pages/add_camera_page.dart';
import '../../features/cameras/presentation/pages/camera_detail_page.dart';
import '../../features/employees/presentation/pages/employees_page.dart';
import '../../features/employees/presentation/pages/employee_import_page.dart';
import '../../features/employees/presentation/pages/employee_presence_page.dart';
import '../../features/employees/presentation/pages/employee_detail_page.dart';
import '../../features/overview/presentation/pages/overview_page.dart';
import '../../features/operations/presentation/pages/live_control_page.dart';
import '../../features/operations/presentation/pages/camera_wall_page.dart';
import '../../features/infrastructure/presentation/pages/nvr_management_page.dart';
import '../../features/infrastructure/presentation/pages/sites_facilities_page.dart';
import '../../features/infrastructure/presentation/pages/safety_zones_page.dart';
import '../../features/system/presentation/pages/ai_analytics_page.dart';
import '../../features/system/presentation/pages/system_diagnostics_page.dart';
import '../../features/system/presentation/pages/audit_trail_page.dart';
import '../../features/system/presentation/pages/settings_page.dart';
import '../../features/security/presentation/pages/security_page.dart';
import '../../features/learning/presentation/pages/learning_page.dart';
import '../../features/teaching/presentation/pages/teaching_page.dart';
import '../../features/teaching/presentation/cubit/teaching_cubit.dart';
import '../../features/assistant/presentation/pages/assistant_page.dart';
import '../../features/assistant/presentation/cubit/assistant_cubit.dart';
import '../../features/agent_chat/presentation/pages/agent_chat_page.dart';
import '../../features/agent_chat/presentation/cubit/agent_chat_cubit.dart';
import '../../features/production/presentation/pages/production_page.dart';
import '../../features/zones/presentation/pages/zones_page.dart';
import '../../features/zones/presentation/pages/zone_editor_page.dart';
import '../../features/zones/presentation/pages/door_editor_page.dart';
import '../../features/zones/presentation/pages/camera_calibration_page.dart';
import '../../features/persons/domain/entities/person.dart';
import '../../features/persons/presentation/pages/persons_page.dart';
import '../../features/persons/presentation/pages/person_form_page.dart';
import '../../features/persons/presentation/pages/person_detail_page.dart';
import '../../features/persons/presentation/pages/person_reports_page.dart';
import '../../features/persons/presentation/pages/unknown_alerts_page.dart';
import '../../features/persons/presentation/pages/person_track_page.dart';
import '../../features/persons/domain/entities/person_role.dart';
import '../../features/persons/presentation/pages/roles_page.dart';
import '../../features/persons/presentation/pages/role_matrix_page.dart';
import '../../models/models.dart';
import 'navigation_shell.dart';

final GlobalKey<NavigatorState> rootNavigatorKey = GlobalKey<NavigatorState>();
final GlobalKey<NavigatorState> shellNavigatorKey = GlobalKey<NavigatorState>();

final GoRouter appRouter = GoRouter(
  navigatorKey: rootNavigatorKey,
  initialLocation: '/overview',
  redirect: (BuildContext context, GoRouterState state) {
    String? token;
    if (sl.isRegistered<IAuthRepository>()) {
      token = sl<IAuthRepository>().currentToken;
    }
    final isAuthenticated = token != null && token.isNotEmpty;
    final isLoggingIn = state.matchedLocation == '/login';

    if (!isAuthenticated && !isLoggingIn) {
      return '/login';
    }
    if (isAuthenticated && isLoggingIn) {
      return '/overview';
    }
    return null;
  },
  routes: [
    GoRoute(
      path: '/login',
      builder: (context, state) => LoginPage(),
    ),
    ShellRoute(
      navigatorKey: shellNavigatorKey,
      builder: (context, state, child) {
        return NavigationShell(child: child);
      },
      routes: [
        // Operations
        GoRoute(
          path: '/overview',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: OverviewPage()),
        ),
        GoRoute(
          path: '/timeline',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: TimelinePage()),
        ),
        GoRoute(
          path: '/live-control',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: LiveControlRoomPage()),
        ),
        GoRoute(
          path: '/camera-wall',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: CameraWallPage()),
        ),
        GoRoute(
          path: '/inbox',
          pageBuilder: (context, state) =>
              NoTransitionPage(child: ViolationsPage(date: _validDay(state.uri.queryParameters['date']))),
        ),
        GoRoute(
          path: '/employees',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: EmployeesPage()),
        ),
        GoRoute(
          path: '/employees/presence',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: EmployeePresencePage()),
        ),
        GoRoute(
          path: '/persons',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: PersonsPage()),
        ),
        GoRoute(
          path: '/persons-roles',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: RolesPage()),
        ),
        GoRoute(
          path: '/persons/unknown',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: UnknownAlertsPage()),
        ),
        GoRoute(
          path: '/persons/reports',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: PersonReportsPage()),
        ),

        // Infrastructure
        GoRoute(
          path: '/cameras',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: CamerasPage()),
        ),
        GoRoute(
          path: '/nvrs',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: NvrManagementPage()),
        ),
        GoRoute(
          path: '/sites',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: SitesFacilitiesPage()),
        ),
        GoRoute(
          path: '/zones',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: SafetyZonesPage()),
        ),
        GoRoute(
          path: '/zones-v2',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: ZonesPage()),
        ),
        GoRoute(
          path: '/zones-v2/zone/new',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: ZoneEditorPage()),
        ),
        GoRoute(
          path: '/zones-v2/zone/:id',
          pageBuilder: (context, state) => NoTransitionPage(
              child: ZoneEditorPage(zoneId: state.pathParameters['id'])),
        ),
        GoRoute(
          path: '/zones-v2/door/new',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: DoorEditorPage()),
        ),
        GoRoute(
          path: '/zones-v2/door/:id',
          pageBuilder: (context, state) => NoTransitionPage(
              child: DoorEditorPage(doorId: state.pathParameters['id'])),
        ),
        GoRoute(
          path: '/zones-v2/calibration/:cameraId',
          pageBuilder: (context, state) => NoTransitionPage(
              child: CameraCalibrationPage(
                  cameraId: state.pathParameters['cameraId'] ?? '',
                  siteId: state.uri.queryParameters['site'] ?? '',
                  cameraName: state.uri.queryParameters['name'] ?? '')),
        ),

        // Intelligence & System
        GoRoute(
          path: '/analytics',
          pageBuilder: (context, state) =>
              NoTransitionPage(child: AiAnalyticsPage(initialSection: state.uri.queryParameters['section'])),
        ),
        GoRoute(
          path: '/diagnostics',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: SystemDiagnosticsPage()),
        ),
        GoRoute(
          path: '/audit',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: AuditTrailPage()),
        ),
        GoRoute(
          path: '/settings',
          pageBuilder: (context, state) =>
              NoTransitionPage(child: SettingsPage(key: ValueKey(state.uri.toString()), initialTab: state.uri.queryParameters['tab'], openCreate: state.uri.queryParameters['new'] == '1')),
        ),
        GoRoute(
          path: '/security',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: SecurityPage()),
        ),
        GoRoute(
          path: '/learning',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: LearningPage()),
        ),
        GoRoute(
          path: '/teaching',
          pageBuilder: (context, state) => NoTransitionPage(
              child: BlocProvider(
                  create: (_) => sl<TeachingCubit>(),
                  child: const TeachingPage())),
        ),
        GoRoute(
          path: '/assistant',
          pageBuilder: (context, state) => NoTransitionPage(
              child: BlocProvider(
                  create: (_) => sl<AssistantCubit>(),
                  child: const AssistantPage())),
        ),
        GoRoute(
          path: '/agent',
          pageBuilder: (context, state) => NoTransitionPage(
              child: BlocProvider(
                  create: (_) => sl<AgentChatCubit>(),
                  child: const AgentChatPage())),
        ),
        GoRoute(
          path: '/production',
          pageBuilder: (context, state) =>
              const NoTransitionPage(child: ProductionPage()),
        ),
      ],
    ),
    // Contextual and Detail Routes
    GoRoute(
      path: '/employees/import',
      builder: (context, state) => const EmployeeImportPage(),
    ),
    GoRoute(
      path: '/persons/new',
      builder: (context, state) => const PersonFormPage(),
    ),
    GoRoute(
      path: '/persons/:id/edit',
      builder: (context, state) => PersonFormPage(
        personId: state.pathParameters['id'] ?? '',
        existing: state.extra as Person?,
      ),
    ),
    GoRoute(
      path: '/persons/:id/track',
      builder: (context, state) => PersonTrackPage(
        personId: state.pathParameters['id'] ?? '',
        seed: state.extra as Person?,
      ),
    ),
    GoRoute(
      path: '/persons-roles/:id',
      builder: (context, state) => RoleMatrixPage(
        roleId: state.pathParameters['id'] ?? '',
        seed: state.extra as PersonRole?,
      ),
    ),
    GoRoute(
      path: '/persons/:id',
      builder: (context, state) => PersonDetailPage(
        personId: state.pathParameters['id'] ?? '',
        seed: state.extra as Person?,
      ),
    ),
    GoRoute(
      path: '/incident/:site/:id',
      builder: (context, state) => IncidentPage(
        siteId: state.pathParameters['site'] ?? '',
        incidentId: state.pathParameters['id'] ?? '',
      ),
    ),
    GoRoute(
      path: '/alerts/:id',
      builder: (context, state) {
        final id = state.pathParameters['id'] ?? '';
        return DeepLinkScope<AlertInboxCubit>(
          child: DeepLink<SurveillanceEvent>(
            extra: state.extra as SurveillanceEvent?,
            fromState: (c) {
              final st = c.read<AlertInboxCubit>().state;
              final list = st is AlertInboxLoaded
                  ? st.alerts
                  : const <SurveillanceEvent>[];
              for (final e in list) {
                if (e.id == id) return e;
              }
              return null;
            },
            fetch: (c) => sl<IAlertRepository>().getAlert(id),
            stillLoading: (_) => false,
            notFoundTitle: 'Incident not found',
            builder: (e) => AlertDetailPage(event: e),
          ),
        );
      },
    ),
    GoRoute(
      path: '/cameras/add',
      builder: (context, state) => const AddCameraPage(),
    ),
    GoRoute(
      path: '/cameras/:id',
      builder: (context, state) {
        final id = state.pathParameters['id'] ?? '';
        return DeepLinkScope<CameraManagementCubit>(
          child: DeepLink<Camera>(
            extra: state.extra as Camera?,
            fromState: (c) {
              final st = c.read<CameraManagementCubit>().state;
              final list =
                  st is CameraManagementLoaded ? st.cameras : const <Camera>[];
              for (final cam in list) {
                if (cam.id == id) return cam;
              }
              return null;
            },
            stillLoading: (c) {
              final st = c.read<CameraManagementCubit>().state;
              return st is CameraManagementInitial || st is CameraManagementLoading;
            },
            notFoundTitle: 'Camera not found',
            builder: (cam) => CameraDetailPage(camera: cam),
          ),
        );
      },
    ),
    GoRoute(
      path: '/employees/:id',
      builder: (context, state) {
        final id = state.pathParameters['id'] ?? '';
        return DeepLinkScope<EmployeeCubit>(
          child: DeepLink<Employee>(
            extra: state.extra as Employee?,
            fromState: (c) {
              final st = c.read<EmployeeCubit>().state;
              final list =
                  st is EmployeeLoaded ? st.employees : const <Employee>[];
              for (final e in list) {
                if (e.id == id) return e;
              }
              return null;
            },
            stillLoading: (c) {
              final st = c.read<EmployeeCubit>().state;
              return st is EmployeeInitial || st is EmployeeLoading;
            },
            notFoundTitle: 'Person not found',
            builder: (e) => EmployeeDetailPage(employee: e),
          ),
        );
      },
    ),
  ],
);

/// Only a real yyyy-MM-dd date reaches the Violations page.
String? _validDay(String? v) => v != null && RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(v) && DateTime.tryParse(v) != null ? v : null;
