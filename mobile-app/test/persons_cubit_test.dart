import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/persons_cubit.dart';

import 'persons_fake_repository.dart';

void main() {
  group('PersonsCubit', () {
    test('load emits PersonsLoaded with the registry of the site', () async {
      final repo = FakePersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      expect(cubit.state, isA<PersonsInitial>());
      await cubit.load('s1');
      final state = cubit.state;
      expect(state, isA<PersonsLoaded>());
      final loaded = state as PersonsLoaded;
      expect(loaded.siteId, 's1');
      expect(loaded.persons.map((p) => p.id), ['p1', 'p2']);
    });

    test('load failure emits PersonsError with the page message, not an empty list', () async {
      final cubit = PersonsCubit(repository: FakePersonRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('s1');
      final state = cubit.state;
      expect(state, isA<PersonsError>());
      expect((state as PersonsError).message, contains('person registry could not be loaded'));
    });

    test('refresh keeps the loaded registry visible while loading', () async {
      final cubit = PersonsCubit(repository: FakePersonRepository());
      addTearDown(cubit.close);
      await cubit.load('s1');
      final pending = cubit.load('s1');
      final loading = cubit.state;
      expect(loading, isA<PersonsLoading>());
      expect((loading as PersonsLoading).persons.length, 2);
      await pending;
      expect(cubit.state, isA<PersonsLoaded>());
    });

    test('createPerson adds the new person to the loaded list and returns null', () async {
      final repo = FakePersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      final error = await cubit.createPerson('s1', businessId: 'EMP-9', fullName: 'New Person');
      expect(error, isNull);
      final loaded = cubit.state as PersonsLoaded;
      expect(loaded.persons.map((p) => p.businessId), contains('EMP-9'));
    });

    test('createPerson failure returns the server message and changes nothing', () async {
      final repo = FakePersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      repo.deny = true;
      final error = await cubit.createPerson('s1', businessId: 'EMP-1', fullName: 'Dupe');
      expect(error, contains('already enrolled'));
      expect((cubit.state as PersonsLoaded).persons.length, 2);
    });

    test('deletePerson removes the person from the loaded list', () async {
      final cubit = PersonsCubit(repository: FakePersonRepository());
      addTearDown(cubit.close);
      await cubit.load('s1');
      final error = await cubit.deletePerson('s1', 'p1');
      expect(error, isNull);
      expect((cubit.state as PersonsLoaded).persons.map((p) => p.id), ['p2']);
    });

    test('enrollFromViolation returns the created person and attributes the violation', () async {
      final repo = FakePersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      final outcome = await cubit.enrollFromViolation('s1', 'v1', businessId: 'EMP-7', fullName: 'From Violation');
      expect(outcome.error, isNull);
      expect(outcome.person?.fullName, 'From Violation');
      expect(outcome.person?.photoEvidenceId, 'ev-9');
      expect(repo.assigned, contains('v1->s1/enrolled-1'));
    });

    test('assignViolation returns null on success and the message on failure', () async {
      final repo = FakePersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      expect(await cubit.assignViolation('s1', 'v1', 'p2'), isNull);
      expect(repo.assigned, contains('v1->p2'));
      repo.deny = true;
      expect(await cubit.assignViolation('s1', 'v2', 'p2'), contains('not found'));
    });
  });
}
