import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_report.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_reports_cubit.dart';

import 'persons_fake_repository.dart';

MonthlyPersonReport sampleReport() => const MonthlyPersonReport(
      siteId: 's1',
      month: '2026-12',
      rows: [
        PersonReportRow(
          personId: 'p2',
          businessId: 'EMP-p2',
          fullName: 'Mona Ali',
          total: 5,
          byType: {'ppe.missing': 3, 'restricted_zone.entry.detected': 2},
        ),
        PersonReportRow(
          personId: 'p1',
          businessId: 'EMP-p1',
          fullName: 'Ahmed Samy',
          total: 1,
          byType: {'ppe.missing': 1},
        ),
      ],
      unknown: UnknownPersonsSummary(total: 2, byType: {'smoking.detected': 2}),
      unknownDwell: [
        UnknownDwellRow(clusterRef: 'cluster-7', visits: 3, totalSec: 1500, overThreshold: 1, longestSec: 900),
      ],
    );

void main() {
  group('PersonReportsCubit', () {
    test('load emits the report with repeat offenders first and the unknown sections kept', () async {
      final cubit = PersonReportsCubit(repository: FakePersonRepository()..report = sampleReport());
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      final state = cubit.state;
      expect(state, isA<PersonReportsLoaded>());
      final report = (state as PersonReportsLoaded).report;
      expect(report.rows.first.fullName, 'Mona Ali');
      expect(report.rows.first.isRepeatOffender, isTrue);
      expect(report.rows.last.isRepeatOffender, isFalse);
      expect(report.unknown.total, 2);
      expect(report.unknownDwell.single.clusterRef, 'cluster-7');
      expect(report.totalViolations, 8);
    });

    test('load failure emits PersonReportsError', () async {
      final cubit = PersonReportsCubit(repository: FakePersonRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      expect(cubit.state, isA<PersonReportsError>());
    });

    test('export returns the xlsx bytes and clears the exporting flag', () async {
      final cubit = PersonReportsCubit(repository: FakePersonRepository()..report = sampleReport());
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      final outcome = await cubit.export('s1');
      expect(outcome.error, isNull);
      expect(outcome.bytes, isNotNull);
      final state = cubit.state as PersonReportsLoaded;
      expect(state.exporting, isFalse);
    });

    test('export failure returns the message and keeps the report loaded', () async {
      final repo = FakePersonRepository()..report = sampleReport();
      final cubit = PersonReportsCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('s1', '2026-12');
      repo.deny = true;
      final outcome = await cubit.export('s1');
      expect(outcome.bytes, isNull);
      expect(outcome.error, contains('export failed'));
      expect(cubit.state, isA<PersonReportsLoaded>());
    });

    test('month shifting crosses year boundaries', () {
      expect(PersonReportsCubit.shiftMonth('2026-12', 1), '2027-01');
      expect(PersonReportsCubit.shiftMonth('2026-01', -1), '2025-12');
      expect(PersonReportsCubit.shiftMonth('2026-06', 0), '2026-06');
    });
  });
}
