import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/detection_overlay.dart';

void main() {
  test('overlay parses the face-match lead only when present', () {
    final o = LiveOverlay.parse({
      'overlay': {
        'frame_width': 10, 'frame_height': 10, 'age_ms': 1,
        'detections': [
          {'x1': 0, 'y1': 0, 'x2': 1, 'y2': 1, 'track_id': 1, 'confidence': 0.9, 'employee_id': 'EMP501', 'employee_name': 'Sara Ali', 'identity_confidence': 0.62},
          {'x1': 0, 'y1': 0, 'x2': 1, 'y2': 1, 'track_id': 2, 'confidence': 0.9},
        ],
      }
    });
    expect(o!.people[0].employeeId, 'EMP501');
    expect(o.people[0].employeeName, 'Sara Ali');
    expect(o.people[0].identityConfidence, 0.62);
    expect(o.people[1].employeeId, isNull);
  });
}
