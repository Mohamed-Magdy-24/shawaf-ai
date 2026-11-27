import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/widgets/site_error_view.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _Repo implements ISiteRepository {
  final List<Site> sites = [
    const Site(id: 'a', code: 'AAA', name: 'First', timezone: 'Africa/Cairo', isActive: true)
  ];
  @override
  Future<List<Site>> getSites() async => List.of(sites);
  @override
  Future<Site> createSite(
      {required String name,
      required String code,
      required String timezone,
      String? location}) async {
    final s = Site(id: 'b', code: code, name: name, timezone: timezone, isActive: true);
    sites.add(s);
    return s;
  }
}

void main() {
  testWidgets('adding a second site creates it, selects it, and the switcher can go back',
      (tester) async {
    final cubit = SiteCubit(repository: _Repo());
    await cubit.loadSites();
    var done = false;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: BlocProvider.value(
            value: cubit,
            child: CreateSiteForm(title: 'Add a site', onCreated: () => done = true)),
      ),
    ));
    expect(find.text('Add a site'), findsOneWidget);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Second factory');
    await tester.enterText(fields.at(1), 'BBB');
    await tester.enterText(fields.at(2), 'Africa/Cairo');
    await tester.tap(find.text('CREATE SITE'));
    await tester.pumpAndSettle();
    expect(done, isTrue);
    final st = cubit.state as SiteLoaded;
    expect(st.sites.map((s) => s.code), ['AAA', 'BBB']);
    expect(st.selectedSite.code, 'BBB');
    cubit.selectSite('AAA');
    expect((cubit.state as SiteLoaded).selectedSite.code, 'AAA');
  });
}
