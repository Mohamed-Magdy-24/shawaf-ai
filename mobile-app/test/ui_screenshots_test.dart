import 'dart:io';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';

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
import 'package:shawaf_ai_mobile/features/security/domain/entities/security_summary.dart';
import 'package:shawaf_ai_mobile/features/security/domain/repositories/security_repository.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/cubit/security_cubit.dart';
import 'package:shawaf_ai_mobile/features/production/domain/entities/production_summary.dart';
import 'package:shawaf_ai_mobile/features/production/domain/repositories/production_repository.dart';
import 'package:shawaf_ai_mobile/features/production/presentation/cubit/production_cubit.dart';
import 'package:shawaf_ai_mobile/features/overview/domain/entities/overview_snapshot.dart';
import 'package:shawaf_ai_mobile/features/overview/domain/repositories/overview_repository.dart';
import 'package:shawaf_ai_mobile/features/overview/presentation/cubit/overview_cubit.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/entities/operations_snapshot.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/repositories/operations_repository.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/cubit/operations_cubit.dart';
import 'package:shawaf_ai_mobile/features/video/domain/entities/camera_detections.dart';
import 'package:shawaf_ai_mobile/features/video/domain/entities/sdp_negotiation.dart';
import 'package:shawaf_ai_mobile/features/video/domain/repositories/video_repository.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/cubit/video_cubit.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/entities/infrastructure_snapshot.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/domain/repositories/infrastructure_repository.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_sites_cubit.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_zones_cubit.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_nvrs_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/zone_rule.dart';
import 'package:shawaf_ai_mobile/features/system/domain/audit_entry.dart';
import 'package:shawaf_ai_mobile/features/system/domain/entities/system_snapshots.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/audit_repository.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/diagnostics_repository.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/settings_repository.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/accounts_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/audit_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/diagnostics_cubit.dart';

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
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/person_profile_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_presence_page.dart';
import 'package:shawaf_ai_mobile/features/employees/presentation/pages/employee_import_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/nvr_management_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/sites_facilities_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/safety_zones_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/system_diagnostics_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/audit_trail_page.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/pages/security_page.dart';
import 'package:shawaf_ai_mobile/features/production/presentation/pages/production_page.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/settings_page.dart';

import 'cubits_test.dart';

/// Seeded security counters for the SecurityPage screenshot, mirroring the
/// fixtures the suite uses for the other migrated pages.
const testSecuritySummary = SecuritySummary(
  windowHours: 24,
  loginSuccess: 32,
  loginFailure: 5,
  refreshTokenReuse: 1,
  lastLoginFailureAt: '2026-12-01T07:35:51Z',
  auditWriteFailures: 0,
  accounts: SecurityAccounts(active: 3, admins: 1, disabled: 1, lockedNow: 2),
  policy: SecurityPolicy(lockoutAfterFailedLogins: 5, lockoutMinutes: 15),
);

/// Serves the seeded security summary so the SecurityPage screenshot renders
/// the same loaded state the other migrated pages get from their fake cubits.
class FakeSecurityRepository implements ISecurityRepository {
  @override
  Future<SecuritySummary> getSecuritySummary() async => testSecuritySummary;
}

/// Seeded production totals for the ProductionPage screenshot, mirroring the
/// fixtures the suite uses for the other migrated pages. One SKU reconciles;
/// one deliberately does not, so the mismatch state renders as designed.
const testProductionSummary = ProductionSummary(
  shiftLabel: 'Shift A',
  cartonsSealed: 812,
  bagsPacked: 32460,
  rawCakes: 33100,
  targetCartons: 1000,
  waste: ProductionWaste(rawRejects: 210, packingRejects: 130, wastePercent: 1.03),
  skus: [
    SkuProduction(sku: 'Beef 70 g', bagsPerCarton: 40, cartons: 500, bagsCounted: 20000, bagsExpected: 20000, status: 'ok'),
    SkuProduction(sku: 'Supermi 56 g', bagsPerCarton: 48, cartons: 260, bagsCounted: 12460, bagsExpected: 12480, status: 'ok'),
  ],
  ratePerMinute: [11.0, 12.5, 12.0, 13.0, 12.0, 11.5],
  updatedAt: '2026-12-07T10:15:00Z',
);

