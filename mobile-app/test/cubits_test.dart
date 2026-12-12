import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_management_cubit.dart';
import 'package:shawaf_ai_mobile/cubits/connectivity_cubit.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/cubit/employee_cubit.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:shawaf_ai_mobile/features/alerts/domain/repositories/alert_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/repositories/camera_repository.dart';
import 'package:shawaf_ai_mobile/features/employees/domain/repositories/employee_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// One fake implementing the five feature repository interfaces the cubits
/// under test consume (the legacy monolith union, without the monolith).
class FakeFeatureRepositories
    implements
        IAuthRepository,
        ISiteRepository,
        IAlertRepository,
        ICameraRepository,
        IEmployeeRepository {
  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async => [];
  @override
  Future<SurveillanceEvent> getAlert(String eventId) async => throw UnimplementedError();
  @override
  Future<String?> getViolationClipStreamUrl(String eventId) async => null;
  @override
  Future<List<int>?> getViolationClip(String eventId, {bool download = false}) async => null;
  @override
  Future<List<int>> getViolationSnapshot(String eventId, {bool download = false}) async => [];
  @override
  Future<Map<String, dynamic>> deleteViolation(String siteId, String violationId) async => {};
  @override
  Future<Map<String, dynamic>> cleanViolations(String siteId, {int? olderThanDays}) async => {};
  @override
  Future<Map<String, dynamic>> getJourney(String siteId, String id) async => {};
  @override
  Future<List<int>?> getJourneyClip(String siteId, String id) async => null;
  @override
  Future<List<int>?> getJourneyIdentityPhoto(String siteId, String id) async => null;
  @override
  Future<List<int>> downloadReportExport(String siteId, String format) async => [];
  bool shouldFail = false;
  String? token;

  List<Site> testSites = const [
    Site(id: '11111111-1111-1111-1111-111111111111', code: 'BNF', name: 'BNF', timezone: 'Africa/Cairo', isActive: true),
    Site(id: '22222222-2222-2222-2222-222222222222', code: 'RNF', name: 'RNF', timezone: 'Africa/Cairo', isActive: true),
  ];

  final List<Camera> testCameras = const [
    Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Camera 01',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
      rtspUrl: 'rtsp://mediamtx:8554/bnf_cam_01',
    ),
  ];

  final List<SurveillanceEvent> testAlerts = [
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
      occurredAt: DateTime.parse('2026-11-16T10:00:00Z'),
      metadata: const {'zone_name': 'Hazard Zone'},
    ),
  ];

  @override
  Future<Map<String, dynamic>> login(String username, String password) async {
    if (shouldFail) throw Exception('Invalid credentials');
    token = 'test-jwt-token';
    return {'token': token, 'role': 'security_manager', 'site_id': '11111111-1111-1111-1111-111111111111'};
  }

  @override
  void logout() {
    token = null;
  }

  @override
  String? get currentToken => token;

  @override
  Future<String?> restoreSession() async => token;

  @override
  Future<List<Site>> getSites() async {
    if (shouldFail) throw Exception('Network timeout');
    return testSites;
  }

  @override
  Future<Site> createSite({
    required String name,
    required String code,
    required String timezone,
    String? location,
  }) async {
    if (shouldFail) throw Exception('Network timeout');
    final site = Site(
        id: 'site-$code', code: code, name: name, timezone: timezone, isActive: true);
    testSites = [...testSites, site];
    return site;
  }

  @override
  Future<List<Camera>> getCameras(String siteId) async {
    if (shouldFail) throw Exception('Camera service offline');
    return testCameras;
  }

  @override
  Future<Camera> registerCamera(
    String siteId, {
    required String name,
    required String rtspUrl,
    int fpsTarget = 15,
    String? nvrId,
    String? onvifHost,
    List<Map<String, dynamic>>? zones,
  }) async {
    if (shouldFail) throw Exception('Registration failed');
    return Camera(
      id: 'cam_new_01',
      siteId: siteId,
      name: name,
      fpsTarget: fpsTarget,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
      rtspUrl: rtspUrl,
    );
  }

  @override
  Future<List<Zone>> getZones(String siteId) async => [];

  @override
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    if (shouldFail) throw Exception('Inbox unavailable');
    return testAlerts;
  }

  @override
  Future<bool> executeAlertAction(String siteId, String eventId, String action, String note) async {
    if (shouldFail) throw Exception('Action rejected');
    return true;
  }

  @override
  Future<Map<String, dynamic>> requestWebRTCSdp(String siteId, String cameraId, String offerSdp, {String streamProfile = 'main'}) async {
    if (shouldFail) throw Exception('SDP exchange error');
    return {'type': 'answer', 'sdp': 'v=0...'};
  }

  @override
  WebSocketChannel? connectWebSocket(String siteId, Function(SurveillanceEvent) onEvent) => null;

  @override
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload) async => {};

  @override
  Future<Map<String, dynamic>> testCameraConnection(String siteId, Map<String, dynamic> probePayload) async =>
      {'reachable': true, 'latency_ms': 12.0, 'sanitized_url': 'rtsp://***:***@10.0.1.20:554/live'};

  @override
  Future<List<NVR>> getNVRs(String siteId) async => [];

  @override
  Future<NVR> registerNVR(String siteId, Map<String, dynamic> nvrPayload) async =>
      NVR.fromJson({...nvrPayload, 'site_id': siteId, 'status': 'ACTIVE'});

  @override
  Future<List<Employee>> getEmployees(String siteId) async => [];

  @override
  Future<Employee> registerEmployee(String siteId, Map<String, dynamic> empPayload) async =>
      Employee.fromJson({...empPayload, 'site_id': siteId, 'is_active': true, 'source_type': 'MANUAL_UPLOAD'});

  @override
  Future<int> importEmployees(String siteId, String csvOrJson) async => 5;

  @override
  Future<List<EmployeePresence>> getEmployeePresence(String siteId) async => [];

}

