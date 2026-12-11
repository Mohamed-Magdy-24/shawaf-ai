import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/domain/repositories/alert_repository.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

SurveillanceEvent ev(String id, {String state = 'NEW'}) => SurveillanceEvent(
      id: id, siteId: 's', cameraId: 'cam', zoneId: 'z', eventType: 'INTRUSION',
      severity: 'SEV1', state: state, confidence: 0.9, trackId: 1,
      occurredAt: DateTime.utc(2026, 1, 1), metadata: const {});

class FakeRepo implements IAlertRepository {
  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async => [];
  List<SurveillanceEvent> data = [];
  bool fail = false;
  int calls = 0;
  @override
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    calls++;
    if (fail) throw Exception('offline');
    return List.of(data);
  }
  @override
  Future<SurveillanceEvent> getAlert(String id) async => data.firstWhere((e) => e.id == id);
  @override
  Future<String?> getViolationClipStreamUrl(String eventId) async => null;
  @override
  Future<List<int>?> getViolationClip(String eventId, {bool download = false}) async => null;
  @override
  Future<bool> executeAlertAction(String a, String b, String c, String d) async => true;
  @override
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
  @override
  WebSocketChannel? connectWebSocket(String siteId, Function(SurveillanceEvent) onEvent) => null;
}

void main() {
  test('silent refresh shows new violations without a manual reload and reports them once', () async {
    final repo = FakeRepo()..data = [ev('a')];
    final cubit = AlertInboxCubit(repository: repo);
    await cubit.loadAlerts('s');
    final seen = <List<SurveillanceEvent>>[];
    cubit.newAlerts.listen(seen.add);

    await cubit.refreshSilently('s');
    expect(seen, isEmpty, reason: 'existing alerts must not notify');

    repo.data = [ev('b'), ev('a')];
    await cubit.refreshSilently('s');
    await Future<void>.delayed(Duration.zero);
    expect((cubit.state as AlertInboxLoaded).alerts.map((e) => e.id), ['b', 'a']);
    expect(seen.length, 1);
    expect(seen.first.map((e) => e.id), ['b']);

    await cubit.refreshSilently('s');
    await Future<void>.delayed(Duration.zero);
    expect(seen.length, 1, reason: 'the same violation notifies only once');
    await cubit.close();
  });

  test('silent refresh keeps data on network errors and picks up state changes', () async {
    final repo = FakeRepo()..data = [ev('a')];
    final cubit = AlertInboxCubit(repository: repo);
    await cubit.loadAlerts('s');
    repo.fail = true;
    await cubit.refreshSilently('s');
    // A failed silent refresh keeps the cached data but marks it stale.
    expect(cubit.state, isA<AlertInboxDegradedOffline>());
    expect((cubit.state as AlertInboxDegradedOffline).cachedAlerts.map((e) => e.id), ['a']);
    repo.fail = false;
    repo.data = [ev('a', state: 'ACKNOWLEDGED')];
    await cubit.refreshSilently('s');
    expect((cubit.state as AlertInboxLoaded).alerts.first.state, 'ACKNOWLEDGED');
    await cubit.close();
  });

  test('a violation that becomes identified notifies once, an already identified one does not', () async {
    SurveillanceEvent withPerson(String id, {String? emp}) => SurveillanceEvent(
        id: id, siteId: 's', cameraId: 'cam', zoneId: 'z', eventType: 'INTRUSION', severity: 'SEV1', state: 'NEW',
        confidence: 0.9, trackId: 1, occurredAt: DateTime.utc(2026, 1, 1),
        metadata: {if (emp != null) 'employee_id': emp, if (emp != null) 'employee_name': 'Sara Ali'});
    final repo = FakeRepo()..data = [withPerson('a'), withPerson('old', emp: 'E9')];
    final cubit = AlertInboxCubit(repository: repo);
    await cubit.loadAlerts('s');
    final seen = <List<SurveillanceEvent>>[];
    cubit.identifiedAlerts.listen(seen.add);

    await cubit.refreshSilently('s');
    expect(seen, isEmpty, reason: 'nothing changed, and the already identified one is not news');

    repo.data = [withPerson('a', emp: 'E1'), withPerson('old', emp: 'E9')];
    await cubit.refreshSilently('s');
    await Future<void>.delayed(Duration.zero);
    expect(seen.length, 1);
    expect(seen.first.single.id, 'a');
    expect(seen.first.single.personName, 'Sara Ali');

    await cubit.refreshSilently('s');
    await Future<void>.delayed(Duration.zero);
    expect(seen.length, 1);
    await cubit.close();
  });
}
