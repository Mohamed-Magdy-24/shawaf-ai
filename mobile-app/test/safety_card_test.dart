import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/safety_card.dart';

void main() {
  test('status words never overstate a rule', () {
    expect(safetyStatusLabel('needs_model'), 'Needs a trained model');
    expect(safetyStatusLabel('pretrained'), contains('not tested on your cameras'));
    expect(safetyStatusLabel('heuristic'), contains('not measured'));
  });

  testWidgets(
      'safety card: honest rule status, switch only where available, confirm and dismiss signals, errors',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1400));
    final switched = <String>[];
    final reviewed = <String>[];
    var failReview = false;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: SafetyCard(
          siteId: 's1',
          rulesLoader: (_) async => {
            'rules': [
              {
                'key': 'fall',
                'title': 'Fall',
                'status': 'heuristic',
                'note': 'n1',
                'available': true,
                'enabled': false
              },
              {
                'key': 'fire_smoke',
                'title': 'Fire and smoke',
                'status': 'needs_model',
                'note': 'n2',
                'available': false,
                'enabled': false
              },
            ]
          },
          signalsLoader: (_) async => {
            'signals': [
              {
                'id': 'a1',
                'title': 'Fall',
                'camera_id': 'c1',
                'occurred_at': '2026-11-27T10:00:00Z',
                'status': 'needs_review'
              },
              {
                'id': 'a2',
                'title': 'Fall',
                'camera_id': 'c1',
                'occurred_at': '2026-11-27T09:00:00Z',
                'status': 'confirmed'
              },
            ]
          },
          ruleSetter: (s, r, e) async => switched.add('$r=$e'),
          reviewer: (s, id, st) async {
            if (failReview) throw Exception('x');
            reviewed.add('$id:$st');
          },
        )))));
    await tester.pumpAndSettle();
    expect(find.text('Needs a trained model'), findsOneWidget);
    Switch sw(String k) =>
        tester.widget<Switch>(find.byKey(ValueKey('safety-switch-$k')));
    expect(
        sw('fire_smoke').onChanged, isNull); // no model: cannot be switched on
    expect(sw('fall').onChanged, isNotNull);
    await tester.tap(find.byKey(const ValueKey('safety-switch-fall')));
    await tester.pumpAndSettle();
    expect(switched, ['fall=true']);
    expect(sw('fall').value, isTrue);

    expect(find.byKey(const ValueKey('safety-confirm-a2')), findsNothing);
    expect(find.text('Confirmed by a person'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('safety-confirm-a1')));
    await tester.pumpAndSettle();
    expect(reviewed, ['a1:confirmed']);
    expect(find.byKey(const ValueKey('safety-confirm-a1')), findsNothing);

    failReview = true;
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('safety-note')), findsNothing);
  });

  testWidgets('safety card empty state and error with retry', (tester) async {
    var fail = true;
    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: SafetyCard(
                    siteId: 's1',
                    rulesLoader: (_) async {
                      if (fail) throw Exception('x');
                      return {'rules': []};
                    },
                    signalsLoader: (_) async => {'signals': []})))));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('safety-retry')), findsOneWidget);
    fail = false;
    await tester.tap(find.byKey(const ValueKey('safety-retry')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('safety-empty')), findsOneWidget);
  });
}