void main() {
  group('Cubit State Machine Tests', () {
    late FakeFeatureRepositories repository;

    setUp(() {
      repository = FakeFeatureRepositories();
    });

    test('AuthCubit: Login success emits AuthAuthenticated', () async {
      final cubit = AuthCubit(repository: repository);
      final result = await cubit.login('admin', 'secret123');

      expect(result, isTrue);
      expect(cubit.state, isA<AuthAuthenticated>());
      final auth = cubit.state as AuthAuthenticated;
      expect(auth.username, 'admin');
      expect(auth.role, 'security_manager');

      cubit.logout();
      expect(cubit.state, isA<AuthUnauthenticated>());
    });

    test('AuthCubit: Login failure emits AuthUnauthenticated with error', () async {
      repository.shouldFail = true;
      final cubit = AuthCubit(repository: repository);
      final result = await cubit.login('admin', 'badpass');

      expect(result, isFalse);
      expect(cubit.state, isA<AuthUnauthenticated>());
      final unauth = cubit.state as AuthUnauthenticated;
      expect(unauth.errorMessage, contains('Cannot reach the server'));
    });

    test('SiteCubit: loadSites populates BNF and RNF sites', () async {
      final cubit = SiteCubit(repository: repository);
      await cubit.loadSites();

      expect(cubit.state, isA<SiteLoaded>());
      final loaded = cubit.state as SiteLoaded;
      expect(loaded.sites.length, 2);
      expect(loaded.selectedSite.code, 'BNF');
      expect(loaded.selectedSite.name, 'BNF');

      // Switch to RNF
      cubit.switchSiteByCode('RNF');
      final updated = cubit.state as SiteLoaded;
      expect(updated.selectedSite.code, 'RNF');
      expect(updated.selectedSite.name, 'RNF');
    });

    test('SiteCubit: the chosen site survives a reload (saved code is reselected)', () async {
      final memory = _MemorySite();
      final first = SiteCubit(repository: repository, memory: memory);
      await first.loadSites();
      first.selectSite('RNF');
      final reloaded = SiteCubit(repository: repository, memory: memory);
      await reloaded.loadSites();
      expect((reloaded.state as SiteLoaded).selectedSite.code, 'RNF');
    });

    test('SiteCubit: empty list gives SiteEmptyError, createSite selects the new site', () async {
      repository.testSites = [];
      final cubit = SiteCubit(repository: repository);
      await cubit.loadSites();
      expect(cubit.state, isA<SiteEmptyError>());

      final problem = await cubit.createSite(
          name: 'Plant A', code: 'PLA', timezone: 'Africa/Cairo');
      expect(problem, isNull);
      final loaded = cubit.state as SiteLoaded;
      expect(loaded.selectedSite.code, 'PLA');

      repository.shouldFail = true;
      final failed = await cubit.createSite(
          name: 'x', code: 'X', timezone: 'UTC');
      expect(failed, isNotNull);
    });

    test('AlertInboxCubit: loadAlerts and executeAction transition state', () async {
      final cubit = AlertInboxCubit(repository: repository);
      await cubit.loadAlerts('11111111-1111-1111-1111-111111111111');

      expect(cubit.state, isA<AlertInboxLoaded>());
      final loaded = cubit.state as AlertInboxLoaded;
      expect(loaded.alerts.length, 1);
      expect(loaded.alerts.first.state, 'NEW');

      final acted = await cubit.executeAction(
        '11111111-1111-1111-1111-111111111111',
        'evt-001',
        'ACKNOWLEDGE',
        'Operator acknowledged',
      );
      expect(acted, isTrue);
      final afterAction = cubit.state as AlertInboxLoaded;
      expect(afterAction.alerts.first.state, 'ACKNOWLEDGED');
    });

    test('CameraManagementCubit: loadCameras holds the shared list', () async {
      final cubit = CameraManagementCubit(repository: repository);
      await cubit.loadCameras('11111111-1111-1111-1111-111111111111');

      expect(cubit.state, isA<CameraManagementLoaded>());
      final loaded = cubit.state as CameraManagementLoaded;
      expect(loaded.cameras.length, 1);
      // A list-only load fetches no NVRs and carries none over.
      expect(loaded.nvrs, isEmpty);

      // A full load fills the NVRs; a later list-only refresh of the
      // same site keeps them instead of dropping back to empty.
      await cubit.load('11111111-1111-1111-1111-111111111111');
      await cubit.loadCameras('11111111-1111-1111-1111-111111111111');
      final refreshed = cubit.state as CameraManagementLoaded;
      expect(refreshed.cameras.length, 1);

      // A different site starts clean: no NVRs or probe leak across.
      await cubit.loadCameras('22222222-2222-2222-2222-222222222222');
      final otherSite = cubit.state as CameraManagementLoaded;
      expect(otherSite.nvrs, isEmpty);
      expect(otherSite.lastProbeResult, isNull);
    });

    test('ConnectivityCubit: transitions between online, degraded, and offline', () {
      final cubit = ConnectivityCubit();
      expect(cubit.state, isA<ConnectivityOnline>());

      cubit.setDegraded('High latency');
      expect(cubit.state, isA<ConnectivityDegraded>());
      expect((cubit.state as ConnectivityDegraded).reason, 'High latency');

      cubit.setOffline('Watchdog failure');
      expect(cubit.state, isA<ConnectivityOffline>());
      expect((cubit.state as ConnectivityOffline).reason, 'Watchdog failure');

      cubit.setOnline();
      expect(cubit.state, isA<ConnectivityOnline>());
    });

    test('CameraManagementCubit: testConnection and addCamera', () async {
      final cubit = CameraManagementCubit(repository: repository);
      await cubit.load('11111111-1111-1111-1111-111111111111');
      expect(cubit.state, isA<CameraManagementLoaded>());

      final probe = await cubit.testConnection('11111111-1111-1111-1111-111111111111', {
        'host_ip': '10.0.1.20',
      });
      expect(probe['reachable'], isTrue);

      final cam = await cubit.addCamera(
        '11111111-1111-1111-1111-111111111111',
        name: 'BNF North Perimeter',
        rtspUrl: 'rtsp://10.0.1.20:554/live',
        fpsTarget: 10,
      );
      expect(cam.name, 'BNF North Perimeter');
    });

    test('EmployeeCubit: enrollEmployee and bulkImport', () async {
      final cubit = EmployeeCubit(repository: repository);
      await cubit.load('11111111-1111-1111-1111-111111111111');
      expect(cubit.state, isA<EmployeeLoaded>());

      final emp = await cubit.enrollEmployee('11111111-1111-1111-1111-111111111111', {
        'employee_id': 'EMP-200',
        'full_name': 'Hany Adel',
        'department': 'OPERATIONS',
      });
      expect(emp.employeeId, 'EMP-200');

      final count = await cubit.bulkImport('11111111-1111-1111-1111-111111111111', 'csv-data');
      expect(count, 5);
    });
  });
}

class _MemorySite implements SiteMemory {
  String? code;
  @override
  Future<String?> read() async => code;
  @override
  Future<void> write(String c) async => code = c;
}
