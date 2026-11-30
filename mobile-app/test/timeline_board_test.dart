import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/timeline/presentation/widgets/timeline_board.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

void main() {
  for (final dark in [false, true]) {
    testWidgets('nearby events have a readable count, theme $dark', (t) async {
      final day = DateTime(2026, 11, 30);
      final events = List.generate(3, (i) => SurveillanceEvent(
        id: 'v$i', siteId: 's', cameraId: 'c', zoneId: 'z',
        eventType: 'zone_intrusion', severity: 'HIGH', state: 'NEW',
        confidence: 0.9, trackId: i, occurredAt: day.add(Duration(hours: 23, minutes: 50 + i)), metadata: const {},
      ));
      await t.pumpWidget(MaterialApp(theme: dark ? AppTheme.darkTheme : AppTheme.lightTheme,
        home: Scaffold(body: SizedBox(width: 700, child: TimelineBoard(
          cameras: const [Camera(id: 'c', siteId: 's', name: 'Camera', fpsTarget: 5, isActive: true, currentFPS: 0, healthStatus: 'DISCONNECTED')],
          events: events, dayStart: day, showNow: false,
        )))));
      await t.pumpAndSettle();
      expect(find.byKey(const Key('timeline-pill-v2')), findsOneWidget);
      expect(find.text(' +2'), findsOneWidget);
      final pill = t.getRect(find.byKey(const Key('timeline-pill-v2')));
      expect(pill.right, lessThanOrEqualTo(700));
      // The track must be tall enough to show the whole pill. A collapsed track clips it to a hairline.
      final track = find.ancestor(of: find.byKey(const Key('timeline-pill-v2')), matching: find.byType(Stack)).first;
      expect(t.getSize(track).height, greaterThanOrEqualTo(30));
      expect(t.takeException(), isNull);
    });
  }
}
