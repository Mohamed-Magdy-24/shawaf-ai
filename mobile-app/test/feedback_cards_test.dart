import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/widgets/alarm_verdict_card.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/feedback_accuracy_card.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/training_guide_card.dart';

Widget host(Widget child) => MaterialApp(theme: AppTheme.darkTheme, home: Scaffold(body: SingleChildScrollView(child: child)));

void main() {
  testWidgets('verdict card: shows the saved answer, saves a new one, reports a failed save', (tester) async {
    final saved = <String>[];
    var fail = false;
    await tester.pumpWidget(host(AlarmVerdictCard(
      violationId: 'v1',
      loader: (id) async => const AlarmVerdict('wrong', 'dismissed'),
      saver: (id, verdict) async {
        if (fail) throw Exception('403');
        saved.add('$id:$verdict');
        return AlarmVerdict(verdict, 'operator');
      },
    )));
    await tester.pumpAndSettle();
    expect(find.text('Marked wrong (dismissed as a false alarm)'), findsOneWidget);

    await tester.tap(find.byKey(const Key('verdict-correct')));
    await tester.pumpAndSettle();
    expect(saved, ['v1:correct']);
    expect(find.text('Marked correct'), findsOneWidget);

    fail = true;
    await tester.tap(find.byKey(const Key('verdict-wrong')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('verdict-error')), findsOneWidget);
    expect(find.text('Marked correct'), findsOneWidget, reason: 'a failed save must not change what is shown');
  });

  testWidgets('verdict card: no answer yet when the loader fails', (tester) async {
    await tester.pumpWidget(host(AlarmVerdictCard(violationId: 'v1', loader: (id) async => throw Exception('x'))));
    await tester.pumpAndSettle();
    expect(find.text('No answer yet'), findsOneWidget);
  });

  testWidgets('accuracy card: empty, numbers and error', (tester) async {
    var mode = 'empty';
    Widget card() => host(FeedbackAccuracyCard(
        siteId: 's1',
        loader: (s) async {
          if (mode == 'error') throw Exception('x');
          if (mode == 'empty') return {'types': []};
          return {
            'types': [
              {'type': 'ppe.missing.helmet', 'correct': 3, 'wrong': 1, 'reviewed': 4, 'total': 10, 'accuracy': 0.75},
              {'type': 'fire', 'correct': 0, 'wrong': 0, 'reviewed': 0, 'total': 2, 'accuracy': null},
            ]
          };
        }));
    await tester.pumpWidget(card());
    await tester.pumpAndSettle();
    expect(find.textContaining('No alarm has been judged yet'), findsOneWidget);

    mode = 'data';
    await tester.pumpWidget(host(FeedbackAccuracyCard(key: UniqueKey(), siteId: 's1', loader: (s) async => {
          'types': [
            {'type': 'ppe.missing.helmet', 'correct': 3, 'wrong': 1, 'reviewed': 4, 'total': 10, 'accuracy': 0.75},
            {'type': 'fire', 'correct': 0, 'wrong': 0, 'reviewed': 0, 'total': 2, 'accuracy': null},
          ]
        })));
    await tester.pumpAndSettle();
    expect(find.text('ppe.missing.helmet'), findsOneWidget);
    expect(find.textContaining('75% correct  (3 of 4, 10 alarms)'), findsOneWidget);
    expect(find.text('fire'), findsNothing, reason: 'a type nobody judged shows no percentage');

    await tester.pumpWidget(host(FeedbackAccuracyCard(key: UniqueKey(), siteId: 's1', loader: (s) async => throw Exception('x'))));
    await tester.pumpAndSettle();
    expect(find.text('Could not load the answers.'), findsOneWidget);
  });

  testWidgets('training guide: every part is listed with its steps', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1600));
    await tester.pumpWidget(host(const TrainingGuideCard()));
    for (final p in trainingGuideParts) {
      expect(find.text(p.title), findsOneWidget);
    }
    expect(find.textContaining('Correct alarm or Wrong alarm'), findsOneWidget);
    expect(find.textContaining('registry rollback'), findsOneWidget);
  });
}
