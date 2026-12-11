import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/pages/incident_page.dart';
import 'package:shawaf_ai_mobile/features/alerts/domain/repositories/alert_repository.dart';

class _Api implements IAlertRepository {
  Map<String, dynamic> data = {};
  @override
  Future<Map<String, dynamic>> getJourney(String s, String i) async => data;
  @override
  Future<List<int>?> getJourneyClip(String s, String i) async => null;
  @override
  Future<List<int>?> getJourneyIdentityPhoto(String s, String i) async => null;
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  late _Api api;
  setUp(() {
    api = _Api();
    if (sl.isRegistered<IAlertRepository>()) sl.unregister<IAlertRepository>();
    sl.registerSingleton<IAlertRepository>(api);
  });
  tearDown(() => sl.unregister<IAlertRepository>());

  testWidgets('identified incident shows a lead note with confidence', (t) async {
    api.data = {'employee_name': 'Sara Ali', 'department': 'Ops', 'match_score': 0.62, 'started_at': '2026-11-25T10:00:00Z', 'ended_at': '2026-11-25T10:01:00Z',
      'journey': [{'camera_id': 'c1', 'camera_name': 'Gate', 'first_seen': '2026-11-25T10:00:00Z', 'last_seen': '2026-11-25T10:00:30Z'}],
      'violations': [{'id': 'v1', 'type': 'ZONE_INTRUSION', 'camera_id': 'c1', 'created_at': '2026-11-25T10:00:05Z'}]};
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: IncidentPage(siteId: 's', incidentId: 'i')));
    await t.pumpAndSettle();
    expect(find.text('Possible match: Sara Ali'), findsOneWidget);
    expect(find.textContaining('lead for a person to confirm'), findsOneWidget);
    expect(find.textContaining('62%'), findsOneWidget);
    expect(find.text('Gate'), findsOneWidget);
    expect(find.byKey(const Key('incident-violation-v1')), findsOneWidget);
    expect(find.textContaining('No combined clip'), findsOneWidget);
  });

  testWidgets('identity card shows ID, department and workplace', (t) async {
    api.data = {'employee_id': 'E7', 'employee_name': 'Sara Ali', 'department': 'Ops', 'site_name': 'Plant One', 'match_score': 0.7, 'journey': [], 'violations': []};
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: IncidentPage(siteId: 's', incidentId: 'i')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('incident-identity-card')), findsOneWidget);
    expect(find.text('ID E7'), findsOneWidget);
    expect(find.text('Plant One'), findsOneWidget);
  });

  testWidgets('capped and unidentified says so, and an ordinary anonymous incident has no card', (t) async {
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    api.data = {'end_reason': 'hard_cap', 'journey': [], 'violations': []};
    await t.pumpWidget(const MaterialApp(home: IncidentPage(siteId: 's', incidentId: 'i')));
    await t.pumpAndSettle();
    expect(find.text('Unidentified, max recording reached'), findsOneWidget);
    api.data = {'end_reason': 'left', 'journey': [], 'violations': []};
    await t.pumpWidget(const MaterialApp(home: IncidentPage(siteId: 's', incidentId: 'j')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('incident-identity-card')), findsNothing);
  });

  testWidgets('anonymous incident says unidentified', (t) async {
    api.data = {'journey': [], 'violations': []};
    t.view.physicalSize = const Size(1000, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(const MaterialApp(home: IncidentPage(siteId: 's', incidentId: 'i')));
    await t.pumpAndSettle();
    expect(find.text('Unidentified person'), findsOneWidget);
    expect(find.textContaining('No violations are linked'), findsOneWidget);
  });
}
