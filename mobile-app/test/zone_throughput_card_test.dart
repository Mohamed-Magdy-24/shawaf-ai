import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/zone_throughput_card.dart';

Widget _host(ZoneThroughputLoader l) => MaterialApp(
    home: Scaffold(
        body: SingleChildScrollView(
            child: ZoneThroughputCard(siteId: 's', loader: l))));

Map<String, dynamic> _z(String name, int visits, double occ) => {
      'zone_id': name,
      'zone_name': name,
      'visits': visits,
      'occupied_seconds': occ,
      'avg_visit_seconds': visits == 0 ? 0 : occ / visits
    };

void main() {
  testWidgets('busiest zone is first and the numbers are the server ones',
      (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'zones': [
            _z('Packing', 3, 600),
            _z('Press line', 9, 1800),
            _z('Quiet', 0, 0)
          ]
        }));
    await t.pumpAndSettle();
    final first = find.descendant(
        of: find.byKey(const ValueKey('zt-row-0')),
        matching: find.text('Press line'));
    expect(first, findsOneWidget);
    expect(find.text('9'), findsOneWidget);
    expect(find.text('0'), findsOneWidget);
  });

  testWidgets('switching to time shows durations', (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'zones': [_z('Press line', 9, 1800)]
        }));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const ValueKey('zt-metric-occupied_seconds')));
    await t.pumpAndSettle();
    expect(find.text('30 min'), findsWidgets);
  });

  testWidgets('no zones has its own empty state', (t) async {
    await t.pumpWidget(_host((s, d) async => {'available': true, 'zones': []}));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('zt-no-zones')), findsOneWidget);
  });

  testWidgets('zones without activity say so', (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'zones': [_z('Quiet', 0, 0)]
        }));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('zt-empty')), findsOneWidget);
  });
}
