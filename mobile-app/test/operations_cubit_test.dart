import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/entities/operations_snapshot.dart';
import 'package:shawaf_ai_mobile/features/operations/domain/repositories/operations_repository.dart';
import 'package:shawaf_ai_mobile/features/operations/presentation/cubit/operations_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _FakeOperationsRepository implements IOperationsRepository {
  bool deny = false;

  @override
  Future<OperationsSnapshot> getOperations(String siteId) async {
    if (deny) throw Exception('Operations unavailable');
    return OperationsSnapshot(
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
          isActive: true,
          healthStatus: 'DISCONNECTED',
          currentFPS: 0.0,
        ),
      ],
    );
  }
}

void main() {
  group('OperationsCubit', () {
    test('load emits OperationsLoaded with the site cameras', () async {
      final cubit = OperationsCubit(repository: _FakeOperationsRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<OperationsInitial>());
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<OperationsLoaded>());
      final snapshot = (state as OperationsLoaded).snapshot;
      expect(snapshot.siteId, 'site-1');
      expect(snapshot.cameras.length, 2);
      expect(snapshot.cameras.first.name, 'Gate 1');
      expect(snapshot.cameras.first.healthStatus, 'STREAMING');
    });

    test('load failure emits OperationsError with the repository message, as the legacy cubits surface it', () async {
      final cubit = OperationsCubit(repository: _FakeOperationsRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final state = cubit.state;
      expect(state, isA<OperationsError>());
      // Byte-identical to the legacy behaviour: SiteCubit, AlertInboxCubit
      // and CameraManagementCubit surface the thrown message with the
      // 'Exception: ' prefix stripped. Operations never had error copy of
      // its own, so the cubit invents none.
      expect((state as OperationsError).message, 'Operations unavailable');
    });

    test('refresh keeps the loaded snapshot visible while loading', () async {
      final cubit = OperationsCubit(repository: _FakeOperationsRepository());
      addTearDown(cubit.close);
      await cubit.load('site-1');
      final pending = cubit.load('site-1');
      final loading = cubit.state;
      expect(loading, isA<OperationsLoading>());
      expect((loading as OperationsLoading).snapshot?.cameras.length, 2);
      await pending;
      expect(cubit.state, isA<OperationsLoaded>());
    });

    test('a failed site is not retried until a different site is asked for', () async {
      final repository = _FakeOperationsRepository()..deny = true;
      final cubit = OperationsCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<OperationsError>());
      await cubit.load('site-1');
      expect(cubit.state, isA<OperationsError>());
      repository.deny = false;
      await cubit.load('site-2');
      final state = cubit.state;
      expect(state, isA<OperationsLoaded>());
      expect((state as OperationsLoaded).snapshot.siteId, 'site-2');
    });

    test('a forced load retries a failed site, as the wall Refresh action asks', () async {
      final repository = _FakeOperationsRepository()..deny = true;
      final cubit = OperationsCubit(repository: repository);
      addTearDown(cubit.close);
      await cubit.load('site-1');
      expect(cubit.state, isA<OperationsError>());
      repository.deny = false;
      await cubit.load('site-1', force: true);
      final state = cubit.state;
      expect(state, isA<OperationsLoaded>());
      expect((state as OperationsLoaded).snapshot.siteId, 'site-1');
    });
  });
}