/// Serves the seeded production summary so the ProductionPage screenshot
/// renders the same loaded state the other migrated pages get from their
/// fake cubits.
class FakeProductionRepository implements IProductionRepository {
  @override
  Future<ProductionSummary> getProductionSummary() async => testProductionSummary;
}

/// Fallback overview snapshot served by the fake overview repository. The
/// harness seeds the OverviewCubit's loaded state from the shared fixtures
/// (see buildHarness), so this only answers if the page ever asks the
/// repository directly.
const testOverviewSnapshot = OverviewSnapshot(
  siteId: '11111111-1111-1111-1111-111111111111',
  alerts: [],
  cameras: [],
  presence: [],
);

/// Serves the seeded overview snapshot so the OverviewPage screenshot renders
/// the same loaded state the other migrated pages get from their fake cubits.
class FakeOverviewRepository implements IOverviewRepository {
  @override
  Future<OverviewSnapshot> getOverview(String siteId) async => testOverviewSnapshot;
}

/// Fallback operations snapshot served by the fake operations repository.
/// The harness seeds the OperationsCubit's loaded state from the shared
/// fixtures (see buildHarness), so this only answers if a page ever asks
/// the repository directly.
const testOperationsSnapshot = OperationsSnapshot(
  siteId: '11111111-1111-1111-1111-111111111111',
  cameras: [],
);

/// Serves the seeded operations snapshot so the operations pages render
/// the same loaded state the other migrated pages get from their fake cubits.
class FakeOperationsRepository implements IOperationsRepository {
  @override
  Future<OperationsSnapshot> getOperations(String siteId) async => testOperationsSnapshot;
}

/// Serves a canned SDP answer and an empty detections read so the live
/// viewports in the harness pages negotiate against the video feature's
/// own repository instead of the network.
class FakeVideoRepository implements IVideoRepository {
  @override
  Future<SdpNegotiation> negotiateSdp(String siteId, String cameraId, String offerSdp, {String streamProfile = 'main'}) async =>
      SdpNegotiation(siteId: siteId, cameraId: cameraId, streamProfile: streamProfile, answerSdp: 'v=0 fake-answer');

  @override
  Future<CameraDetections> getDetections(String siteId, String cameraId) async => const CameraDetections();
}

/// Fallback infrastructure snapshots served by the fake infrastructure
/// repository. The harness seeds the cubits' loaded states from the shared
/// fixtures (see buildHarness), so these only answer if a page ever asks
/// the repository directly.
const testInfrastructureSitesSnapshot = InfrastructureSitesSnapshot(sites: []);
const testInfrastructureZonesSnapshot = InfrastructureZonesSnapshot(
  siteId: '11111111-1111-1111-1111-111111111111',
  zones: [],
);
const testInfrastructureNvrsSnapshot = InfrastructureNvrsSnapshot(
  siteId: '11111111-1111-1111-1111-111111111111',
  nvrs: [],
);

/// Serves the seeded infrastructure snapshots so the infrastructure pages
/// render the same loaded states the other migrated pages get from their
/// fake cubits. The writes are inert: the screenshots never invoke them.
class FakeInfrastructureRepository implements IInfrastructureRepository {
  @override
  Future<InfrastructureSitesSnapshot> getSites() async => testInfrastructureSitesSnapshot;

  @override
  Future<InfrastructureZonesSnapshot> getZones(String siteId) async => testInfrastructureZonesSnapshot;

  @override
  Future<void> saveZoneRule(String siteId, String cameraId, ZoneRule rule) async {}

