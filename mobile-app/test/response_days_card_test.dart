import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/response_days_card.dart';

Widget _host(ResponseDaysLoader l) => MaterialApp(
    home: Scaffold(
        body: SingleChildScrollView(
            child: ResponseDaysCard(siteId: 's', loader: l))));

Map<String, dynamic> _d(String day, int alerts, double ans, double close) => {
      'day': day,
      'alerts': alerts,
      'answered': alerts,
      'closed': alerts,
      'median_answer_sec': ans,
      'median_close_sec': close
    };

void main() {
  test('durations read like a person would say them', () {
    expect(responseDuration(0), '-');
    expect(responseDuration(42), '42 s');
    expect(responseDuration(240), '4 min');
    expect(responseDuration(3900), '1 h 05 min');
  });

  testWidgets('draws one bar per day with the real counts', (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'series': [
            _d('2026-11-25', 2, 60, 600),
            _d('2026-11-26', 4, 120, 900)
          ]
        }));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-bar-0')), findsOneWidget);
    expect(find.byKey(const ValueKey('resp-bar-1')), findsOneWidget);
    expect(
        find.textContaining('6 alerts, 6 answered, 6 closed, 0 still waiting'),
        findsOneWidget);
  });

  testWidgets('no alerts shows the empty state', (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'series': [_d('2026-11-25', 0, 0, 0)]
        }));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-empty')), findsOneWidget);
  });

  testWidgets('a failed load shows a retry that works', (t) async {
    var n = 0;
    await t.pumpWidget(_host((s, d) async {
      n++;
      if (n == 1) throw Exception('x');
      return {
        'available': true,
        'series': [_d('2026-11-25', 1, 30, 60)]
      };
    }));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('resp-retry')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-bar-0')), findsOneWidget);
  });
}
