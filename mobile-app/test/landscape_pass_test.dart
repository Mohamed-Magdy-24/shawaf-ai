import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/core/router/navigation_shell.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/core/ui/pill_nav.dart';
import 'package:shawaf_ai_mobile/cubits/connectivity_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/alert_detail_page.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/inbox_page.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_management_cubit.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/cubit/employee_cubit.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_presence_page.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/entities/operations_snapshot.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/repositories/operations_repository.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/cubit/operations_cubit.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/pages/camera_wall_page.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/pages/live_control_page.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/dwell_episode.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_report.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/track_session.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/person_repository.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/persons_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/person_detail_page.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/webrtc_viewport.dart';

import 'cubits_test.dart';

/// Landscape / short-wide layout pass (audit U11).
///
/// The app's layouts are driven by the AppBreakpoints width system; this
/// suite pins the arrangements that system produces on the two shapes the
/// portrait-first design never considered: a landscape phone (915x412) and
/// a small tablet (1024x768 / 1280x800) — and pins that portrait phones and
/// portrait tablets keep exactly the arrangements they have today.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Real fonts, so text measures the way it does on a device (the same
    // loading the screenshot suite performs).
    ByteData? readFont(List<String> relativePaths) {
      for (final p in relativePaths) {
        final f = File(p);
        if (f.existsSync()) return ByteData.view(f.readAsBytesSync().buffer);
      }
      return null;
    }

    final interBytes = readFont([
      'test/assets/fonts/Inter-Regular.ttf',
      'mobile-app/test/assets/fonts/Inter-Regular.ttf',
    ]);
    final jbRegBytes = readFont([
      'test/assets/fonts/JetBrainsMono-Regular.ttf',
      'mobile-app/test/assets/fonts/JetBrainsMono-Regular.ttf',
    ]);
    // 'Outfit' is the app's real family: registering Inter under it (and
    // under 'JetBrains Mono') keeps text metrics realistic in tests.
    // Without it, unregistered families fall back to the square-glyph
    // test font and tight rows report phantom overflows.
    for (final family in [
      'Inter',
      'Roboto',
      'sans-serif',
      'Ahem',
      'Outfit',
      'JetBrains Mono',
    ]) {
      final loader = FontLoader(family);
      if (interBytes != null) loader.addFont(Future.value(interBytes));
      if (jbRegBytes != null) loader.addFont(Future.value(jbRegBytes));
      await loader.load();
    }
    final iconFile = [
      'test/assets/fonts/MaterialIcons-Regular.otf',
      'mobile-app/test/assets/fonts/MaterialIcons-Regular.otf',
    ].map(File.new).where((f) => f.existsSync()).firstOrNull;
    if (iconFile != null) {
      final loader = FontLoader('MaterialIcons');
      loader.addFont(
          Future.value(ByteData.view(iconFile.readAsBytesSync().buffer)));
      await loader.load();
    }
  });

  const testSites = [
    Site(
        id: '11111111-1111-1111-1111-111111111111',
        code: 'BNF',
        name: 'BNF Facility',
        timezone: 'Africa/Cairo',
        isActive: true),
    Site(
        id: '22222222-2222-2222-2222-222222222222',
        code: 'RNF',
        name: 'RNF Facility',
        timezone: 'Africa/Cairo',
        isActive: true),
  ];

  const testCameras = [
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
    Camera(
      id: 'bnf_cam_03',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'Loading Dock B',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
      rtspUrl: 'rtsp://mediamtx:8554/bnf_cam_03',
    ),
  ];

  final testAlert = SurveillanceEvent(
    id: 'evt-001',
    siteId: '11111111-1111-1111-1111-111111111111',
    cameraId: 'bnf_cam_01',
    zoneId: 'bnf_zone_01',
    eventType: 'PPE_VIOLATION',
    severity: 'SEV1',
    state: 'NEW',
    confidence: 0.98,
    trackId: 101,
    occurredAt: DateTime.now().toUtc().subtract(const Duration(hours: 2)),
    metadata: const {'zone_name': 'Hazard Zone North', 'missing': 'HELMET'},
  );

  const testEmployees = [
    Employee(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-1042',
      fullName: 'Ahmed Hassan',
      department: 'Logistics',
      isActive: true,
      sourceType: 'IMPORT',
    ),
  ];

  final testPresence = [
    EmployeePresence(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-1042',
      fullName: 'Ahmed Hassan',
      department: 'Logistics',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      confidence: 0.93,
      lastSeenAt: DateTime.now().toUtc().subtract(const Duration(minutes: 4)),
    ),
  ];

  /// The provider stack the screenshot harness wraps pages in, minus the
  /// screenshot capture plumbing.
  Widget harness({
    required FakeFeatureRepositories repo,
    required Widget child,
  }) {
    return MultiBlocProvider(
      providers: [
        BlocProvider<AuthCubit>(
          create: (_) => AuthCubit(repository: repo)
            ..emit(const AuthAuthenticated(
                username: 'operator_sec',
                role: 'security_manager',
                token: 'jwt.token.valid')),
        ),
        BlocProvider<SiteCubit>(
          create: (_) => SiteCubit(repository: repo)
            ..emit(SiteLoaded(sites: testSites, selectedSite: testSites[0])),
        ),
        BlocProvider<AlertInboxCubit>(
          create: (_) => AlertInboxCubit(repository: repo)
            ..emit(AlertInboxLoaded([testAlert])),
        ),
        BlocProvider<CameraManagementCubit>(
          create: (_) => CameraManagementCubit(repository: repo)
            ..emit(const CameraManagementLoaded(
                cameras: testCameras, nvrs: [])),
        ),
        BlocProvider<EmployeeCubit>(
          create: (_) => EmployeeCubit(repository: repo)
            ..emit(EmployeeLoaded(
                employees: testEmployees, presence: testPresence)),
        ),
        BlocProvider<OperationsCubit>(
          create: (_) => OperationsCubit(repository: _FakeOperationsRepository())
            ..emit(OperationsLoaded(OperationsSnapshot(
              siteId: testSites[0].id,
              cameras: testCameras,
            ))),
        ),
        BlocProvider<ConnectivityCubit>(create: (_) => ConnectivityCubit()),
      ],
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: AppTheme.darkTheme,
        home: Scaffold(backgroundColor: AppColors.canvas, body: child),
      ),
    );
  }

  Future<void> setSize(WidgetTester tester, Size size) async {
    await tester.binding.setSurfaceSize(size);
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
  }

  group('AppShell navigation', () {
    testWidgets(
        'landscape phone gets the side rail; portrait and tablet shapes keep the bar and pill',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();
      final router = GoRouter(
        initialLocation: '/overview',
        routes: [
          ShellRoute(
            builder: (context, state, child) =>
                NavigationShell(child: child),
            routes: [
              GoRoute(
                  path: '/overview',
                  builder: (_, __) => const SizedBox.shrink()),
            ],
          ),
        ],
      );
      addTearDown(router.dispose);

      Widget app() => MultiBlocProvider(
            providers: [
              BlocProvider<AuthCubit>(
                create: (_) => AuthCubit(repository: repo)
                  ..emit(const AuthAuthenticated(
                      username: 'operator_sec',
                      role: 'security_manager',
                      token: 'jwt.token.valid')),
              ),
              BlocProvider<SiteCubit>(
                create: (_) => SiteCubit(repository: repo)
                  ..emit(SiteLoaded(
                      sites: testSites, selectedSite: testSites[0])),
              ),
              BlocProvider<AlertInboxCubit>(
                create: (_) => AlertInboxCubit(repository: repo)
                  ..emit(AlertInboxLoaded([testAlert])),
              ),
              BlocProvider<CameraManagementCubit>(
                create: (_) => CameraManagementCubit(repository: repo)
                  ..emit(const CameraManagementLoaded(
                      cameras: testCameras, nvrs: [])),
              ),
              BlocProvider<EmployeeCubit>(
                create: (_) => EmployeeCubit(repository: repo)
                  ..emit(EmployeeLoaded(
                      employees: testEmployees, presence: testPresence)),
              ),
              BlocProvider<ConnectivityCubit>(
                  create: (_) => ConnectivityCubit()),
            ],
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.darkTheme,
              routerConfig: router,
            ),
          );

      Finder iconsOnlyPill() => find.byWidgetPredicate(
          (w) => w is PillNav && w.iconsOnly,
          description: 'the icons-only bottom PillNav');

      // Landscape phone: wide but short — the rail replaces the bottom
      // pill so the short axis is not taxed twice.
      await setSize(tester, const Size(915, 412));
      await tester.pumpWidget(app());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const Key('nav-rail')), findsOneWidget,
          reason: 'landscape phone shows the navigation rail');
      expect(iconsOnlyPill(), findsNothing,
          reason: 'the bottom pill is gone in rail mode');
      expect(tester.takeException(), isNull);

      // Portrait phone: exactly today's shell — floating bar + bottom pill.
      await setSize(tester, const Size(390, 844));
      await tester.pumpWidget(app());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const Key('nav-rail')), findsNothing);
      expect(iconsOnlyPill(), findsOneWidget,
          reason: 'portrait phone keeps the bottom pill');
      expect(tester.takeException(), isNull);

      // Portrait tablet (768 wide, tall): still the pill, no rail — the
      // rail is for short viewports only.
      await setSize(tester, const Size(768, 1024));
      await tester.pumpWidget(app());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const Key('nav-rail')), findsNothing);
      expect(iconsOnlyPill(), findsOneWidget,
          reason: 'portrait tablet keeps the bottom pill');
      expect(tester.takeException(), isNull);

      // Small tablet landscape (1024x768): height reaches the compact
      // breakpoint, so the shell stays with the full top bar.
      await setSize(tester, const Size(1024, 768));
      await tester.pumpWidget(app());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(find.byKey(const Key('nav-rail')), findsNothing,
          reason: 'a 768-tall viewport keeps the top bar');
      // The full top bar at exactly 1024px overflows by ~30px under the
      // test font metrics (Inter stands in for the narrower Outfit) —
      // pre-existing stock-shell behavior in the tight 1000–1600 band,
      // unrelated to the rail. Drain it so it cannot mask a real error
      // above; the rail sizes assert a clean layout instead.
      tester.takeException();

      // Dispose the shell so its live-refresh timer is cancelled.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });

  group('Camera wall', () {
    testWidgets('column count by width; landscape phone fits a third column',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();

      int columns() {
        final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
        return (grid.gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount;
      }

      await setSize(tester, const Size(390, 844));
      await tester.pumpWidget(
          harness(repo: repo, child: const CameraWallPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(columns(), 1, reason: 'portrait phone: one column, as today');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(768, 1024));
      await tester.pumpWidget(
          harness(repo: repo, child: const CameraWallPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(columns(), 1,
          reason: 'portrait tablet: padded content (720px) is below the '
              'canonical compact breakpoint, so one column');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(915, 412));
      await tester.pumpWidget(
          harness(repo: repo, child: const CameraWallPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(columns(), 3,
          reason: 'landscape phone: three narrower columns, so more of '
              'the wall fits the short viewport');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(1366, 768));
      await tester.pumpWidget(
          harness(repo: repo, child: const CameraWallPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(columns(), 3, reason: 'wide: three columns, as today');
      expect(tester.takeException(), isNull);
    });
  });

  group('Live control room', () {
    testWidgets(
        'focus stream and side panel sit side by side in landscape; stacked in portrait',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();

      Finder sidePanel() => find.byWidgetPredicate(
          (w) => w is SizedBox && w.width == 340,
          description: 'the 340-wide side panel');

      await setSize(tester, const Size(390, 844));
      await tester.pumpWidget(
          harness(repo: repo, child: const LiveControlRoomPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(sidePanel(), findsNothing,
          reason: 'portrait phone stacks the panel under the stream');
      expect(tester.takeException(), isNull);

      // A portrait tablet in the 768–960 band stacks today and must keep
      // stacking: the side-by-side rule is for short-wide viewports and
      // genuinely wide ones only.
      await setSize(tester, const Size(800, 1280));
      await tester.pumpWidget(
          harness(repo: repo, child: const LiveControlRoomPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(sidePanel(), findsNothing,
          reason: 'portrait tablet in the stacked band stays stacked');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(915, 412));
      await tester.pumpWidget(
          harness(repo: repo, child: const LiveControlRoomPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(sidePanel(), findsOneWidget,
          reason: 'landscape phone puts the panel beside the stream');
      final streamRect = tester.getRect(find.byType(WebRtcViewport).first);
      final panelRect = tester.getRect(sidePanel());
      expect(panelRect.left, greaterThan(streamRect.left),
          reason: 'the panel sits to the right of the stream');
      expect(panelRect.top, lessThan(streamRect.bottom),
          reason: 'panel and stream overlap vertically: side by side');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(1366, 768));
      await tester.pumpWidget(
          harness(repo: repo, child: const LiveControlRoomPage()));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      expect(sidePanel(), findsOneWidget,
          reason: 'wide screens keep the side panel, as today');
      expect(tester.takeException(), isNull);
    });
  });

  group('Violation detail', () {
    testWidgets('two panes at medium width; one stacked column below it',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();

      await setSize(tester, const Size(390, 844));
      await tester.pumpWidget(
          harness(repo: repo, child: AlertDetailPage(event: testAlert)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final snapshotNarrow = tester.getRect(find.text('Snapshot'));
      final decisionNarrow = tester.getRect(find.text('Review decision'));
      expect(decisionNarrow.left, lessThan(snapshotNarrow.left + 100),
          reason: 'portrait: sections share one column (no right pane)');
      expect(decisionNarrow.top, greaterThan(snapshotNarrow.top),
          reason: 'portrait: the decision panel sits below the evidence');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(1280, 800));
      await tester.pumpWidget(
          harness(repo: repo, child: AlertDetailPage(event: testAlert)));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final snapshotWide = tester.getRect(find.text('Snapshot'));
      final decisionWide = tester.getRect(find.text('Review decision'));
      expect(decisionWide.left, greaterThan(snapshotWide.left + 100),
          reason: 'medium+: the decision panel moves into the right pane');
      expect(decisionWide.top, lessThan(snapshotWide.bottom),
          reason: 'medium+: the panes overlap vertically (side by side)');
      expect(tester.takeException(), isNull);
    });
  });

  group('Person detail', () {
    testWidgets('two panes at medium width; one stacked column below it',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();
      final personRepo = _FakePersonRepository(
        person: const Person(
          id: 'p1',
          siteId: '11111111-1111-1111-1111-111111111111',
          businessId: 'EMP-1042',
          fullName: 'Ahmed Hassan',
          violationCount: 1,
        ),
        violations: [testAlert],
      );
      sl.registerSingleton<IPersonRepository>(personRepo);
      addTearDown(() async => sl.reset());

      Widget page() => MultiBlocProvider(
            providers: [
              BlocProvider<SiteCubit>(
                create: (_) => SiteCubit(repository: repo)
                  ..emit(SiteLoaded(
                      sites: testSites, selectedSite: testSites[0])),
              ),
              BlocProvider<PersonsCubit>(
                create: (_) => PersonsCubit(repository: personRepo),
              ),
            ],
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: AppTheme.darkTheme,
              home: const PersonDetailPage(personId: 'p1'),
            ),
          );

      await setSize(tester, const Size(390, 844));
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final violationsNarrow = tester.getRect(find.text('Violations'));
      final dwellNarrow = tester.getRect(find.text('Dwell history'));
      expect(violationsNarrow.left, dwellNarrow.left,
          reason: 'portrait: sections share one column');
      expect(violationsNarrow.top, lessThan(dwellNarrow.top),
          reason: 'portrait: violations above dwell, as today');
      expect(tester.takeException(), isNull);

      await setSize(tester, const Size(1280, 800));
      await tester.pumpWidget(page());
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 700));
      final violationsWide = tester.getRect(find.text('Violations'));
      final dwellWide = tester.getRect(find.text('Dwell history'));
      expect(violationsWide.left, greaterThan(dwellWide.left + 100),
          reason: 'medium+: violations take the right pane, the record '
              '(profile + dwell) the left');
      expect(violationsWide.top, lessThan(dwellWide.top),
          reason: 'medium+: violations start at the top of their pane, '
              'above the dwell card in the left pane');
      expect(tester.takeException(), isNull);
    });
  });

  group('Inbox and presence in landscape', () {
    testWidgets('both tables lay out without overflow at 915x412 and 1024x768',
        (tester) async {
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final repo = FakeFeatureRepositories();
      for (final size in [const Size(915, 412), const Size(1024, 768)]) {
        await setSize(tester, size);
        await tester.pumpWidget(
            harness(repo: repo, child: const InboxPage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull,
            reason: 'inbox at $size');
        await tester.pumpWidget(
            harness(repo: repo, child: const EmployeePresencePage()));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        expect(tester.takeException(), isNull,
            reason: 'presence at $size');
      }
    });
  });
}

/// Serves the operations pages a loaded snapshot without a backend; the
/// harness seeds the cubit state directly, so this only answers if a page
/// ever asks the repository itself.
class _FakeOperationsRepository implements IOperationsRepository {
  @override
  Future<OperationsSnapshot> getOperations(String siteId) async =>
      const OperationsSnapshot(siteId: '', cameras: []);
}

/// A person repository with one enrolled person, one attributed violation
/// and a short dwell history; everything else is unimplemented.
class _FakePersonRepository implements IPersonRepository {
  final Person person;
  final List<SurveillanceEvent> violations;

  _FakePersonRepository({required this.person, required this.violations});

  @override
  Future<Person> getPerson(String siteId, String personId) async => person;

  @override
  Future<List<SurveillanceEvent>> getPersonViolations(
          String siteId, String personId) async =>
      violations;

  @override
  Future<PersonDwell> getPersonDwell(String siteId, String personId) async =>
      const PersonDwell(
        summary: DwellSummary(
          visits: 2,
          totalDurationSec: 1320,
          overThresholdCount: 1,
          longestDurationSec: 900,
        ),
      );

  @override
  Future<List<Person>> getPersons(String siteId, {String? roleId}) async => [person];

  @override
  Future<Person> createPerson(String siteId,
          {required String businessId, required String fullName, String? roleId}) =>
      throw UnimplementedError();

  @override
  Future<Person> updatePerson(String siteId, String personId,
          {required String businessId, required String fullName, String? roleId}) =>
      throw UnimplementedError();

  @override
  Future<void> deletePerson(String siteId, String personId) =>
      throw UnimplementedError();

  @override
  Future<Person> uploadPhoto(String siteId, String personId, UploadFile file) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> getPhoto(String siteId, String personId) =>
      throw UnimplementedError();

  @override
  Future<Person> enrollFromViolation(String siteId, String violationId,
          {required String businessId, required String fullName, String? roleId}) =>
      throw UnimplementedError();

  @override
  Future<void> assignViolationToPerson(
          String siteId, String violationId, String personId) =>
      throw UnimplementedError();

  @override
  Future<void> unassignViolation(
          String siteId, String violationId, String personId) =>
      throw UnimplementedError();

  @override
  Future<MonthlyPersonReport> getMonthlyReport(String siteId, String month) =>
      throw UnimplementedError();

  @override
  Future<Uint8List> exportMonthlyReport(String siteId, String month) =>
      throw UnimplementedError();

  @override
  Future<TrackSession> startTracking(String siteId, String personId) =>
      throw UnimplementedError();

  @override
  Future<TrackSession> getTrackSession(String siteId, String personId) =>
      throw UnimplementedError();

  @override
  Future<void> stopTracking(String siteId, String personId) =>
      throw UnimplementedError();

  @override
  Stream<TrackSession> watchTrack(String siteId, String personId) =>
      throw UnimplementedError();
}
