import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/dwell_episode.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_report.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/person_repository.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/person_reports_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/persons_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/person_detail_page.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/person_reports_page.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

import 'persons_fake_repository.dart';

class _FakeSiteRepository implements ISiteRepository {
  @override
  Future<List<Site>> getSites() async => const [
        Site(id: 's1', code: 'MAIN', name: 'Main Plant', timezone: 'Africa/Cairo', isActive: true),
      ];

  @override
  Future<Site> createSite({required String name, required String code, required String timezone, String? location}) =>
      throw UnimplementedError();
}

Future<SiteCubit> _siteCubit() async {
  final cubit = SiteCubit(repository: _FakeSiteRepository());
  await cubit.loadSites();
  return cubit;
}

MonthlyPersonReport _report() => MonthlyPersonReport(
      siteId: 's1',
      month: PersonReportsCubit.currentMonth(),
      rows: const [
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
      unknown: const UnknownPersonsSummary(total: 2, byType: {'smoking.detected': 2}),
      unknownDwell: const [
        UnknownDwellRow(clusterRef: 'cluster-7', visits: 3, totalSec: 1500, overThreshold: 1, longestSec: 900),
      ],
    );

void main() {
  testWidgets('reports page lists persons repeat-offender first, unknown persons, and the export action', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1400));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final reportsCubit = PersonReportsCubit(repository: FakePersonRepository()..report = _report());
    addTearDown(reportsCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<PersonReportsCubit>.value(value: reportsCubit),
        ],
        child: const Scaffold(body: PersonReportsPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Person reports'), findsOneWidget);
    expect(find.byKey(const Key('person-reports-export')), findsOneWidget);
    expect(find.byKey(const Key('report-row-p2')), findsOneWidget);
    expect(find.byKey(const Key('report-row-p1')), findsOneWidget);
    // Repeat offenders are labelled; a single violation is not.
    expect(find.text('Repeat offender'), findsOneWidget);
    expect(find.text('Mona Ali'), findsOneWidget);
    expect(find.textContaining('ppe missing ×3'), findsOneWidget);
    // Unknown-person violations are listed, not hidden.
    expect(find.text('Unknown persons'), findsOneWidget);
    expect(find.byKey(const Key('report-unknown')), findsOneWidget);
    expect(find.byKey(const Key('report-unknown-dwell-cluster-7')), findsOneWidget);
    expect(find.text('8 violations in this month'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('person detail shows the profile, violations with evidence, and dwell history', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1600));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final repo = FakePersonRepository()
      ..violations = [
        SurveillanceEvent(
          id: 'v1',
          siteId: 's1',
          cameraId: 'cam-1',
          zoneId: 'z1',
          eventType: 'ppe.missing',
          severity: 'SEV2',
          state: 'NEW',
          confidence: 0.9,
          trackId: 1,
          occurredAt: DateTime.utc(2026, 12, 3, 10, 30),
          metadata: const {'camera_name': 'Packing line'},
        ),
      ]
      ..dwell = const PersonDwell(
        summary: DwellSummary(visits: 3, totalDurationSec: 1500, overThresholdCount: 1, longestDurationSec: 900),
        episodes: [
          DwellEpisode(id: 'd1', doorId: 'door-1', doorName: 'Bathroom', durationSec: 900, overThreshold: true),
        ],
      );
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

    expect(find.byKey(const Key('person-detail-name')), findsOneWidget);
    expect(find.text('Ahmed Samy'), findsOneWidget);
    expect(find.text('ID EMP-p1'), findsOneWidget);
    expect(find.byKey(const Key('person-detail-track')), findsOneWidget);
    expect(find.byKey(const Key('person-violation-v1')), findsOneWidget);
    expect(find.text('ppe missing'), findsOneWidget);

    // Expanding the violation shows its snapshot and clip evidence areas.
    await tester.tap(find.byKey(const Key('person-violation-v1')));
    await tester.pumpAndSettle();
    expect(find.text('No snapshot available for this violation'), findsOneWidget);
    expect(find.text('Clip service not available'), findsOneWidget);

    // Dwell history: totals and the over-threshold episode are visible.
    expect(find.byKey(const Key('person-detail-dwell')), findsOneWidget);
    expect(find.text('Dwell history'), findsOneWidget);
    expect(find.text('Visits'), findsOneWidget);
    expect(find.text('Over the limit'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
