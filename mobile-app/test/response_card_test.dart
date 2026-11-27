import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/response_card.dart';

void main() {
  test('durations read like a person would say them', () {
    expect(formatDuration(45), '45 s');
    expect(formatDuration(60), '1 min');
    expect(formatDuration(125), '2 min 5 s');
    expect(formatDuration(3600), '1 h');
    expect(formatDuration(4800), '1 h 20 min');
  });

  testWidgets('response card: empty, numbers, dash when nobody answered, retry',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1200));
    var mode = 'empty';
    final asked = <int>[];
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: ResponseCard(
                    siteId: 's1',
                    loader: (s, d) async {
                      asked.add(d);
                      if (mode == 'error') throw Exception('x');
                      if (mode == 'empty') return {'total': 0};
                      return {
                        'total': 5,
                        'answered': mode == 'none' ? 0 : 3,
                        'unanswered': 2,
                        'overdue': 1,
                        'median_response_sec': mode == 'none' ? 0 : 125,
                        'shifts': [
                          {
                            'shift_id': 'a',
                            'name': 'Day',
                            'start': '06:00',
                            'end': '14:00',
                            'violations': 4
                          }
                        ],
                        'cameras': [
                          {'camera_id': 'cam-1', 'violations': 5}
                        ]
                      };
                    })))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-empty')), findsOneWidget);
    mode = 'data';
    await tester.tap(find.byKey(const ValueKey('resp-days-30')));
    await tester.pumpAndSettle();
    expect(asked.last, 30);
    expect(find.text('2 min 5 s'), findsOneWidget);
    expect(find.byKey(const ValueKey('resp-shift-a')), findsOneWidget);
    expect(find.byKey(const ValueKey('resp-cam-cam-1')), findsOneWidget);
    mode = 'none';
    await tester.tap(find.byKey(const ValueKey('resp-days-1')));
    await tester.pumpAndSettle();
    expect(find.text('-'), findsOneWidget); // nobody answered: no invented zero
    mode = 'error';
    await tester.tap(find.byKey(const ValueKey('resp-days-7')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-retry')), findsOneWidget);
    mode = 'data';
    await tester.tap(find.byKey(const ValueKey('resp-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('resp-total')), findsOneWidget);
  });
}
