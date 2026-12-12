import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_role.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/role_matrix_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/cubit/roles_cubit.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/role_matrix_page.dart';
import 'package:shawaf_ai_mobile/features/persons/presentation/pages/roles_page.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

import 'person_roles_cubit_test.dart' show FakeZonesRepositoryForWidgets;
import 'person_roles_fake_repository.dart';

class _FakeSiteRepository implements ISiteRepository {
  @override
  Future<List<Site>> getSites() async => const [
        Site(
            id: 's1',
            code: 'MAIN',
            name: 'Main Plant',
            timezone: 'Africa/Cairo',
            isActive: true),
      ];

  @override
  Future<Site> createSite(
          {required String name,
          required String code,
          required String timezone,
          String? location}) =>
      throw UnimplementedError();
}

Future<SiteCubit> _siteCubit() async {
  final cubit = SiteCubit(repository: _FakeSiteRepository());
  await cubit.loadSites();
  return cubit;
}

void main() {
  testWidgets('roles page shows mode, shadow preview and role cards',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1600));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final rolesCubit = RolesCubit(repository: FakePersonRoleRepository());
    addTearDown(rolesCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<RolesCubit>.value(value: rolesCubit),
        ],
        child: const Scaffold(body: RolesPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Roles'), findsOneWidget);
    expect(find.byKey(const Key('roles-add')), findsOneWidget);
    expect(find.byKey(const Key('roles-mode')), findsOneWidget);
    // Shadow preview from the fake summary: would-be violations are
    // counted and named, nobody is accused.
    expect(find.textContaining('Zone access denied'), findsWidgets);
    expect(find.byKey(const Key('role-card-r-worker')), findsOneWidget);
    expect(find.byKey(const Key('role-card-r-mgmt')), findsOneWidget);
    expect(find.text('Worker'), findsWidgets);
    expect(find.text('Management'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('settings card edits visitor role and severity, then saves',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 2400));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final repo = FakePersonRoleRepository();
    final rolesCubit = RolesCubit(repository: repo);
    addTearDown(rolesCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<RolesCubit>.value(value: rolesCubit),
        ],
        child: const Scaffold(body: RolesPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Visitors and unknown-person severity'),
        findsOneWidget);
    // The fake settings pin restricted entry to critical (its seed)
    // and designate the Visitor role.
    expect(find.text('Visitor role'), findsOneWidget);
    expect(find.text('Default (Critical)'), findsOneWidget);
    expect(find.text('Default (Elevated)'), findsOneWidget);
    // Nothing edited yet: no save bar.
    expect(find.byKey(const Key('roles-settings-save')), findsNothing);

    // Pin PPE-required severity to Critical (the last Critical pill
    // belongs to a later row, so tap within the PPE row's pills by
    // scrolling it into view first).
    await tester.scrollUntilVisible(find.text('PPE required'), 300);
    await tester.pumpAndSettle();
    final ppeRow = find.ancestor(
      of: find.text('PPE required'),
      matching: find.byType(Column),
    );
    await tester.tap(find.descendant(
      of: ppeRow.first,
      matching: find.text('Critical'),
    ));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('roles-settings-save')), findsOneWidget);

    await tester.tap(find.byKey(const Key('roles-settings-save')));
    await tester.pumpAndSettle();

    // Full payload: mode preserved, visitor role kept, both severity
    // pins sent (the pre-existing restricted-entry pin rides along).
    expect(repo.lastSettingsWrite?.mode, RoleMode.shadow);
    expect(repo.lastSettingsWrite?.visitorRoleId, 'r-visitor');
    expect(repo.lastSettingsWrite?.severity, {
      'restricted_entry': 'critical',
      'ppe_required': 'critical',
    });
    expect(find.byKey(const Key('roles-settings-save')), findsNothing);
    // Let the success toast's timer expire before teardown.
    await tester.pump(const Duration(seconds: 5));
    expect(tester.takeException(), isNull);
  });

  testWidgets('roles page error state is honest', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final repo = FakePersonRoleRepository()..deny = true;
    final rolesCubit = RolesCubit(repository: repo);
    addTearDown(rolesCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<RolesCubit>.value(value: rolesCubit),
        ],
        child: const Scaffold(body: RolesPage()),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('roles-error')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('matrix page edits a zone-type cell and saves', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1366, 1800));
    final siteCubit = await _siteCubit();
    addTearDown(siteCubit.close);
    final repo = FakePersonRoleRepository();
    final matrixCubit = RoleMatrixCubit(
      repository: repo,
      zonesRepository: FakeZonesRepositoryForWidgets(),
    );
    addTearDown(matrixCubit.close);

    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.current,
      home: MultiBlocProvider(
        providers: [
          BlocProvider<SiteCubit>.value(value: siteCubit),
          BlocProvider<RoleMatrixCubit>.value(value: matrixCubit),
        ],
        child: RoleMatrixPage(roleId: 'r-worker', seed: role('r-worker')),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Worker'), findsWidgets);
    expect(find.text('PPE required'), findsWidgets);
    // Specific-zone cards sit below the zone-type section in the list.
    await tester.scrollUntilVisible(find.text('Line 1'), 300);
    expect(find.text('Line 1'), findsWidgets);
    expect(find.byKey(const Key('matrix-save')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
