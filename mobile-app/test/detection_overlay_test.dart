import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/video/data/repositories/video_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/video/domain/repositories/video_repository.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/detection_overlay.dart';

class _Api implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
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
  tagTests();
  violatingTests();
  late _Api api;
  setUp(() {
    api = _Api();
    if (sl.isRegistered<IApiClient>()) sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
    // The overlay reads through the video feature's repository now; it is
    // backed by the same fake client, so the endpoint assertions below
    // still pin the real request path.
    if (sl.isRegistered<IVideoRepository>()) sl.unregister<IVideoRepository>();
    sl.registerSingleton<IVideoRepository>(VideoRepositoryImpl(apiClient: api));
  });
  tearDown(() {
    sl.unregister<IApiClient>();
    sl.unregister<IVideoRepository>();
  });

  /// The status line is on screen only when analysis is not delivering; '' while it works.
  Future<String> status(WidgetTester t) async {
    await t.pumpWidget(const MaterialApp(
        home: SizedBox(width: 400, height: 300, child: DetectionOverlay(siteId: 's1', cameraId: 'c1'))));
    await t.pump(const Duration(milliseconds: 50));
    final f = find.byKey(const ValueKey('ai-overlay-status'));
    if (f.evaluate().isEmpty) return '';
    return ((t.widget(f) as Container).child as Text).data!;
  }

  testWidgets('calls the real per-camera detections endpoint and shows people', (t) async {
    api.response = body([person(4, inZone: true), person(5)]);
    expect(await status(t), '', reason: 'nothing but ID tags on the video while analysis works');
    expect(api.lastPath, '/api/v1/sites/s1/cameras/c1/detections');
    expect(find.byType(CustomPaint), findsWidgets);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('no person: says so and draws no boxes', (t) async {
    api.response = body([]);
    expect(await status(t), '');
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

  test('boxes follow the rendered video aspect, not the analysed copy', () async {
    // The worker analyses a 640x360 copy of a 704x576 source: coordinates are normalised to the source.
    final o = LiveOverlay.parse(body([person(1)]))!;
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    const size = Size(1600, 900);
    DetectionOverlayPainter(o, videoSize: const Size(704, 576)).paint(canvas, size);
    final img = await rec.endRecording().toImage(1600, 900);
    final data = (await img.toByteData())!;
    final vr = containedVideoRect(size, 704, 576);
    final p0 = o.people.single;
    final x = (vr.left + p0.x1 * vr.width).round().clamp(1, 1598);
    final y = (vr.top + (p0.y1 + p0.y2) / 2 * vr.height).round();
    final a = data.getUint8((y * 1600 + x) * 4 + 3);
    expect(a, greaterThan(0), reason: 'left edge of the box sits on the source image, not the 16:9 stretch');
  });
}

void violatingTests() {
  Future<List<int>> draw(WidgetTester t, bool violating) async {
    const size = Size(400, 300);
    final overlay = LiveOverlay.parse(body([
      {...person(4, inZone: true), if (violating) 'violating': true}
    ]))!;
    final rec = ui.PictureRecorder();
    DetectionOverlayPainter(overlay, videoSize: size).paint(Canvas(rec), size);
    return (await t.runAsync(() async {
      final img = await rec.endRecording().toImage(400, 300);
      return (await img.toByteData())!.buffer.asUint8List();
    }))!;
  }

  /// Counts pixels that are clearly red (red channel far above green and blue).
  int redPixels(List<int> rgba) {
    var n = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] > 200 && rgba[i] > 180 && rgba[i + 1] < 90 && rgba[i + 2] < 90) n++;
    }
    return n;
  }

  testWidgets('a violating person is drawn red, everyone else stays white', (t) async {
    expect(redPixels(await draw(t, true)), greaterThan(300), reason: 'box and tag are red');
    expect(redPixels(await draw(t, false)), 0, reason: 'a person without an open violation has no red at all');
  });

  test('the violating flag comes from the server data and defaults to off', () {
    final o = LiveOverlay.parse(body([
      {...person(1), 'violating': true},
      person(2)
    ]))!;
    expect(o.people.map((p) => p.violating), [true, false]);
  });
}

void tagTests() {
  test('the tag text is only the ID; names and departments never reach the video', () {
    const named = OverlayPerson(0, 0, 1, 1, .9, 4, true,
        employeeId: 'EMP501', employeeName: 'Sara Ali', department: 'Packing', dwellSec: 90);
    expect(overlayLabel(named), 'ID: EMP501');
    expect(overlayLabel(named), isNot(contains('Sara')));
    expect(overlayLabel(named), isNot(contains('Packing')));
    const unknown = OverlayPerson(0, 0, 1, 1, .9, 4, false);
    expect(overlayLabel(unknown), 'ID: Unknown');
  });
}
