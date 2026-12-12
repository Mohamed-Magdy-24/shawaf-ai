import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/timeline/domain/entities/timeline_snapshot.dart';
import 'package:shawaf_ai_mobile/features/timeline/domain/repositories/timeline_repository.dart';
import 'package:shawaf_ai_mobile/features/timeline/presentation/cubit/timeline_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _FakeTimelineRepository implements ITimelineRepository {
  bool deny = false;
  int calls = 0;

  @override
  Future<TimelineSnapshot> getTimeline(String siteId) async {
    calls++;
    if (deny) throw Exception('Timeline unavailable');
    return TimelineSnapshot(
      siteId: siteId,
      cameras: const [
        Camera(
          id: 'cam-01',
          siteId: 'site-1',
          name: 'Gate 1',
          fpsTarget: 15,
          isActive: true,
          healthStatus: 'STREAMING',
          currentFPS: 15.0,
        ),
        Camera(
          id: 'cam-02',
          siteId: 'site-1',
          name: 'Dock 2',
          fpsTarget: 15,
          isActive: false,
          healthStatus: 'DISCONNECTED',
          currentFPS: 0.0,
        ),
      ],
      alerts: [
        SurveillanceEvent(
          id: 'evt-001',
          siteId: siteId,
          cameraId: 'cam-01',
          zoneId: 'zone-01',
          eventType: 'person_no_mask',
          severity: 'SEV2',
          state: 'NEW',
          confidence: 0.91,
          trackId: 7,
          occurredAt: DateTime.parse('2026-12-08T09:15:00Z'),
          metadata: const {},
        ),
      ],
    );
  }
}

void main() {
  group('TimelineCubit', () {
    test('load emits TimelineLoaded with the site cameras and violations', () async {
      final cubit = TimelineCubit(repository: _FakeTimelineRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<TimelineInitial>());
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<TimelineLoaded>());
      final snapshot = (state as TimelineLoaded).snapshot;
      expect(snapshot.siteId, 'site-1');
      expect(snapshot.cameras.length, 2);
      expect(snapshot.cameras.first.name, 'Gate 1');
      expect(snapshot.alerts.length, 1);
      expect(snapshot.alerts.first.state, 'NEW');
      expect(snapshot.alerts.first.cameraId, 'cam-01');
    });

    test('load failure emits TimelineError with the repository message, as the legacy cubits surface it', () async {
      final cubit = TimelineCubit(repository: _FakeTimelineRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<TimelineError>());
      // Byte-identical to the legacy behaviour: SiteCubit, AlertInboxCubit
      // and CameraManagementCubit surface the thrown message with the
      // 'Exception: ' prefix stripped. Timeline never had error copy of
      // its own, so the cubit invents none.
      expect((state as TimelineError).message, 'Timeline unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = TimelineCubit(repository: _FakeTimelineRepository());
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final pending = cubit.load('site-1');
      final loading = cubit.state;
      expect(loading, isA<TimelineLoading>());
      expect((loading as TimelineLoading).snapshot?.cameras.length, 2);
      await pending;
      expect(cubit.state, isA<TimelineLoaded>());
    });

    test('a failed site is not re-asked inside the retry cooldown, a different site is tried at once', () async {
      final repository = _FakeTimelineRepository()..deny = true;
      final cubit = TimelineCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<TimelineError>());
      expect(repository.calls, 1);
      repository.deny = false;
      // The cooldown refuses the same site without touching the
      // repository, so the page's build-triggered asks cannot spin a
      // retry loop; once the cooldown passes the ask goes through again
      // (no permanent lockout — the overview audit gap is not repeated).
      await cubit.load('site-1');
      expect(cubit.state, isA<TimelineError>());
      expect(repository.calls, 1);
      await cubit.load('site-2');
      final state = cubit.state;
      expect(state, isA<TimelineLoaded>());
      expect((state as TimelineLoaded).snapshot.siteId, 'site-2');
      expect(repository.calls, 2);
    });
  });
}
