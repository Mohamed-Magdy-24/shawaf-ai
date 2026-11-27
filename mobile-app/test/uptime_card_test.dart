import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/uptime_card.dart';

Widget _host(UptimeLoader l) => MaterialApp(
    home: Scaffold(
        body:
            SingleChildScrollView(child: UptimeCard(siteId: 's', loader: l))));

void main() {
  test('uptime text never rounds up to 100', () {
    expect(formatUptime(99.96), '99.9%');
    expect(formatUptime(100), '100%');
    expect(formatUptime(0), '0.0%');
  });

  testWidgets('shows a row and percentage per camera from the loader',
      (t) async {
    await t.pumpWidget(_host((s, d) async => {
          'available': true,
          'days': d,
          'cameras': [
            {'camera_id': 'cam_a', 'uptime_pct': 87.5}
          ]
        }));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('uptime-cam-cam_a')), findsOneWidget);
    expect(find.text('87.5%'), findsOneWidget);
  });

  testWidgets('empty history shows the designed empty state', (t) async {
    await t.pumpWidget(
        _host((s, d) async => {'available': true, 'days': d, 'cameras': []}));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('uptime-empty')), findsOneWidget);
  });

  testWidgets('a failing load shows retry', (t) async {
    await t.pumpWidget(_host((s, d) async => throw Exception('x')));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('uptime-retry')), findsOneWidget);
  });
}
