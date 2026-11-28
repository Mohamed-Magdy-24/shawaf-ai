import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/zone_hours_card.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/zone_occupancy_card.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/detection_overlay.dart';

void main() {
  test('durations format as mm:ss and h:mm:ss', () {
    expect(formatDwell(0), '00:00');
    expect(formatDwell(75.9), '01:15');
    expect(formatDwell(3725), '1:02:05');
    expect(formatDwell(-3), '00:00');
    expect(formatSpan(754), '12:34');
    expect(formatSpan(7500), '2h 05m');
  });

  test(
      'labels: worker with name, visitor, and plain person; time in zone only when inside',
      () {
    OverlayPerson p(
            {String? emp,
            String? name,
            String role = 'person',
            double? dwell}) =>
        OverlayPerson(0, 0, 1, 1, .9, 4, dwell != null,
            employeeId: emp, employeeName: name, role: role, dwellSec: dwell);
    expect(overlayLabel(p(emp: 'E1', name: 'Sara', role: 'worker', dwell: 134)),
        ' Worker · Sara · lead to confirm · 02:14 ');
    expect(overlayLabel(p(role: 'visitor', dwell: 35)), ' Visitor · 00:35 ');
    expect(overlayLabel(p()), ' Person ID: Unknown · Dept: Unknown ');
  });

  test('zone chip: occupied, empty after use, empty since watching began', () {
    ZoneTimerState z(bool occ, bool seen, int n, double s, double w) =>
        ZoneTimerState(
            occupied: occ,
            seenOccupied: seen,
            people: n,
            stateSec: s,
            watchingSec: w);
    expect(zoneChipText(z(true, true, 2, 192, 500)),
        'Zone occupied 03:12 · 2 people');
    expect(zoneChipText(z(true, true, 1, 5, 500)),
        'Zone occupied 00:05 · 1 person');
    expect(zoneChipText(z(false, true, 0, 760, 900)), 'Zone empty 12:40');
    expect(zoneChipText(z(false, false, 0, 60, 60)), contains('nobody seen'));
  });

  test(
      'overlay parses role, dwell and the zone timer, and tolerates old workers without them',
      () {
    final o = LiveOverlay.parse({
      'overlay': {
        'frame_width': 100,
        'frame_height': 50,
        'age_ms': 10,
        'polygon': [],
        'zone_timer': {
          'occupied': true,
          'seen_occupied': true,
          'people': 1,
          'state_sec': 12.5,
          'watching_sec': 30
        },
        'detections': [
          {
            'x1': 0,
            'y1': 0,
            'x2': .5,
            'y2': .5,
            'confidence': .8,
            'track_id': 3,
            'in_zone': true,
            'role': 'visitor',
            'dwell_sec': 12.5
          },
        ]
      }
    })!;
    expect(o.people.single.role, 'visitor');
    expect(o.people.single.dwellSec, 12.5);
    expect(o.zoneTimer!.occupied, isTrue);
    final old = LiveOverlay.parse({
      'overlay': {
        'frame_width': 1,
        'frame_height': 1,
        'age_ms': 1,
        'detections': [
          {'x1': 0, 'y1': 0, 'x2': 1, 'y2': 1, 'confidence': .5, 'track_id': 1}
        ]
      }
    })!;
    expect(old.people.single.role, 'person');
    expect(old.zoneTimer, isNull);
  });

  testWidgets(
      'occupancy card shows real rows, zeros for an unused zone, switches window, and shows empty and error states',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    final asked = <String>[];
    var mode = 'rows';
    Future<Map<String, dynamic>> loader(String site, String w) async {
      asked.add(w);
      if (mode == 'error') throw Exception('x');
      return {
        'zones': mode == 'empty'
            ? []
            : [
                {
                  'zone_id': 'a',
                  'zone_name': 'Press line',
                  'occupied_seconds': 754,
                  'occupancy_pct': 42.3,
                  'visits': 6,
                  'avg_dwell_seconds': 95
                },
                {
                  'zone_id': 'b',
                  'zone_name': 'Packing',
                  'occupied_seconds': 0,
                  'occupancy_pct': 0,
                  'visits': 0,
                  'avg_dwell_seconds': 0
                },
              ]
      };
    }

    Widget app() => MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: ZoneOccupancyCard(siteId: 's1', loader: loader))));
    await tester.pumpWidget(app());
    await tester.pumpAndSettle();
    expect(find.text('Press line'), findsOneWidget);
    expect(find.text('12:34 · 42%'), findsOneWidget);
    expect(find.text('01:35'), findsOneWidget);
    expect(
        find.text('–'), findsOneWidget); // the unused zone has no average stay
    await tester.tap(find.byKey(const ValueKey('zone-window-7d')));
    await tester.pumpAndSettle();
    expect(asked, ['today', '7d']);

    mode = 'empty';
    await tester.tap(find.byKey(const ValueKey('zone-window-24h')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zone-empty')), findsOneWidget);

    mode = 'error';
    await tester.tap(find.byKey(const ValueKey('zone-window-today')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zone-retry')), findsOneWidget);
    mode = 'rows';
    await tester.tap(find.byKey(const ValueKey('zone-retry')));
    await tester.pumpAndSettle();
    expect(find.text('Press line'), findsOneWidget);
  });

  testWidgets(
      'busiest hours chart is drawn from real hourly data, names the peak hour, and shows empty and error states',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 900));
    var mode = 'data';
    final asked = <int>[];
    Future<Map<String, dynamic>> loader(String site, int days) async {
      asked.add(days);
      if (mode == 'error') throw Exception('x');
      return {
        'timezone': 'Africa/Cairo',
        'hours': [
          for (var h = 0; h < 24; h++)
            {
              'hour': h,
              'occupied_minutes':
                  mode == 'empty' ? 0 : (h == 9 ? 40.0 : (h == 14 ? 5.0 : 0.0)),
              'visits': 0
            }
        ]
      };
    }

    await tester.pumpWidget(MaterialApp(
        theme: AppTheme.darkTheme,
        home: Scaffold(
            body: SingleChildScrollView(
                child: ZoneHoursCard(siteId: 's1', loader: loader)))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Peak hour 09:00, 40 min'), findsOneWidget);
    expect(find.textContaining('Africa/Cairo'), findsOneWidget);
    mode = 'empty';
    await tester.tap(find.byKey(const ValueKey('zone-hours-30')));
    await tester.pumpAndSettle();
    expect(asked, [7, 30]);
    expect(find.byKey(const ValueKey('zone-hours-empty')), findsOneWidget);
    mode = 'error';
    await tester.tap(find.byKey(const ValueKey('zone-hours-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('zone-hours-retry')), findsOneWidget);
  });
}
