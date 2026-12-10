import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';
import 'package:shawaf_ai_mobile/features/video/domain/entities/camera_detections.dart';
import 'package:shawaf_ai_mobile/features/video/domain/entities/sdp_negotiation.dart';
import 'package:shawaf_ai_mobile/features/video/domain/repositories/video_repository.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/cubit/video_cubit.dart';

class _FakeVideoRepository implements IVideoRepository {
  int negotiateCalls = 0;

  /// Failures to serve, in order, before negotiations start succeeding.
  final List<Object> failures = [];

  /// When set, negotiations wait on this completer instead of answering.
  Completer<SdpNegotiation>? gate;

  @override
  Future<SdpNegotiation> negotiateSdp(String siteId, String cameraId, String offerSdp, {String streamProfile = 'main'}) async {
    negotiateCalls++;
    final g = gate;
    if (g != null) return g.future;
    if (failures.isNotEmpty) throw failures.removeAt(0);
    return SdpNegotiation(siteId: siteId, cameraId: cameraId, streamProfile: streamProfile, answerSdp: 'v=0 answer');
  }

  @override
  Future<CameraDetections> getDetections(String siteId, String cameraId) async => const CameraDetections();
}

void main() {
  group('VideoCubit', () {
    test('negotiate emits VideoLoaded and returns the answer', () async {
      final repository = _FakeVideoRepository();
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      expect(cubit.state, isA<VideoInitial>());
      final negotiation = await cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer', streamProfile: 'sub');
      expect(negotiation.answerSdp, 'v=0 answer');
      expect(negotiation.streamProfile, 'sub');
      expect(repository.negotiateCalls, 1);
      final state = cubit.state;
      expect(state, isA<VideoLoaded>());
      expect((state as VideoLoaded).negotiation, negotiation);
    });

    test('a transient failure is retried once, as the viewport used to ask twice', () async {
      final repository = _FakeVideoRepository()..failures.add(Exception('proxy unreachable'));
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      final negotiation = await cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer');
      expect(negotiation.answerSdp, 'v=0 answer');
      expect(repository.negotiateCalls, 2);
      expect(cubit.state, isA<VideoLoaded>());
    });

    test('a persistent failure emits VideoError with the stripped message and rethrows', () async {
      final repository = _FakeVideoRepository()
        ..failures.addAll([Exception('SDP negotiation failed'), Exception('SDP negotiation failed')]);
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      await expectLater(
        cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer'),
        throwsA(isA<Exception>()),
      );
      expect(repository.negotiateCalls, 2);
      final state = cubit.state;
      expect(state, isA<VideoError>());
      // The message is the repository's own, surfaced the way the other
      // cubits surface theirs; the viewport never displays it (it has
      // its own session copy), it is carried for observability.
      expect((state as VideoError).message, 'SDP negotiation failed');
    });

    test('a refusal is never retried and keeps its ForbiddenException type', () async {
      final repository = _FakeVideoRepository()..failures.add(const ForbiddenException('cannot view'));
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      await expectLater(
        cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer'),
        throwsA(isA<ForbiddenException>()),
      );
      expect(repository.negotiateCalls, 1);
      expect(cubit.state, isA<VideoError>());
    });

    test('no lockout after a failure: the next ask reaches the repository again', () async {
      final repository = _FakeVideoRepository()
        ..failures.addAll([Exception('down'), Exception('down')]);
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      await expectLater(cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer'), throwsA(isA<Exception>()));
      expect(cubit.state, isA<VideoError>());
      // The viewport's backoff timer and Reconnect button ask again on
      // their own schedule; unlike the page cubits there is no guard
      // here to swallow the ask, so a recovered proxy heals the stream.
      final negotiation = await cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer');
      expect(negotiation.answerSdp, 'v=0 answer');
      expect(repository.negotiateCalls, 3);
      expect(cubit.state, isA<VideoLoaded>());
    });

    test('a re-negotiation keeps the previous answer in VideoLoading', () async {
      final repository = _FakeVideoRepository();
      final cubit = VideoCubit(repository: repository);
      addTearDown(cubit.close);
      final first = await cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer');
      repository.gate = Completer<SdpNegotiation>();
      final pending = cubit.negotiateSdp('site-1', 'cam-01', 'v=0 offer');
      final loading = cubit.state;
      expect(loading, isA<VideoLoading>());
      expect((loading as VideoLoading).negotiation, first);
      repository.gate!.complete(first);
      await pending;
      expect(cubit.state, isA<VideoLoaded>());
    });
  });
}
