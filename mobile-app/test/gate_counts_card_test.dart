import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/gate_counts_card.dart';

void main() {
  test('line parsing and the in-side normal', () {
    expect(parseGateLine(null), isNull);
    expect(parseGateLine([0.1, 0.2, 0.3]), isNull);
    expect(parseGateLine([0.1, 0.5, 0.9, 0.5]), [0.1, 0.5, 0.9, 0.5]);
    // a line drawn left to right: "in" points up the picture (negative y)
    final n = gateInNormal([0.1, 0.5, 0.9, 0.5]);
    expect(n.dx, closeTo(0, 1e-9));
    expect(n.dy, closeTo(-1, 1e-9));
    expect(gateInNormal([0.5, 0.5, 0.5, 0.5]), Offset.zero);
  });

  testWidgets(
      'gate card: empty, numbers per shift and camera, draw and save a line, clear, error',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    var mode = 'empty';
    final saved = <List<double>?>[];
    var failSave = false;
    final asked = <int>[];
    Widget card() => MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: GateCountsCard(
          siteId: 's1',
          loader: (s, d) async {
            asked.add(d);
            if (mode == 'error') throw Exception('x');
            if (mode == 'empty') return {'cameras': [], 'shifts': []};
            return {
              'cameras': [
                {'camera_id': 'c1', 'in': 12, 'out': 4}
              ],
              'shifts': [
                {
                  'shift_id': 'a',
                  'name': 'Day',
                  'start': '06:00',
                  'end': '14:00',
                  'in': 12,
                  'out': 4
                }
              ]
            };
          },
          camerasLoader: (_) async => [
            {'camera_id': 'c1', 'name': 'Main gate'}
          ],
          lineLoader: (s, c) async => null,
          lineSaver: (s, c, l) async {
            if (failSave) throw Exception('403');
            saved.add(l);
          },
        ))));
    await tester.pumpWidget(card());
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-empty')), findsOneWidget);

    mode = 'data';
    await tester.tap(find.byKey(const ValueKey('gate-days-30')));
    await tester.pumpAndSettle();
    expect(asked.last, 30);
    expect(find.text('12 in'), findsNWidgets(2)); // shift row and camera row
    expect(find.text('+8'), findsNWidgets(2));
    expect(find.text('Main gate'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gate-edit')));
    await tester.pumpAndSettle();
    FilledButton save() =>
        tester.widget<FilledButton>(find.byKey(const ValueKey('gate-save')));
    expect(save().onPressed, isNull); // no line yet
    final canvas = find.byKey(const ValueKey('gate-canvas'));
    final r = tester.getRect(canvas);
    await tester.tapAt(Offset(r.left + r.width * 0.1, r.top + r.height * 0.5));
    await tester.tapAt(Offset(r.left + r.width * 0.9, r.top + r.height * 0.5));
    await tester.pumpAndSettle();
    expect(save().onPressed, isNotNull);
    await tester.tap(find.byKey(const ValueKey('gate-save')));
    await tester.pumpAndSettle();
    expect(saved.single!.length, 4);
    expect(saved.single![0], closeTo(0.1, 0.01));
    expect(saved.single![3], closeTo(0.5, 0.01));
    expect(find.byKey(const ValueKey('gate-note')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('gate-flip')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('gate-save')));
    await tester.pumpAndSettle();
    expect(saved.last![0], closeTo(0.9, 0.01)); // swapped

    await tester.tap(find.byKey(const ValueKey('gate-clear')));
    await tester.pumpAndSettle();
    expect(saved.last, isNull);

    failSave = true;
    await tester.tap(find.byKey(const ValueKey('gate-clear')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-line-error')), findsOneWidget);
  });

  testWidgets('gate card shows an error with retry', (tester) async {
    var fail = true;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: GateCountsCard(
                siteId: 's1',
                loader: (s, d) async {
                  if (fail) throw Exception('x');
                  return {'cameras': [], 'shifts': []};
                }))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-retry')), findsOneWidget);
    fail = false;
    await tester.tap(find.byKey(const ValueKey('gate-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gate-empty')), findsOneWidget);
  });
}
