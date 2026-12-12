import 'dart:typed_data';

import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/errors/exceptions.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/track_session.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/person_repository.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_detail_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_error_message.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_reports_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_track_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/persons_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/person_detail_page.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

import 'persons_fake_repository.dart';

/// A fake whose individual operations can be scripted to throw the typed
/// errors the real repository layer throws (the shared fake only throws
/// plain `Exception`s, which is why the prefix leak was never caught).
class _ScriptedPersonRepository extends FakePersonRepository {
  Object? createError;
  Object? assignError;
  Object? unassignError;
  Object? exportError;
  Object? startError;
  Object? stopError;

  @override
  Future<Person> createPerson(String siteId,
      {required String businessId, required String fullName, String? roleId}) async {
    if (createError != null) throw createError!;
    return super.createPerson(siteId,
        businessId: businessId, fullName: fullName, roleId: roleId);
  }

  @override
  Future<void> assignViolationToPerson(String siteId, String violationId, String personId) async {
    if (assignError != null) throw assignError!;
    return super.assignViolationToPerson(siteId, violationId, personId);
  }

  @override
  Future<void> unassignViolation(String siteId, String violationId, String personId) async {
    if (unassignError != null) throw unassignError!;
    return super.unassignViolation(siteId, violationId, personId);
  }

  @override
  Future<Uint8List> exportMonthlyReport(String siteId, String month) async {
    if (exportError != null) throw exportError!;
    return super.exportMonthlyReport(siteId, month);
  }

  @override
  Future<TrackSession> startTracking(String siteId, String personId) async {
    if (startError != null) throw startError!;
    return super.startTracking(siteId, personId);
  }

  @override
  Future<void> stopTracking(String siteId, String personId) async {
    if (stopError != null) throw stopError!;
    return super.stopTracking(siteId, personId);
  }
}

class _FakeSiteRepository implements ISiteRepository {
  @override
  Future<List<Site>> getSites() async => const [
        Site(id: 's1', code: 'MAIN', name: 'Main Plant', timezone: 'Africa/Cairo', isActive: true),
      ];

  @override
  Future<Site> createSite({required String name, required String code, required String timezone, String? location}) =>
      throw UnimplementedError();
}

