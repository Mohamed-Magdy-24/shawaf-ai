import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/data/repositories/settings_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/shifts_settings_card.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/zone_shifts_card.dart';

class _FakeApi implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
  List<Map<String, String>> saved = [];
  bool failPut = false;
  Map<String, dynamic>? lastBody;
  @override
  Future<dynamic> get(String endpoint,
          {Map<String, String>? queryParams}) async =>
      {'shifts': saved};
  @override
  Future<dynamic> put(String endpoint, {dynamic body}) async {
    if (failPut) throw Exception('403');
    lastBody = Map<String, dynamic>.from(body as Map);
    saved = [
      for (final s in (body['shifts'] as List))
        Map<String, String>.from(s as Map)
    ];
    return {'shifts': saved};
  }

  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  test('shift input rules', () {
    expect(isClock('06:00'), isTrue);
    expect(isClock('24:00'), isFalse);
    expect(isClock('6:00'), isFalse);
    expect(shiftsProblem([]), isNull);
    expect(
        shiftsProblem([
          {'name': '', 'start': '06:00', 'end': '14:00'}
        ]),
        contains('name'));
    expect(
        shiftsProblem([
          {'name': 'A', 'start': '06:00', 'end': '06:00'}
        ]),
        contains('same time'));
    expect(
        shiftsProblem([
          {'name': 'A', 'start': '06:00', 'end': '14:00'},
          {'name': 'a', 'start': '14:00', 'end': '22:00'}
        ]),
        contains('same name'));
    expect(
        shiftsProblem([
          {'name': 'Night', 'start': '22:00', 'end': '06:00'}
        ]),
        isNull);
  });

  testWidgets(
      'settings card starts empty, adds, validates, saves to the server, and reports a refused save',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    final api = _FakeApi();
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: ShiftsSettingsCard(siteId: 's1', repository: SettingsRepositoryImpl(apiClient: api))))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('shifts-empty')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shift-add')));
    await tester.pump();
    await tester.tap(
        find.byKey(const ValueKey('shift-save'))); // empty row: refused locally
    await tester.pump();
    expect(find.byKey(const ValueKey('shift-error')), findsOneWidget);
    expect(api.lastBody, isNull);
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'Night');
    await tester.enterText(fields.at(1), '22:00');
    await tester.enterText(fields.at(2), '06:00');
    await tester.tap(find.byKey(const ValueKey('shift-save')));
    await tester.pumpAndSettle();
    expect(api.lastBody!['shifts'], [
      {'name': 'Night', 'start': '22:00', 'end': '06:00'}
    ]);
    expect(find.byKey(const ValueKey('shift-note')), findsOneWidget);
    api.failPut = true;
    await tester.tap(find.byKey(const ValueKey('shift-save')));
    await tester.pumpAndSettle();
    expect(find.textContaining('administrator'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('shift-remove-0')));
    await tester.pump();
    expect(find.byKey(const ValueKey('shifts-empty')), findsOneWidget);
  });

  testWidgets(
      'shift occupancy card shows real percentages, and the empty and error states',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 900));
    var mode = 'data';
    Future<Map<String, dynamic>> loader(String site, int days) async {
      if (mode == 'error') throw Exception('x');
      return {
        'shifts': mode == 'none'
            ? []
            : [
                {
                  'name': 'Night',
                  'start': '22:00',
                  'end': '06:00',
                  'zones': [
                    {
                      'zone_name': 'Press line',
                      'occupancy_pct': 37.5,
                      'occupied_minutes': 180.0
                    }
                  ]
                },
                {'name': 'Day', 'start': '06:00', 'end': '14:00', 'zones': []},
              ]
      };
    }

    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: ZoneShiftsCard(siteId: 's1', loader: loader)))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Night'), findsOneWidget);
    expect(find.text('38% · 180 min'), findsOneWidget);
    expect(find.text('No zones drawn yet.'), findsOneWidget);
    mode = 'none';
    await tester.tap(find.byKey(const ValueKey('zone-shifts-30')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zone-shifts-empty')), findsOneWidget);
    mode = 'error';
    await tester.tap(find.byKey(const ValueKey('zone-shifts-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zone-shifts-retry')), findsOneWidget);
  });
}
