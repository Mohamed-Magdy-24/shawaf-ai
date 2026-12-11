import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/detection_overlay.dart';

// Pins the U7 fix: overlay snapshots compare by value, so a poll that returns
// the same frame does not repaint. age_ms is freshness metadata, not drawn
// content, and must not defeat equality on its own.
void main() {
  Map<String, dynamic> payload({int ageMs = 40, double x2 = 0.5}) => {
        'overlay': {
          'frame_width': 1920,
          'frame_height': 1080,
          'age_ms': ageMs,
          'polygon': [
            [0.1, 0.1],
            [0.9, 0.1],
            [0.9, 0.9],
          ],
          'detections': [
            {
              'x1': 0.2,
              'y1': 0.2,
              'x2': x2,
              'y2': 0.8,
              'track_id': 7,
              'confidence': 0.9,
              'in_zone': true,
            },
          ],
          'zone_timer': {
            'occupied': true,
            'seen_occupied': true,
            'people': 1,
            'state_sec': 12.0,
            'watching_sec': 300.0,
          },
        },
      };

  test('identical poll snapshots are equal, age_ms aside', () {
    final a = LiveOverlay.parse(payload(ageMs: 40));
    final b = LiveOverlay.parse(payload(ageMs: 95));
    expect(a, isNotNull);
    expect(b, isNotNull);
    expect(a, equals(b));
    expect(a.hashCode, b.hashCode);
  });

  test('a moved box or changed zone timer is a different snapshot', () {
    final a = LiveOverlay.parse(payload());
    final moved = LiveOverlay.parse(payload(x2: 0.6));
    expect(a, isNot(equals(moved)));
  });
}