void main() {
  group('personErrorMessage', () {
    test('a ServerException surfaces only its message, never the type or status prefix', () {
      expect(personErrorMessage(const ServerException('business_id already enrolled', 409)),
          'business_id already enrolled');
      expect(personErrorMessage(const ServerException('The server could not complete this request.', 500)),
          'The server could not complete this request.');
    });

    test('a NetworkException maps to the shared generic fallback', () {
      // The shared errorMessage policy owns this mapping: network
      // failures carry server URLs and raw client text in their
      // message, so operators get the generic fallback, never the
      // raw text (and never the old strip's 'Networkoffline' garble).
      expect(personErrorMessage(const NetworkException('Connection timed out.')),
          'The server could not complete this request. Try again.');
    });

    test('auth, forbidden and validation exceptions surface only their message', () {
      expect(personErrorMessage(const AuthException('Session expired or unauthorized credentials')),
          'Session expired or unauthorized credentials');
      expect(personErrorMessage(const ForbiddenException('Access denied.')), 'Access denied.');
      expect(personErrorMessage(const ValidationException('Check the entered details.')), 'Check the entered details.');
    });

    test('a StateError surfaces its designed message without the Bad state prefix', () {
      expect(personErrorMessage(StateError('Person tracking is not connected yet')),
          'Person tracking is not connected yet');
    });

    test('a FormatException maps to the shared generic fallback', () {
      // Developer text, not operator copy, under the shared policy.
      expect(personErrorMessage(const FormatException('Unexpected character')),
          'The server could not complete this request. Try again.');
    });

    test('a plain Exception keeps the house strip behaviour', () {
      expect(personErrorMessage(Exception('plain failure')), 'plain failure');
    });
  });

  group('PersonsCubit error handling', () {
    test('createPerson failure returns the bare server message and keeps the loaded list', () async {
      final repo = _ScriptedPersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      repo.createError = const ServerException('business_id already enrolled', 409);
      final error = await cubit.createPerson('s1', businessId: 'EMP-p1', fullName: 'Dupe');
      expect(error, 'business_id already enrolled');
      expect((cubit.state as PersonsLoaded).persons.length, 2);
    });

    test('assignViolation network failure returns the shared generic fallback', () async {
      final repo = _ScriptedPersonRepository();
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      repo.assignError = const NetworkException('Connection timed out.');
      expect(await cubit.assignViolation('s1', 'v1', 'p2'),
          'The server could not complete this request. Try again.');
    });

    test('load can be retried after a failure and then succeeds', () async {
      final repo = FakePersonRepository()..deny = true;
      final cubit = PersonsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<PersonsError>());
      repo.deny = false;
      await cubit.load('s1');
      expect(cubit.state, isA<PersonsLoaded>());
    });
  });

  group('PersonDetailCubit error handling', () {
    test('unlinkViolation failure returns the bare server message and keeps the record loaded', () async {
      final repo = _ScriptedPersonRepository();
      final cubit = PersonDetailCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<PersonDetailLoaded>());
      repo.unassignError = const ServerException('The server could not complete this request.', 500);
      final error = await cubit.unlinkViolation('s1', 'v1');
      expect(error, 'The server could not complete this request.');
      expect(cubit.state, isA<PersonDetailLoaded>());
    });

    test('load can be retried after a failure and then succeeds', () async {
      final repo = FakePersonRepository()..deny = true;
      final cubit = PersonDetailCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<PersonDetailError>());
      repo.deny = false;
      await cubit.load('s1');
      expect(cubit.state, isA<PersonDetailLoaded>());
    });
  });

  group('PersonReportsCubit error handling', () {
    test('export failure returns the bare server message and keeps the report loaded', () async {
      final repo = _ScriptedPersonRepository();
      final cubit = PersonReportsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      repo.exportError = const ServerException('Report service unavailable', 503);
      final outcome = await cubit.export('s1');
      expect(outcome.bytes, isNull);
      expect(outcome.error, 'Report service unavailable');
      final state = cubit.state as PersonReportsLoaded;
      expect(state.exporting, isFalse);
    });

    test('load can be retried after a failure and then succeeds', () async {
      final repo = FakePersonRepository()..deny = true;
      final cubit = PersonReportsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      expect(cubit.state, isA<PersonReportsError>());
      repo.deny = false;
      await cubit.load('s1', '2026-12');
      expect(cubit.state, isA<PersonReportsLoaded>());
    });
  });

  group('PersonTrackCubit error handling', () {
    const notConnected =
        'Person tracking is not connected yet: the server has no track endpoints and no relay to the camera coordinator, so a designation cannot start from the app.';

    test('start returns the designed not-connected message without the Bad state prefix', () async {
      final repo = _ScriptedPersonRepository()..startError = StateError(notConnected);
      final cubit = PersonTrackCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      expect(await cubit.start('s1'), notConnected);
    });

    test('stop returns the designed not-connected message without the Bad state prefix', () async {
      final repo = _ScriptedPersonRepository()..stopError = StateError(notConnected);
      final cubit = PersonTrackCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      expect(await cubit.stop('s1'), notConnected);
    });

    test('load can be retried after a failure and then succeeds', () async {
      final repo = FakePersonRepository()..deny = true;
      final cubit = PersonTrackCubit(repository: repo, personId: 'p1');
      addTearDown(cubit.close);
      await cubit.load('s1');
      expect(cubit.state, isA<PersonTrackError>());
      repo.deny = false;
      await cubit.load('s1');
      expect(cubit.state, isA<PersonTrackLoaded>());
    });
  });

  testWidgets('person detail error can be retried from the screen refresh action', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1600));
    final siteCubit = SiteCubit(repository: _FakeSiteRepository());
    addTearDown(siteCubit.close);
    await siteCubit.loadSites();
    final repo = FakePersonRepository()..deny = true;
    sl.registerSingleton<IPersonRepository>(repo);
    addTearDown(() async => sl.reset());
    final personsCubit = PersonsCubit(repository: repo);
    addTearDown(personsCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<PersonsCubit>.value(value: personsCubit),
        ],
        child: const PersonDetailPage(personId: 'p1'),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person-detail-error')), findsOneWidget);
    expect(find.byKey(const Key('person-detail-refresh')), findsOneWidget);

    repo.deny = false;
    await tester.tap(find.byKey(const Key('person-detail-refresh')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('person-detail-error')), findsNothing);
    expect(find.byKey(const Key('person-detail-name')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
