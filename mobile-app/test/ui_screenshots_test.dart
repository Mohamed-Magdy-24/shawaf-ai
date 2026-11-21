import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

import 'package:shawaf_ai_mobile/core/theme/app_colors.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:shawaf_ai_mobile/repositories/surveillance_repository.dart';
import 'package:shawaf_ai_mobile/cubits/connectivity_cubit.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_stream_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_management_cubit.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/cubit/employee_cubit.dart';

import 'package:shawaf_ai_mobile/features/auth/presentation/pages/login_page.dart';
import 'package:shawaf_ai_mobile/features/overview/presentation/pages/overview_page.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/pages/live_control_page.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/pages/camera_wall_page.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/inbox_page.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/alert_detail_page.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/cameras_page.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/camera_detail_page.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/add_camera_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employees_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_detail_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_presence_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_import_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/nvr_management_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/sites_facilities_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/safety_zones_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/ai_analytics_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/system_diagnostics_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/audit_trail_page.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/pages/security_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/settings_page.dart';

import 'cubits_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final testSites = const [
    Site(id: '11111111-1111-1111-1111-111111111111', code: 'BNF', name: 'BNF Facility', timezone: 'Africa/Cairo', isActive: true),
    Site(id: '22222222-2222-2222-2222-222222222222', code: 'RNF', name: 'RNF Facility', timezone: 'Africa/Cairo', isActive: true),
  ];

  final testCameras = const [
    Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'North Gate High-Def Camera',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
      rtspUrl: 'rtsp://mediamtx:8554/bnf_cam_01',
    ),
    Camera(
      id: 'bnf_cam_02',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'Perimeter Fence South',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 14.8,
      rtspUrl: 'rtsp://mediamtx:8554/bnf_cam_02',
    ),
  ];

  final testAlerts = [
    SurveillanceEvent(
      id: 'evt-001',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'ZONE_INTRUSION',
      severity: 'SEV1',
      state: 'NEW',
      confidence: 0.98,
      trackId: 101,
      occurredAt: DateTime.parse('2026-11-22T00:30:00Z'),
      metadata: const {'zone_name': 'Hazard Zone North'},
    ),
    SurveillanceEvent(
      id: 'evt-002',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_02',
      zoneId: 'bnf_zone_02',
      eventType: 'PPE_VIOLATION',
      severity: 'SEV2',
      state: 'ACKNOWLEDGED',
      confidence: 0.94,
      trackId: 102,
      occurredAt: DateTime.parse('2026-11-22T01:00:00Z'),
      metadata: const {'zone_name': 'Loading Dock B', 'missing': 'HELMET'},
    ),
  ];

  final List<Employee> testEmployees = const [
    Employee(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-1042',
      fullName: 'Ahmed Hassan',
      department: 'Logistics',
      isActive: true,
      sourceType: 'IMPORT',
    ),
    Employee(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-2089',
      fullName: 'Tarek Mahmoud',
      department: 'Safety & Security',
      isActive: true,
      sourceType: 'MANUAL',
    ),
  ];

  Widget buildHarness({
    required Widget child,
    required FakeSurveillanceRepository repo,
    required GlobalKey repaintKey,
  }) {
    return MultiRepositoryProvider(
      providers: [
        RepositoryProvider<SurveillanceRepository>.value(value: repo),
      ],
      child: MultiBlocProvider(
        providers: [
          BlocProvider<AuthCubit>(
            create: (_) => AuthCubit(repository: repo)
              ..emit(const AuthAuthenticated(username: 'operator_sec', role: 'security_manager', token: 'jwt.token.valid')),
          ),
          BlocProvider<SiteCubit>(
            create: (_) => SiteCubit(repository: repo)
              ..emit(SiteLoaded(sites: testSites, selectedSite: testSites[0])),
          ),
          BlocProvider<AlertInboxCubit>(
            create: (_) => AlertInboxCubit(repository: repo)
              ..emit(AlertInboxLoaded(testAlerts)),
          ),
          BlocProvider<CameraStreamCubit>(
            create: (_) => CameraStreamCubit(repository: repo)
              ..emit(CameraStreamLoaded(testCameras)),
          ),
          BlocProvider<CameraManagementCubit>(
            create: (_) => CameraManagementCubit(repository: repo)
              ..emit(CameraManagementLoaded(cameras: testCameras, nvrs: const [])),
          ),
          BlocProvider<EmployeeCubit>(
            create: (_) => EmployeeCubit(repository: repo)
              ..emit(EmployeeLoaded(employees: testEmployees, presence: const [])),
          ),
          BlocProvider<ConnectivityCubit>(
            create: (_) => ConnectivityCubit(),
          ),
        ],
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: AppTheme.darkTheme,
          home: Scaffold(
            backgroundColor: AppColors.canvas,
            body: RepaintBoundary(
              key: repaintKey,
              child: child,
            ),
          ),
        ),
      ),
    );
  }

  Future<void> captureScreenshot(
    WidgetTester tester,
    GlobalKey key,
    String fileName,
  ) async {
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData!.buffer.asUint8List();
      final outDir = Directory('../evidence/ui');
      if (!outDir.existsSync()) {
        outDir.createSync(recursive: true);
      }
      File('../evidence/ui/$fileName').writeAsBytesSync(bytes);
    });
  }

  group('UI Screenshot Suite - Work Order 5 Evidence Generation', () {
    late FakeSurveillanceRepository fakeRepo;

    setUp(() {
      fakeRepo = FakeSurveillanceRepository();
    });

    testWidgets('Generate high-fidelity UI screenshots for all routes', (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 900));

      final routes = <String, Widget>{
        '01_login.png': LoginPage(),
        '02_overview.png': const OverviewPage(),
        '03_live_control.png': const LiveControlRoomPage(),
        '04_camera_wall.png': const CameraWallPage(),
        '05_alert_inbox.png': const InboxPage(),
        '06_alert_detail.png': AlertDetailPage(event: testAlerts[0]),
        '07_cameras_list.png': const CamerasPage(),
        '08_camera_detail.png': CameraDetailPage(camera: testCameras[0]),
        '09_add_camera.png': const AddCameraPage(),
        '10_employees.png': const EmployeesPage(),
        '11_employee_detail.png': EmployeeDetailPage(employee: testEmployees[0]),
        '12_employee_presence.png': const EmployeePresencePage(),
        '13_employee_import.png': const EmployeeImportPage(),
        '14_nvr_management.png': const NvrManagementPage(),
        '15_sites_facilities.png': const SitesFacilitiesPage(),
        '16_safety_zones.png': const SafetyZonesPage(),
        '17_ai_analytics.png': const AiAnalyticsPage(),
        '18_system_diagnostics.png': const SystemDiagnosticsPage(),
        '19_audit_trail.png': const AuditTrailPage(),
        '20_security_compliance.png': const SecurityPage(),
        '21_settings.png': const SettingsPage(),
      };

      for (final entry in routes.entries) {
        final key = GlobalKey();
        await tester.pumpWidget(
          buildHarness(
            child: entry.value,
            repo: fakeRepo,
            repaintKey: key,
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        await captureScreenshot(tester, key, entry.key);
        expect(File('../evidence/ui/${entry.key}').existsSync(), isTrue);
      }
    });
  });
}
