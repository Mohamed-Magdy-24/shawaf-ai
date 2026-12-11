import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/domain/repositories/alert_repository.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

SurveillanceEvent ev(String id, {String state = 'NEW'}) => SurveillanceEvent(
    id: id, siteId: 's', cameraId: 'cam', zoneId: 'z', eventType: 'INTRUSION',
    severity: 'SEV1', state: state, confidence: 0.9, trackId: 1,
    occurredAt: DateTime.utc(2026, 1, 1), metadata: const {});

/// A repository whose inbox answer can be held back, to reproduce a poll that is still in flight.
class GatedRepo implements IAlertRepository {
  List<SurveillanceEvent> data = [];
  Completer<void>? gate;

  @override
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async {
    final snapshot = List.of(data);
    final g = gate;
    if (g != null) await g.future;
    return snapshot;
  }

  @override
  Future<bool> executeAlertAction(String a, String b, String c, String d) async => true;
  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async => [];
  @override
  Future<SurveillanceEvent> getAlert(String id) async => data.firstWhere((e) => e.id == id);
  @override
  Future<String?> getViolationClipStreamUrl(String eventId) async => null;
  @override
  Future<List<int>?> getViolationClip(String eventId, {bool download = false}) async => null;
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
  late GatedRepo repo;
  late AlertInboxCubit cubit;

  setUp(() async {
    repo = GatedRepo()..data = [ev('a'), ev('b'), ev('c')];
    cubit = AlertInboxCubit(repository: repo);
    await cubit.loadAlerts('s');
  });
  tearDown(() => cubit.close());

  test('the count is the number of NEW violations in every state that holds a list', () {
    expect(cubit.state.newCount, 3);
    expect(const AlertInboxLoading().newCount, 0);
    expect(const AlertInboxEmpty().newCount, 0);
    expect(AlertInboxDegradedOffline(cachedAlerts: [ev('a'), ev('b', state: 'RESOLVED')], error: 'x').newCount, 1);
  });

  for (final action in ['ACKNOWLEDGE', 'RESOLVE', 'DISMISS']) {
    test('$action drops the count at once', () async {
      await cubit.executeAction('s', 'a', action, 'note here for the audit');
      expect(cubit.state.newCount, 2);
    });
  }

  test('deleting drops the count at once and reaches zero as an empty inbox', () {
    cubit.removeLocally(['a']);
    expect(cubit.state.newCount, 2);
    cubit.removeLocally(['b', 'c']);
    expect(cubit.state, isA<AlertInboxEmpty>());
    expect(cubit.state.newCount, 0);
  });

  test('a reload of the same site never blinks the count through zero', () async {
    final states = <AlertInboxState>[];
    final sub = cubit.stream.listen(states.add);
    repo.data = [ev('a'), ev('b')];
    await cubit.loadAlerts('s');
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(states.map((s) => s.newCount), [2]);
  });

  test('a poll that started before an action cannot bring the old state back', () async {
    repo.gate = Completer<void>();
    final poll = cubit.refreshSilently('s');
    await cubit.executeAction('s', 'a', 'RESOLVE', 'note here for the audit');
    repo.gate!.complete();
    await poll;
    expect(cubit.state.newCount, 2);
    expect((cubit.state as AlertInboxLoaded).alerts.firstWhere((e) => e.id == 'a').state, 'RESOLVED');
  });

  test('a poll that started before a delete cannot bring the deleted violation back', () async {
    repo.gate = Completer<void>();
    final poll = cubit.refreshSilently('s');
    cubit.removeLocally(['a']);
    repo.gate!.complete();
    await poll;
    expect(cubit.state.visibleAlerts.map((e) => e.id), ['b', 'c']);
    expect(cubit.state.newCount, 2);
  });

  test('the next poll after a delete agrees with the server and the count stays right', () async {
    cubit.removeLocally(['a']);
    repo.data = [ev('b'), ev('c')];
    await cubit.refreshSilently('s');
    expect(cubit.state.newCount, 2);
  });

  test('switching site drops the previous site list instead of showing it while loading', () async {
    repo.data = [ev('x')];
    final states = <AlertInboxState>[];
    final sub = cubit.stream.listen(states.add);
    await cubit.loadAlerts('other');
    await Future<void>.delayed(Duration.zero);
    await sub.cancel();
    expect(states.first, isA<AlertInboxLoading>());
    expect(cubit.state.visibleAlerts.map((e) => e.id), ['x']);
  });
}
