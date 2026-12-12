import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/persons/data/repositories/unknown_alert_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_report.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/unknown_alert.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/unknown_alert_repository.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_reports_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/unknown_alerts_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/person_reports_page.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/unknown_alerts_page.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

import 'persons_fake_repository.dart';

UnknownAlert _alert({
  String id = 'a1',
  String severity = 'critical',
  String identityStatus = 'not_enrolled',
  String status = 'pending',
}) =>
    UnknownAlert(
      id: id,
      siteId: 's1',
      zoneName: 'Zone B',
      cameraName: 'Cam 4',
      severity: severity,
      identityStatus: identityStatus,
      snapshotPath: 's1/alerts/$id.jpg',
      clipPath: 's1/alerts/$id.mp4',
      hasEmbedding: true,
      firstSeenAt: DateTime.utc(2026, 12, 11, 9),
      lastSeenAt: DateTime.utc(2026, 12, 11, 9, 5),
      sightingCount: 3,
      status: status,
    );

class _FakeAlertRepository implements IUnknownAlertRepository {
  List<UnknownAlert> alerts = [_alert()];
  bool deny = false;
  String? enrolledRoleId;
  DateTime? visitUntil;

  @override
  Future<List<UnknownAlert>> getAlerts(String siteId,
      {String? status, String? severity, String? identityStatus}) async {
    if (deny) throw Exception('offline');
    return alerts
        .where((a) => status == null || a.status == status)
        .where((a) => severity == null || a.severity == severity)
        .toList();
  }

  @override
  Future<List<RoleOption>> getRoles(String siteId) async => const [
        RoleOption(id: 'r-worker', name: 'Worker', isSystem: true),
        RoleOption(id: 'r-mgmt', name: 'Management', isSystem: true),
      ];

  @override
  Future<UnknownAlert> enrollFromAlert(String siteId, String alertId,
      {required String businessId, required String fullName, String? roleId}) async {
    enrolledRoleId = roleId;
    return _alert(id: alertId, status: 'enrolled');
  }

  @override
  Future<({UnknownAlert alert, Visit visit})> markAsVisit(String siteId, String alertId,
      {String visitorName = '',
      String hostName = '',
      String purpose = '',
      required DateTime validFrom,
      required DateTime validUntil,
      List<String> allowedZoneIds = const []}) async {
    visitUntil = validUntil;
    return (
      alert: _alert(id: alertId, status: 'visit'),
      visit: Visit(id: 'v1', validFrom: validFrom, validUntil: validUntil),
    );
  }

  @override
  Future<UnknownAlert> dismiss(String siteId, String alertId,
          {required String reason}) async =>
      _alert(id: alertId, status: 'dismissed');

  @override
  Future<Uint8List> getAlertSnapshot(String siteId, String alertId) =>
      throw Exception('evidence not served yet');

  @override
  Future<Uint8List> getAlertClip(String siteId, String alertId) =>
      throw Exception('evidence not served yet');
}

class _FakeApiClient implements IApiClient {
  final Map<String, dynamic> responses;
  String? lastPostPath;
  dynamic lastPostBody;
  _FakeApiClient(this.responses);

  @override
  Future<dynamic> getRaw(String endpoint,
          {Map<String, String>? queryParams}) async =>
      responses[endpoint];
  @override
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams}) async =>
      responses[endpoint];

  @override
  Future<dynamic> post(String endpoint, {dynamic body}) async {
    lastPostPath = endpoint;
    lastPostBody = body;
    return responses[endpoint];
  }

  @override
  void setAuthToken(String? token) {}
  @override
  String? get authToken => null;
  @override
  void setRefreshToken(String? token) {}
  @override
  String? get refreshToken => null;
  @override
  Future<bool> refreshAuthToken() async => false;
  @override
  Future<dynamic> put(String endpoint, {dynamic body}) => throw UnimplementedError();
  @override
  Future<dynamic> patch(String endpoint, {dynamic body}) => throw UnimplementedError();
  @override
  Future<dynamic> delete(String endpoint) => throw UnimplementedError();
}

