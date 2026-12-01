import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

void main() {
  test('a violation row keeps the journey it belongs to', () {
    final e = SurveillanceEvent.fromJson({
      'id': 'v1',
      'site_id': 'site',
      'camera_id': 'cam',
      'incident_id': 'inc-7',
      'occurred_at': '2026-01-01T10:00:00Z',
    });
    expect(e.incidentId, 'inc-7');
  });

  test('a violation with no journey has none', () {
    final e = SurveillanceEvent.fromJson({'id': 'v2', 'site_id': 'site', 'camera_id': 'cam'});
    expect(e.incidentId, isNull);
  });
}