  @override
  Future<InfrastructureNvrsSnapshot> getNvrs(String siteId) async => testInfrastructureNvrsSnapshot;

  @override
  Future<String> createNvr(
    String siteId, {
    required String name,
    required String vendor,
    required String host,
    required int port,
    required String username,
    required String password,
  }) async =>
      'nvr-seed';

  @override
  Future<void> addCamera(
    String siteId, {
    required String cameraId,
    required String nvrId,
    required String name,
    required String rtspUrl,
  }) async {}

  @override
  Future<Map<String, dynamic>> testCameraConnection(String siteId, String rtspUrl) async => const {};

  @override
  Future<void> deleteNvr(String siteId, String nvrId) async {}
}

/// Seeded audit entries for the AuditTrailPage screenshot. The harness
/// seeds the AuditCubit's loaded state from these (see buildHarness);
/// the fake repository answers with the same page if the page ever asks
/// again.
final testAuditEntries = <AuditEntry>[
  AuditEntry(id: 2, at: DateTime.utc(2026, 12, 7, 10, 15), actorType: 'user', actorLabel: 'operator_sec', action: 'LOGIN_SUCCESS', resource: 'session', details: const {}),
  AuditEntry(id: 1, at: DateTime.utc(2026, 12, 7, 9, 58), actorType: 'user', actorLabel: 'operator_sec', action: 'CAMERA_UPDATED', resource: 'camera', details: const {}),
];

class FakeAuditRepository implements IAuditRepository {
  @override
  Future<AuditPage> getAuditPage({String? action, int beforeId = 0, int limit = 50}) async => AuditPage(entries: testAuditEntries, nextBeforeId: 0);
}

/// Seeded accounts for the SettingsPage screenshot, in the shape the
/// server returns them.
final testAccounts = <Map<String, dynamic>>[
  {'username': 'admin', 'is_admin': true, 'disabled': false},
  {'username': 'operator_sec', 'is_admin': false, 'disabled': false},
];

/// Serves the seeded accounts. Only the accounts read is answered: the
/// settings cards resolve the repository from the service locator,
/// which the harness does not set up, so they fail soft into their
/// error states exactly as they did before the migration.
class FakeSettingsRepository implements ISettingsRepository {
  @override
  Future<AccountsSnapshot> getAccounts() async => AccountsSnapshot(accounts: testAccounts);

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

/// Seeded health document for the SystemDiagnosticsPage screenshot.
final testHealth = <String, dynamic>{
  'status': 'SERVING',
  'components': {'postgres': 'UP'},
  'uptime_sec': 90061,
};

class FakeDiagnosticsRepository implements IDiagnosticsRepository {
  @override
  Future<Map<String, dynamic>> getHealth() async => testHealth;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    // Load real TrueType fonts (Regular & Bold) into test engine to prevent Ahem placeholder blocks
    ByteData? readFont(List<String> relativePaths) {
      for (final p in relativePaths) {
        final f = File(p);
        if (f.existsSync()) {
          return ByteData.view(f.readAsBytesSync().buffer);
        }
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
    final jbBoldBytes = readFont([
      'test/assets/fonts/JetBrainsMono-Bold.ttf',
      'mobile-app/test/assets/fonts/JetBrainsMono-Bold.ttf',
    ]);
    final arialBoldBytes = readFont([
      'test/assets/fonts/arialbd.ttf',
      'mobile-app/test/assets/fonts/arialbd.ttf',
    ]);
    final consBoldBytes = readFont([
      'test/assets/fonts/consolab.ttf',
      'mobile-app/test/assets/fonts/consolab.ttf',
    ]);

    for (final family in [
      'Inter',
      'Roboto',
      'sans-serif',
      '.SF Pro Text',
      '.SF UI Text',
      'JetBrains Mono',
      'monospace',
      'Courier New',
      'Courier',
      'Arial',
      'Ahem',
    ]) {
      final loader = FontLoader(family);
      if (interBytes != null) loader.addFont(Future.value(interBytes));
      if (jbRegBytes != null) loader.addFont(Future.value(jbRegBytes));
      if (jbBoldBytes != null) loader.addFont(Future.value(jbBoldBytes));
      if (arialBoldBytes != null) loader.addFont(Future.value(arialBoldBytes));
      if (consBoldBytes != null) loader.addFont(Future.value(consBoldBytes));
      await loader.load();
    }

    final iconPaths = [
      'test/assets/fonts/MaterialIcons-Regular.otf',
      'mobile-app/test/assets/fonts/MaterialIcons-Regular.otf',
    ];
    File? iconFile;
    for (final p in iconPaths) {
      final f = File(p);
      if (f.existsSync()) {
        iconFile = f;
        break;
      }
    }
    if (iconFile != null) {
      final iconBytes = iconFile.readAsBytesSync();
      final loader = FontLoader('MaterialIcons');
      loader.addFont(Future.value(ByteData.view(iconBytes.buffer)));
      await loader.load();
    }
  });

