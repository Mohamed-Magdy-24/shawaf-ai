import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/domain/repositories/alert_repository.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/violation_clip_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// In-memory repository for the clip cubit: each stream-url call consumes
/// the next scripted answer, so mint / re-mint sequences are exact.
class FakeClipRepository implements IAlertRepository {
  List<String?> streamAnswers = [];
  bool streamThrows = false;
  int streamCalls = 0;
  List<int>? clipBytes;
  bool clipThrows = false;
  int clipCalls = 0;

  @override
  Future<String?> getViolationClipStreamUrl(String eventId) async {
    streamCalls++;
    if (streamThrows) throw Exception('mint unavailable');
    return streamAnswers.isEmpty ? null : streamAnswers.removeAt(0);
  }

  @override
  Future<List<int>?> getViolationClip(String eventId, {bool download = false}) async {
    clipCalls++;
    if (clipThrows) throw Exception('offline');
    return clipBytes;
  }

  @override
  Future<List<SurveillanceEvent>> getAlertsInbox(String siteId) async => [];
  @override
  Future<List<SurveillanceEvent>> getAlertsForDay(String siteId, String date) async => [];
  @override
  Future<SurveillanceEvent> getAlert(String eventId) async => throw UnimplementedError();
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
  test('a minted ticket streams and the byte download never runs', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = ['http://localhost/api/v1/violations/v/clip?media_ticket=t1'];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    final state = cubit.state;
    expect(state, isA<ViolationClipStreaming>());
    expect((state as ViolationClipStreaming).url,
        'http://localhost/api/v1/violations/v/clip?media_ticket=t1');
    expect(repo.streamCalls, 1);
    expect(repo.clipCalls, 0);
    await cubit.close();
  });

  test('when no ticket is issued the clip falls back to the byte download', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = [null]
      ..clipBytes = [1, 2, 3];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    final state = cubit.state;
    expect(state, isA<ViolationClipBytes>());
    expect((state as ViolationClipBytes).bytes, [1, 2, 3]);
    expect(repo.clipCalls, 1);
    await cubit.close();
  });

  test('a mint that throws also falls back to the byte download', () async {
    final repo = FakeClipRepository()
      ..streamThrows = true
      ..clipBytes = [7];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    expect(cubit.state, isA<ViolationClipBytes>());
    await cubit.close();
  });

  test('no ticket and no clip yet reports the clip as unavailable', () async {
    final repo = FakeClipRepository()..streamAnswers = [null];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    expect(cubit.state, isA<ViolationClipUnavailable>());
    await cubit.close();
  });

  test('a failed byte download reports the error state', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = [null]
      ..clipThrows = true;
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    final state = cubit.state;
    expect(state, isA<ViolationClipError>());
    expect((state as ViolationClipError).message, 'offline');
    await cubit.close();
  });

  test('a stream failure re-mints once and keeps streaming', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = [
        'http://localhost/clip?media_ticket=t1',
        'http://localhost/clip?media_ticket=t2',
      ];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    expect((cubit.state as ViolationClipStreaming).url,
        'http://localhost/clip?media_ticket=t1');
    await cubit.onStreamFailed();
    final state = cubit.state;
    expect(state, isA<ViolationClipStreaming>());
    expect((state as ViolationClipStreaming).url,
        'http://localhost/clip?media_ticket=t2');
    expect(repo.streamCalls, 2);
    expect(repo.clipCalls, 0);
    await cubit.close();
  });

  test('a second stream failure falls back to bytes instead of minting again', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = [
        'http://localhost/clip?media_ticket=t1',
        'http://localhost/clip?media_ticket=t2',
        'http://localhost/clip?media_ticket=t3',
      ]
      ..clipBytes = [4, 5];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    await cubit.onStreamFailed();
    await cubit.onStreamFailed();
    expect(cubit.state, isA<ViolationClipBytes>());
    expect(repo.streamCalls, 2);
    expect(repo.clipCalls, 1);
    await cubit.close();
  });

  test('when the re-mint issues nothing the bytes take over', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = ['http://localhost/clip?media_ticket=t1', null]
      ..clipBytes = [6];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    await cubit.onStreamFailed();
    expect(cubit.state, isA<ViolationClipBytes>());
    expect(repo.streamCalls, 2);
    await cubit.close();
  });

  test('a stream failure outside streaming is ignored', () async {
    final repo = FakeClipRepository()
      ..streamAnswers = [null]
      ..clipBytes = [1];
    final cubit = ViolationClipCubit(repository: repo, eventId: 'v');
    await cubit.load();
    expect(cubit.state, isA<ViolationClipBytes>());
    await cubit.onStreamFailed();
    expect(cubit.state, isA<ViolationClipBytes>());
    expect(repo.streamCalls, 1);
    await cubit.close();
  });
}
