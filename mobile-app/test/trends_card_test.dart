import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/trends_card.dart';

Widget _host(TrendsLoader l, {TrendsExporter? e}) => MaterialApp(
    home: Scaffold(
        body: SingleChildScrollView(
            child: TrendsCard(siteId: 's', loader: l, exporter: e))));

Map<String, dynamic> _w(String d, int alerts) => {
      'week_start': d,
      'alerts': alerts,
      'median_response_sec': 0,
      'safety_signals': 0,
      'occupied_person_hours': 0,
      'gate_in': 0
    };

void main() {
  test('week over week text', () {
    expect(weekOverWeek(12, 10), 'up 20% on last week');
    expect(weekOverWeek(5, 10), 'down 50% on last week');
    expect(weekOverWeek(10, 10), 'same as last week');
    expect(weekOverWeek(3, 0), isNull);
  });

  testWidgets('shows this week, the change and a bar per week', (t) async {
    await t.pumpWidget(_host((s, w) async => {
          'available': true,
          'weeks': [_w('2026-11-09', 10), _w('2026-11-16', 20)]
        }));
    await t.pumpAndSettle();
    expect(t.widget<Text>(find.byKey(const ValueKey('trend-now'))).data, '20');
    expect(find.textContaining('up 100% on last week'), findsOneWidget);
    expect(find.byKey(const ValueKey('trend-bar-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('trend-bar-1')), findsOneWidget);
  });

  testWidgets('no data shows the empty state', (t) async {
    await t.pumpWidget(_host((s, w) async => {
          'available': true,
          'weeks': [_w('2026-11-09', 0), _w('2026-11-16', 0)]
        }));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('trend-empty')), findsOneWidget);
  });

  testWidgets('export button calls the exporter', (t) async {
    var n = 0;
    await t.pumpWidget(_host(
        (s, w) async => {
              'available': true,
              'weeks': [_w('2026-11-09', 1), _w('2026-11-16', 2)]
            }, e: (s, w) async {
      n++;
      return 'x.csv';
    }));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('trend-export')));
    await t.pump();
    await t.pump(const Duration(milliseconds: 50));
    expect(n, 1);
    await t.pump(const Duration(seconds: 10));
  });

  testWidgets('failure shows retry', (t) async {
    await t.pumpWidget(_host((s, w) async => throw Exception('x')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('trend-retry')), findsOneWidget);
  });
}