  const testSites = [
    Site(id: '11111111-1111-1111-1111-111111111111', code: 'BNF', name: 'BNF Facility', timezone: 'Africa/Cairo', isActive: true),
    Site(id: '22222222-2222-2222-2222-222222222222', code: 'RNF', name: 'RNF Facility', timezone: 'Africa/Cairo', isActive: true),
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
      id: 'rnf_cam_01',
      siteId: '22222222-2222-2222-2222-222222222222',
      name: 'RNF Conveyor Safety Station',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
      rtspUrl: 'rtsp://mediamtx:8554/rnf_cam_01',
    ),
  ];

  // Seed realistic surveillance violations spanning 7+ days (harness dev fixture)
  final now = DateTime.now().toUtc();
  final testAlerts = [
    SurveillanceEvent(
      id: 'evt-001',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'PPE_VIOLATION',
      severity: 'SEV1',
      state: 'NEW',
      confidence: 0.98,
      trackId: 101,
      occurredAt: now.subtract(const Duration(hours: 2)),
      metadata: const {'zone_name': 'Hazard Zone North', 'missing': 'HELMET'},
    ),
    SurveillanceEvent(
      id: 'evt-002',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_02',
      zoneId: 'bnf_zone_02',
      eventType: 'ZONE_INTRUSION',
      severity: 'SEV1',
      state: 'ACKNOWLEDGED',
      confidence: 0.96,
      trackId: 102,
      occurredAt: now.subtract(const Duration(hours: 6)),
      metadata: const {'zone_name': 'Loading Dock B', 'intruder': 'PERSON'},
    ),
    SurveillanceEvent(
      id: 'evt-003',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'PPE_VIOLATION',
      severity: 'SEV2',
      state: 'RESOLVED',
      confidence: 0.94,
      trackId: 103,
      occurredAt: now.subtract(const Duration(days: 1, hours: 3)),
      metadata: const {'zone_name': 'Dock Bay 3', 'missing': 'VEST'},
    ),
    SurveillanceEvent(
      id: 'evt-004',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_02',
      zoneId: 'bnf_zone_02',
      eventType: 'LOITERING',
      severity: 'SEV2',
      state: 'RESOLVED',
      confidence: 0.91,
      trackId: 104,
      occurredAt: now.subtract(const Duration(days: 2, hours: 5)),
      metadata: const {'zone_name': 'Storage Gate', 'duration_sec': '180'},
    ),
    SurveillanceEvent(
      id: 'evt-005',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'ZONE_INTRUSION',
      severity: 'SEV1',
      state: 'RESOLVED',
      confidence: 0.99,
      trackId: 105,
      occurredAt: now.subtract(const Duration(days: 3, hours: 8)),
      metadata: const {'zone_name': 'Crane Exclusion', 'equipment': 'FORKLIFT'},
    ),
    SurveillanceEvent(
      id: 'evt-006',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'PPE_VIOLATION',
      severity: 'SEV2',
      state: 'RESOLVED',
      confidence: 0.93,
      trackId: 106,
      occurredAt: now.subtract(const Duration(days: 4, hours: 1)),
      metadata: const {'zone_name': 'Workshop Bay', 'missing': 'GLASSES'},
    ),
    SurveillanceEvent(
      id: 'evt-007',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_02',
      zoneId: 'bnf_zone_02',
      eventType: 'FALL_RISK',
      severity: 'SEV1',
      state: 'RESOLVED',
      confidence: 0.95,
      trackId: 107,
      occurredAt: now.subtract(const Duration(days: 5, hours: 4)),
      metadata: const {'zone_name': 'Gantry 2', 'hazard': 'UNHITCHED'},
    ),
    SurveillanceEvent(
      id: 'evt-008',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'PPE_VIOLATION',
      severity: 'SEV1',
      state: 'RESOLVED',
      confidence: 0.97,
      trackId: 108,
      occurredAt: now.subtract(const Duration(days: 6, hours: 6)),
      metadata: const {'zone_name': 'Furnace Area', 'missing': 'HELMET'},
    ),
    SurveillanceEvent(
      id: 'evt-009',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_02',
      zoneId: 'bnf_zone_02',
      eventType: 'ZONE_INTRUSION',
      severity: 'SEV2',
      state: 'RESOLVED',
      confidence: 0.89,
      trackId: 109,
      occurredAt: now.subtract(const Duration(days: 7, hours: 2)),
      metadata: const {'zone_name': 'Perimeter North'},
    ),
    SurveillanceEvent(
      id: 'evt-010',
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: 'bnf_cam_01',
      zoneId: 'bnf_zone_01',
      eventType: 'FIRE_HAZARD',
      severity: 'SEV1',
      state: 'RESOLVED',
      confidence: 0.99,
      trackId: 110,
      occurredAt: now.subtract(const Duration(days: 8, hours: 9)),
      metadata: const {'zone_name': 'Chemical Store', 'hazard': 'SPARKS'},
    ),
  ];

