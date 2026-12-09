import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/track_session.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_track_cubit.dart';

import 'persons_fake_repository.dart';

void main() {
  group('PersonTrackCubit', () {
    test('load shows not-tracking when no session exists', () async {
      final cubit = PersonTrackCubit(repository: FakePersonRepository(), personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state;
      expect(state, isA<PersonTrackLoaded>());
      final session = (state as PersonTrackLoaded).session;
      expect(session.isActive, isFalse);
      expect(session.liveFeedAvailable, isFalse);
    });

    test('load surfaces the coordinator session: current camera, trail, zoom capability', () async {
      final repo = FakePersonRepository()
        ..trackSession = TrackSession(
          personId: 'p1',
          status: TrackStatus.active,
          current: TrackSighting(
            cameraId: 'cam-2',
            cameraName: 'Packing line',
            enteredAt: DateTime.utc(2026, 12, 9, 8, 15),
          ),
          trail: [
            TrackSighting(
              cameraId: 'cam-1',
              cameraName: 'Gate',
              enteredAt: DateTime.utc(2026, 12, 9, 8, 10),
              exitedAt: DateTime.utc(2026, 12, 9, 8, 15),
            ),
          ],
          zoomMode: TrackZoomMode.crop,
        );
      final cubit = PersonTrackCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      final session = (cubit.state as PersonTrackLoaded).session;
      expect(session.isActive, isTrue);
      expect(session.current?.cameraName, 'Packing line');
      expect(session.trail.single.cameraName, 'Gate');
      expect(session.zoomMode, TrackZoomMode.crop);
      // The fake never claims a live feed, and the session must not either.
      expect(session.liveFeedAvailable, isFalse);
    });

    test('start designates the person and stop ends the session', () async {
      final repo = FakePersonRepository();
      final cubit = PersonTrackCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(await cubit.start('s1'), isNull);
      expect((cubit.state as PersonTrackLoaded).session.isActive, isTrue);
      expect(await cubit.stop('s1'), isNull);
      expect((cubit.state as PersonTrackLoaded).session.isActive, isFalse);
    });

    test('start failure returns the message and keeps the previous state', () async {
      final cubit = PersonTrackCubit(
          repository: FakePersonRepository()..deny = true, personId: 'p1');
      addTearDown(cubit.close);
      final message = await cubit.start('s1');
      expect(message, contains('tracking unavailable'));
      expect(cubit.state, isA<PersonTrackInitial>());
    });

    test('load failure emits PersonTrackError', () async {
      final cubit = PersonTrackCubit(
          repository: FakePersonRepository()..deny = true, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<PersonTrackError>());
    });

    test('watchTrack contract fails honestly until the live feed exists', () async {
      final repo = FakePersonRepository();
      await expectLater(
        repo.watchTrack('s1', 'p1'),
        emitsError(isA<StateError>()),
      );
    });
  });
}
