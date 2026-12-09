import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/dwell_episode.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_detail_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

import 'persons_fake_repository.dart';

SurveillanceEvent violation(String id) => SurveillanceEvent(
      id: id,
      siteId: 's1',
      cameraId: 'cam-1',
      zoneId: 'z1',
      eventType: 'ppe.missing',
      severity: 'SEV2',
      state: 'NEW',
      confidence: 0.9,
      trackId: 1,
      occurredAt: DateTime.utc(2026, 12, 3, 10, 30),
      metadata: const {},
    );

void main() {
  group('PersonDetailCubit', () {
    test('load composes profile, violations and dwell into one detail', () async {
      final repo = FakePersonRepository()
        ..violations = [violation('v1'), violation('v2')]
        ..dwell = const PersonDwell(
          summary: DwellSummary(visits: 3, totalDurationSec: 1500, overThresholdCount: 1, longestDurationSec: 900),
          episodes: [
            DwellEpisode(id: 'd1', doorId: 'door-1', doorName: 'Bathroom', durationSec: 900, overThreshold: true),
          ],
        );
      final cubit = PersonDetailCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state;
      expect(state, isA<PersonDetailLoaded>());
      final detail = (state as PersonDetailLoaded).detail;
      expect(detail.person.fullName, 'Ahmed Samy');
      expect(detail.violations.map((v) => v.id), ['v1', 'v2']);
      expect(detail.dwell.summary.visits, 3);
      expect(detail.dwell.episodes.single.overThreshold, isTrue);
    });

    test('load failure emits PersonDetailError, not a half-filled record', () async {
      final cubit = PersonDetailCubit(
          repository: FakePersonRepository()..deny = true, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state;
      expect(state, isA<PersonDetailError>());
      expect((state as PersonDetailError).message, contains('could not be loaded'));
    });

    test('unlinkViolation removes the violation from the loaded detail', () async {
      final repo = FakePersonRepository()..violations = [violation('v1'), violation('v2')];
      final cubit = PersonDetailCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      final error = await cubit.unlinkViolation('s1', 'v1');
      expect(error, isNull);
      expect(repo.unassigned, ['v1']);
      final detail = (cubit.state as PersonDetailLoaded).detail;
      expect(detail.violations.map((v) => v.id), ['v2']);
    });
  });
}
