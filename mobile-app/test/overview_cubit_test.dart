import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/overview/domain/entities/overview_snapshot.dart';
import 'package:shawaf_ai_mobile/features/overview/domain/repositories/overview_repository.dart';
import 'package:shawaf_ai_mobile/features/overview/presentation/cubit/overview_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _FakeOverviewRepository implements IOverviewRepository {
  bool deny = false;

  @override
  Future<OverviewSnapshot> getOverview(String siteId) async {
    if (deny) throw Exception('Overview unavailable');
    return OverviewSnapshot(
      siteId: siteId,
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
      ],
      presence: [
        EmployeePresence(
          siteId: siteId,
          employeeId: 'EMP-200',
          fullName: 'Hany Adel',
          department: 'OPERATIONS',
          cameraId: 'cam-01',
          confidence: 0.97,
          lastSeenAt: DateTime.parse('2026-12-08T09:20:00Z'),
        ),
      ],
    );
  }
}

void main() {
  group('OverviewCubit', () {
    test('load emits OverviewLoaded with the site snapshot', () async {
      final cubit = OverviewCubit(repository: _FakeOverviewRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<OverviewInitial>());
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<OverviewLoaded>());
      final snapshot = (state as OverviewLoaded).snapshot;
      expect(snapshot.siteId, 'site-1');
      expect(snapshot.alerts.length, 1);
      expect(snapshot.alerts.first.state, 'NEW');
      expect(snapshot.cameras.length, 1);
      expect(snapshot.cameras.first.healthStatus, 'STREAMING');
      expect(snapshot.presence.length, 1);
    });

    test('load failure emits OverviewError with the repository message, as the legacy cubits surface it', () async {
      final cubit = OverviewCubit(repository: _FakeOverviewRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<OverviewError>());
      // Byte-identical to the legacy behaviour: SiteCubit, AlertInboxCubit
      // and CameraManagementCubit surface the thrown message with the
      // 'Exception: ' prefix stripped. Overview never had error copy of
      // its own, so the cubit invents none.
      expect((state as OverviewError).message, 'Overview unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = OverviewCubit(repository: _FakeOverviewRepository());
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final pending = cubit.load('site-1');
      final loading = cubit.state;
      expect(loading, isA<OverviewLoading>());
      expect((loading as OverviewLoading).snapshot?.alerts.length, 1);
      await pending;
      expect(cubit.state, isA<OverviewLoaded>());
    });

    test('a failed site is not retried until a different site is asked for', () async {
      final repository = _FakeOverviewRepository()..deny = true;
      final cubit = OverviewCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<OverviewError>());
      await cubit.load('site-1');
      expect(cubit.state, isA<OverviewError>());
      repository.deny = false;
      await cubit.load('site-2');
      final state = cubit.state;
      expect(state, isA<OverviewLoaded>());
      expect((state as OverviewLoaded).snapshot.siteId, 'site-2');
    });
  });
}
