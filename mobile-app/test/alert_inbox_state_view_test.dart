import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/cubit/alert_inbox_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

SurveillanceEvent _event(String id, String cameraId) => SurveillanceEvent(
      id: id,
      siteId: '11111111-1111-1111-1111-111111111111',
      cameraId: cameraId,
      zoneId: 'zone_01',
      eventType: 'ZONE_INTRUSION',
      severity: 'SEV1',
      state: 'NEW',
      confidence: 0.9,
      trackId: 1,
      occurredAt: DateTime.parse('2026-11-16T10:00:00Z'),
      metadata: const {},
    );

void main() {
  group('AlertInboxStateView.alertsByCameraId', () {
    final alerts = [
      _event('evt-1', 'cam_a'),
      _event('evt-2', 'cam_b'),
      _event('evt-3', 'cam_a'),
      _event('evt-4', 'cam_c'),
      _event('evt-5', 'cam_b'),
    ];

    test('groups the loaded inbox by camera, in inbox order', () {
      final grouped = AlertInboxLoaded(alerts).alertsByCameraId;
      expect(grouped.keys, unorderedEquals(['cam_a', 'cam_b', 'cam_c']));
      expect(grouped['cam_a']!.map((e) => e.id), ['evt-1', 'evt-3']);
      expect(grouped['cam_b']!.map((e) => e.id), ['evt-2', 'evt-5']);
      expect(grouped['cam_c']!.map((e) => e.id), ['evt-4']);
    });

    test('matches the per-camera filter it replaces, for every camera', () {
      final grouped = AlertInboxLoaded(alerts).alertsByCameraId;
      for (final cameraId in ['cam_a', 'cam_b', 'cam_c', 'cam_absent']) {
        expect(
          grouped[cameraId] ?? const <SurveillanceEvent>[],
          alerts.where((a) => a.cameraId == cameraId).toList(),
        );
      }
      // No alert is lost or duplicated by the grouping.
      expect(grouped.values.expand((g) => g).length, alerts.length);
    });

    test('groups the degraded-offline cache the same way', () {
      final grouped = AlertInboxDegradedOffline(cachedAlerts: alerts, error: 'offline').alertsByCameraId;
      expect(grouped['cam_a']!.map((e) => e.id), ['evt-1', 'evt-3']);
      expect(grouped.values.expand((g) => g).length, alerts.length);
    });

    test('is empty for states without visible alerts', () {
      expect(const AlertInboxInitial().alertsByCameraId, isEmpty);
      expect(const AlertInboxEmpty().alertsByCameraId, isEmpty);
      expect(const AlertInboxLoaded([]).alertsByCameraId, isEmpty);
    });
  });
}