  const List<Employee> testEmployees = [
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
    Employee(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-3105',
      fullName: 'Karim Mansour',
      department: 'Production Line 1',
      isActive: true,
      sourceType: 'IMPORT',
    ),
    Employee(
      siteId: '11111111-1111-1111-1111-111111111111',
      employeeId: 'EMP-4421',
      fullName: 'Youssef Nabil',
      department: 'Warehouse Heavy Equipment',
      isActive: true,
      sourceType: 'MANUAL',
    ),
  ];

  Widget buildHarness({
    required Widget child,
    required FakeSurveillanceRepository repo,
    required GlobalKey repaintKey,
    required Size targetSize,
  }) {
    return SizedBox(
      width: targetSize.width,
      height: targetSize.height,
      child: RepaintBoundary(
        key: repaintKey,
        child: MultiRepositoryProvider(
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
                  ..emit(const CameraStreamLoaded(testCameras)),
              ),
              BlocProvider<CameraManagementCubit>(
                create: (_) => CameraManagementCubit(repository: repo)
                  ..emit(const CameraManagementLoaded(cameras: testCameras, nvrs: [])),
              ),
              BlocProvider<EmployeeCubit>(
                create: (_) => EmployeeCubit(repository: repo)
                  ..emit(const EmployeeLoaded(employees: testEmployees, presence: [])),
              ),
              BlocProvider<SecurityCubit>(
                create: (_) => SecurityCubit(repository: FakeSecurityRepository())
                  ..emit(const SecurityLoaded(testSecuritySummary)),
              ),
              BlocProvider<ProductionCubit>(
                create: (_) => ProductionCubit(repository: FakeProductionRepository())
                  ..emit(const ProductionLoaded(testProductionSummary)),
              ),
              BlocProvider<OverviewCubit>(
                create: (_) => OverviewCubit(repository: FakeOverviewRepository())
                  ..emit(OverviewLoaded(OverviewSnapshot(
                    siteId: testSites[0].id,
                    alerts: testAlerts,
                    cameras: testCameras,
                    presence: const [],
                  ))),
              ),
              BlocProvider<OperationsCubit>(
                create: (_) => OperationsCubit(repository: FakeOperationsRepository())
                  ..emit(OperationsLoaded(OperationsSnapshot(
                    siteId: testSites[0].id,
                    cameras: testCameras,
                  ))),
              ),
              BlocProvider<VideoCubit>(
                create: (_) => VideoCubit(repository: FakeVideoRepository()),
              ),
              BlocProvider<InfrastructureSitesCubit>(
                create: (_) => InfrastructureSitesCubit(repository: FakeInfrastructureRepository())
                  ..emit(const InfrastructureSitesLoaded(InfrastructureSitesSnapshot(
                    sites: testSites,
                  ))),
              ),
              BlocProvider<InfrastructureZonesCubit>(
                create: (_) => InfrastructureZonesCubit(repository: FakeInfrastructureRepository())
                  ..emit(InfrastructureZonesLoaded(InfrastructureZonesSnapshot(
                    siteId: testSites[0].id,
                    zones: const [],
                  ))),
              ),
              BlocProvider<InfrastructureNvrsCubit>(
                create: (_) => InfrastructureNvrsCubit(repository: FakeInfrastructureRepository())
                  ..emit(InfrastructureNvrsLoaded(InfrastructureNvrsSnapshot(
                    siteId: testSites[0].id,
                    nvrs: const [],
                  ))),
              ),
              BlocProvider<AccountsCubit>(
                create: (_) => AccountsCubit(repository: FakeSettingsRepository())
                  ..emit(AccountsLoaded(AccountsSnapshot(accounts: testAccounts))),
              ),
              BlocProvider<AuditCubit>(
                create: (_) => AuditCubit(repository: FakeAuditRepository())
                  ..emit(AuditLoaded(AuditSnapshot(action: null, entries: testAuditEntries, nextBeforeId: 0))),
              ),
              BlocProvider<DiagnosticsCubit>(
                create: (_) => DiagnosticsCubit(repository: FakeDiagnosticsRepository())
                  ..emit(DiagnosticsLoaded(DiagnosticsSnapshot(health: testHealth))),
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
                body: SizedBox(
                  width: targetSize.width,
                  height: targetSize.height,
                  child: child,
                ),
              ),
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
    Size targetSize,
  ) async {
    await tester.runAsync(() async {
      final boundary = key.currentContext!.findRenderObject() as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.0);
      assert(image.width == targetSize.width.toInt(), 'Image width ${image.width} does not match expected ${targetSize.width}');
      assert(image.height == targetSize.height.toInt(), 'Image height ${image.height} does not match expected ${targetSize.height}');
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      final bytes = byteData!.buffer.asUint8List();

      final baseDir = Directory.current.path.endsWith('mobile-app')
          ? '../docs/ui-screenshots'
          : 'docs/ui-screenshots';
      final outDir = Directory(baseDir);
      if (!outDir.existsSync()) {
        outDir.createSync(recursive: true);
      }
      File('$baseDir/$fileName').writeAsBytesSync(bytes);

      final evDir = Directory.current.path.endsWith('mobile-app')
          ? '../evidence/ui'
          : 'evidence/ui';
      final evOut = Directory(evDir);
      if (evOut.existsSync()) {
        File('$evDir/$fileName').writeAsBytesSync(bytes);
      }
    });
  }

  group('UI Screenshot Suite - Work Order 5 Evidence Generation', () {
    late FakeSurveillanceRepository fakeRepo;

    setUp(() {
      fakeRepo = FakeSurveillanceRepository();
    });

    testWidgets('Every page lays out without overflow on phones, tablet and landscape at normal and large text', (WidgetTester tester) async {
      final routes = <String, Widget>{
        'login': LoginPage(),
        'overview': const OverviewPage(),
        'live': const LiveControlRoomPage(),
        'wall': const CameraWallPage(),
        'violations': const InboxPage(),
        'alert': AlertDetailPage(event: testAlerts[0]),
        'cameras': const CamerasPage(),
        'add_camera': const AddCameraPage(),
        'employees': const EmployeesPage(),
        'settings': const SettingsPage(),
      };
      const sizes = <String, Size>{
        'small 360x640': Size(360, 640),
        'normal 390x844': Size(390, 844),
        'large 430x932': Size(430, 932),
        'tablet 768x1024': Size(768, 1024),
        'landscape 844x390': Size(844, 390),
      };
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });
      final problems = <String>[];
      for (final res in sizes.entries) {
        for (final scale in [1.0, 1.5]) {
          await tester.binding.setSurfaceSize(res.value);
          tester.view.physicalSize = res.value;
          tester.view.devicePixelRatio = 1.0;
          for (final entry in routes.entries) {
            await tester.pumpWidget(buildHarness(
              child: Builder(
                  builder: (ctx) => MediaQuery(
                      data: MediaQuery.of(ctx).copyWith(textScaler: TextScaler.linear(scale)),
                      child: entry.value)),
              repo: fakeRepo,
              repaintKey: GlobalKey(),
              targetSize: res.value,
            ));
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 300));
            final ex = tester.takeException();
            if (ex != null) problems.add('${res.key} x$scale ${entry.key}: ${ex.toString().split('\n').first}');
          }
        }
      }
      expect(problems, isEmpty, reason: problems.join('\n'));
    });

    testWidgets('Generate high-fidelity UI screenshots for all routes across 1920x1080 and 1366x768', (WidgetTester tester) async {
      final routes = <String, Widget>{
        '01_login': LoginPage(),
        '02_dashboard': const OverviewPage(),
        '03_live_control': const LiveControlRoomPage(),
        '04_camera_wall': const CameraWallPage(),
        '05_violations_list': const InboxPage(),
        '06_alert_detail': AlertDetailPage(event: testAlerts[0]),
        '07_cameras_list': const CamerasPage(),
        '08_camera_detail': CameraDetailPage(camera: testCameras[0]),
        '09_add_camera': const AddCameraPage(),
        '10_employees': const EmployeesPage(),
        '11_employee_detail': EmployeeDetailPage(employee: testEmployees[0]),
        '12_person_profile': const PersonProfilePage(),
        '13_employee_presence': const EmployeePresencePage(),
        '14_employee_import': const EmployeeImportPage(),
        '15_nvr_management': const NvrManagementPage(),
        '16_sites_facilities': const SitesFacilitiesPage(),
        '17_safety_zones': const SafetyZonesPage(),
        '19_system_diagnostics': const SystemDiagnosticsPage(),
        '20_audit_trail': const AuditTrailPage(),
        '21_security_compliance': const SecurityPage(),
        '22_settings': const SettingsPage(),
        '23_production': const ProductionPage(),
      };

      const resolutions = <String, Size>{
        '1920x1080': Size(1920, 1080),
        '1366x768': Size(1366, 768),
      };

      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final res in resolutions.entries) {
        await tester.binding.setSurfaceSize(res.value);
        tester.view.physicalSize = res.value;
        tester.view.devicePixelRatio = 1.0;

        for (final entry in routes.entries) {
          debugPrint('[Testing] ${res.key} - ${entry.key}');
          final key = GlobalKey();
          await tester.pumpWidget(
            buildHarness(
              child: entry.value,
              repo: fakeRepo,
              repaintKey: key,
              targetSize: res.value,
            ),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));

          final fileName = '${res.key}_${entry.key}.png';
          await captureScreenshot(tester, key, fileName, res.value);
        }
      }
    });
  });
}

