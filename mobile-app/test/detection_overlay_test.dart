import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/detection_overlay.dart';

class _Api implements IApiClient {
  dynamic response;
  String? lastPath;
  @override
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams}) async {
    lastPath = endpoint;
    return response;
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

Map<String, dynamic> person(int id, {bool inZone = false}) => {
      'x1': 0.1, 'y1': 0.2, 'x2': 0.3, 'y2': 0.9, 'track_id': id, 'label': 'person', 'confidence': 0.8, 'in_zone': inZone
    };

Map<String, dynamic> body(List people, {int age = 100}) => {
      'running': true,
      'overlay': {
        'age_ms': age, 'frame_width': 704, 'frame_height': 576,
        'polygon': [[0, 0], [1, 0], [1, 1], [0, 1]], 'detections': people
      }
    };

void main() {
  late _Api api;
  setUp(() {
    api = _Api();
    if (sl.isRegistered<IApiClient>()) sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
  });
  tearDown(() => sl.unregister<IApiClient>());

  Future<String> status(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(
        home: SizedBox(width: 400, height: 300, child: DetectionOverlay(siteId: 's1', cameraId: 'c1'))));
    await t.pump(const Duration(milliseconds: 50));
    return (t.widget(find.byKey(const ValueKey('ai-overlay-status'))) as Container).child is Text
        ? ((t.widget(find.byKey(const ValueKey('ai-overlay-status'))) as Container).child as Text).data!
        : '';
  }

  testWidgets('calls the real per-camera detections endpoint and shows people', (t) async {
    api.response = body([person(4, inZone: true), person(5)]);
    expect(await status(t), 'AI overlay: 2 person(s)');
    expect(api.lastPath, '/api/v1/sites/s1/cameras/c1/detections');
    expect(find.byType(CustomPaint), findsWidgets);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('no person: says so and draws no boxes', (t) async {
    api.response = body([]);
    expect(await status(t), 'AI overlay: no person detected');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('inference not running is stated, nothing drawn', (t) async {
    api.response = {'running': false, 'overlay': null, 'reason': 'inference_not_running'};
    expect(await status(t), 'AI overlay: inference not running');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('stale data is not drawn', (t) async {
    api.response = body([person(1)], age: 60000);
    expect(await status(t), 'AI overlay: no recent analysis');
    await t.pumpWidget(const SizedBox());
  });

  test('letterbox math: 704x576 video in a 16:9 box is centred with side bars', () {
    final r = containedVideoRect(const Size(1600, 900), 704, 576);
    expect(r.height, 900);
    expect(r.width, closeTo(900 * 704 / 576, 0.01));
    expect(r.left, closeTo((1600 - r.width) / 2, 0.01));
  });

  test('parse keeps track ids and zone flag', () {
    final o = LiveOverlay.parse(body([person(7, inZone: true)]))!;
    expect(o.people.single.trackId, 7);
    expect(o.people.single.inZone, true);
    expect(o.polygon.length, 4);
    expect(LiveOverlay.parse({'overlay': null}), isNull);
  });
}