class _FakeSiteRepository implements ISiteRepository {
  @override
  Future<List<Site>> getSites() async => const [
        Site(id: 's1', code: 'MAIN', name: 'Main Plant', timezone: 'Africa/Cairo', isActive: true),
      ];

  @override
  Future<Site> createSite(
          {required String name, required String code, required String timezone, String? location}) =>
      throw UnimplementedError();
}

void main() {
  group('UnknownAlert parsing', () {
    test('reads the slice 1 alert JSON', () {
      final alert = UnknownAlert.fromJson({
        'id': 'a1',
        'site_id': 's1',
        'zone_id': 'z1',
        'zone_name': 'Zone B',
        'zone_type': 'restricted_entry',
        'camera_name': 'Cam 4',
        'severity': 'critical',
        'identity_status': 'not_identifiable',
        'ppe_observations': {'mask': 'missing'},
        'snapshot_path': 's1/a.jpg',
        'clip_path': 's1/a.mp4',
        'has_embedding': false,
        'first_seen_at': '2026-12-11T09:00:00Z',
        'last_seen_at': '2026-12-11T09:05:00Z',
        'sighting_count': 3,
        'status': 'pending',
        'resolved_person_id': null,
        'rules_version': 'abc',
      });
      expect(alert.isCritical, isTrue);
      expect(alert.faceNotClear, isTrue);
      expect(alert.hasSnapshot, isTrue);
      expect(alert.sightingCount, 3);
      expect(alert.resolvedPersonId, isNull);
    });
  });

  group('UnknownAlertRepositoryImpl', () {
    test('lists alerts and posts resolutions to the slice 1 routes', () async {
      final api = _FakeApiClient({
        '/api/v1/sites/s1/unknown-alerts': {
          'alerts': [
            {'id': 'a1', 'site_id': 's1', 'severity': 'routine', 'status': 'pending'},
          ],
        },
        '/api/v1/sites/s1/unknown-alerts/a1/enroll': {
          'person': {'id': 'p1'},
          'alert': {'id': 'a1', 'site_id': 's1', 'status': 'enrolled'},
        },
      });
      final repo = UnknownAlertRepositoryImpl(apiClient: api, media: MediaApi(api));
      final alerts = await repo.getAlerts('s1', status: 'pending');
      expect(alerts.single.id, 'a1');
      final resolved = await repo.enrollFromAlert('s1', 'a1',
          businessId: 'EMP-9', fullName: 'New Person', roleId: 'r-worker');
      expect(resolved.status, 'enrolled');
      expect(api.lastPostBody, {
        'business_id': 'EMP-9',
        'full_name': 'New Person',
        'role_id': 'r-worker',
      });
    });
  });

  group('UnknownAlertsCubit', () {
    test('load keeps server order and picker roles', () async {
      final cubit = UnknownAlertsCubit(repository: _FakeAlertRepository());
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state as UnknownAlertsLoaded;
      expect(state.alerts.single.severity, 'critical');
      expect(state.roles.map((r) => r.name), ['Worker', 'Management']);
      expect(state.pendingCount, 1);
    });

    test('enroll removes the alert from the pending queue', () async {
      final repo = _FakeAlertRepository();
      final cubit = UnknownAlertsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      final outcome = await cubit.enroll('a1',
          businessId: 'EMP-9', fullName: 'New Person', roleId: 'r-worker');
      expect(outcome.error, isNull);
      expect(repo.enrolledRoleId, 'r-worker');
      expect((cubit.state as UnknownAlertsLoaded).alerts, isEmpty);
    });

    test('load failure emits an error state', () async {
      final cubit = UnknownAlertsCubit(repository: _FakeAlertRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<UnknownAlertsError>());
    });
  });

  group('Monthly report role sections', () {
    test('parses by_role, by_rule and the separate unknown-alerts section', () {
      final report = MonthlyPersonReport.fromJson({
        'month': '2026-12',
        'persons': [
          {
            'person_id': 'p1',
            'business_id': 'EMP-1',
            'full_name': 'Mona Ali',
            'role_name': 'Worker',
            'total': 4,
            'by_type': {'ppe.missing': 4},
            'by_rule': {'ppe_mask_missing': 3, 'zone_access_denied': 1},
          },
        ],
        'unknown': {'total': 0, 'by_type': {}},
        'unknown_dwell': [],
        'by_role': {'Worker': 4},
        'by_rule': {'ppe_mask_missing': 3, 'zone_access_denied': 1},
        'unknown_alerts': {
          'total': 5,
          'by_severity': {'critical': 1, 'routine': 4},
          'by_cause': {'not_enrolled': 3, 'not_identifiable': 2},
          'by_resolution': {'pending': 2, 'enrolled': 1, 'visit': 1, 'dismissed': 1},
        },
      }, siteId: 's1', month: '2026-12');
      expect(report.rows.single.roleName, 'Worker');
      expect(report.rows.single.byRule['ppe_mask_missing'], 3);
      expect(report.byRole, {'Worker': 4});
      expect(report.unknownAlerts.total, 5);
      expect(report.unknownAlerts.stillPending, 2);
      // Alerts never inflate violation totals.
      expect(report.totalViolations, 4);
    });
  });

  testWidgets('queue shows the critical alert, evidence state and resolve action',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1400));
    final siteCubit = SiteCubit(repository: _FakeSiteRepository());
    addTearDown(siteCubit.close);
    await siteCubit.loadSites();
    final cubit = UnknownAlertsCubit(repository: _FakeAlertRepository());
    addTearDown(cubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<UnknownAlertsCubit>.value(value: cubit),
        ],
        child: const Scaffold(body: UnknownAlertsPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Unknown persons'), findsOneWidget);
    expect(find.text('Critical'), findsWidgets);
    expect(find.text('Unknown person — not enrolled'), findsOneWidget);
    expect(find.textContaining('Zone B'), findsOneWidget);
    expect(find.byKey(const Key('unknown-resolve-a1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('unknown-resolve-a1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('resolve-action')), findsOneWidget);
    expect(find.byKey(const Key('resolve-business-id')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('resolve-business-id')), 'EMP-9');
    await tester.enterText(find.byKey(const Key('resolve-full-name')), 'New Person');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('resolve-submit')));
    await tester.pumpAndSettle();
    expect(find.text('No unknown people waiting'), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('reports page surfaces by-role/by-rule and unknown alerts separately',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1600));
    final siteCubit = SiteCubit(repository: _FakeSiteRepository());
    addTearDown(siteCubit.close);
    await siteCubit.loadSites();
    final report = MonthlyPersonReport(
      siteId: 's1',
      month: PersonReportsCubit.currentMonth(),
      rows: const [
        PersonReportRow(
          personId: 'p1',
          businessId: 'EMP-1',
          fullName: 'Mona Ali',
          roleName: 'Worker',
          total: 4,
          byType: {'ppe.missing': 4},
          byRule: {'ppe_mask_missing': 3, 'zone_access_denied': 1},
        ),
      ],
      byRole: const {'Worker': 4},
      byRule: const {'ppe_mask_missing': 3, 'zone_access_denied': 1},
      unknownAlerts: const UnknownAlertsSummary(
        total: 5,
        bySeverity: {'critical': 1, 'routine': 4},
        byCause: {'not_enrolled': 3},
        byResolution: {'pending': 2, 'enrolled': 3},
      ),
    );
    final reportsCubit =
        PersonReportsCubit(repository: FakePersonRepository()..report = report);
    addTearDown(reportsCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<PersonReportsCubit>.value(value: reportsCubit),
        ],
        child: const Scaffold(body: PersonReportsPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('By role and rule'), findsOneWidget);
    expect(find.textContaining('Mask missing ×3'), findsWidgets);
    expect(find.text('Unknown-person alerts'), findsOneWidget);
    expect(find.textContaining('Critical ×1'), findsOneWidget);
    expect(find.byKey(const Key('report-open-unknown-queue')), findsOneWidget);
  });
}
