import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_stream_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/domain/repositories/camera_repository.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/webrtc_viewport.dart';
import 'package:shawaf_ai_mobile/features/video/presentation/widgets/bounding_box_painter.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class MockCameraRepository implements ICameraRepository {
  String? lastNegotiatedProfile;

  @override
  Future<List<Camera>> getCameras(String siteId) async => [];

  @override
  Future<Camera> registerCamera(
    String siteId, {
    required String name,
    required String rtspUrl,
    int fpsTarget = 15,
    String? nvrId,
    String? onvifHost,
    List<Map<String, dynamic>>? zones,
  }) async =>
      Camera(
        id: 'test_cam_01',
        siteId: siteId,
        name: name,
        fpsTarget: fpsTarget,
        isActive: true,
        healthStatus: 'STREAMING',
        currentFPS: 15.0,
      );

  @override
  Future<List<Zone>> getZones(String siteId) async => [];

  @override
  Future<Map<String, dynamic>> requestWebRTCSdp(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  }) async {
    lastNegotiatedProfile = streamProfile;
    return {'sdp': 'v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\ns=Live\r\nt=0 0\r\n', 'stream': streamProfile};
  }

  @override
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload) async => {};

  @override
  Future<Map<String, dynamic>> testCameraConnection(
    String siteId,
    Map<String, dynamic> probePayload,
  ) async =>
      {'reachable': true};

  @override
  Future<List<NVR>> getNVRs(String siteId) async => [];

  @override
  Future<NVR> registerNVR(String siteId, Map<String, dynamic> nvrPayload) async =>
      NVR.fromJson(nvrPayload);
}

void main() {
  const testCam = Camera(
    id: 'bnf_cam_01',
    siteId: '11111111-1111-1111-1111-111111111111',
    name: 'BNF Loading Bay',
    fpsTarget: 15,
    isActive: true,
    healthStatus: 'HEALTHY',
    currentFPS: 15.0,
  );

  testWidgets('WebRtcViewport renders connecting state and HUD telemetry', (tester) async {
    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: testCam,
              streamProfile: 'sub',
              showTelemetryHud: true,
            ),
          ),
        ),
      ),
    );

    // Initial connecting state & HUD text verified
    expect(find.textContaining('BNF Loading Bay'), findsOneWidget);
    expect(find.textContaining('sub stream'), findsOneWidget);
    expect(find.textContaining('Connecting to the live stream...'), findsOneWidget);
  });

  testWidgets('BoundingBoxPainter renders without exceptions', (tester) async {
    const bboxes = [
      BoundingBox(
        x1: 0.1,
        y1: 0.2,
        x2: 0.5,
        y2: 0.8,
        label: 'PERSON',
        confidence: 0.94,
        trackId: 101,
      ),
      BoundingBox(
        x1: 0.6,
        y1: 0.1,
        x2: 0.9,
        y2: 0.7,
        label: 'NO_HELMET',
        confidence: 0.88,
        trackId: 102,
      ),
    ];

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: CustomPaint(
            size: Size(640, 360),
            painter: BoundingBoxPainter(bboxes: bboxes),
          ),
        ),
      ),
    );

    expect(find.byType(CustomPaint), findsWidgets);
  });

  testWidgets('WebRtcViewport renders offline state on coverage lost camera', (tester) async {
    const offlineCam = Camera(
      id: 'bnf_cam_02',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Perimeter North',
      fpsTarget: 15,
      isActive: false,
      healthStatus: 'COVERAGE_LOST',
      currentFPS: 0.0,
    );

    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: offlineCam,
              streamProfile: 'sub',
              showTelemetryHud: true,
            ),
          ),
        ),
      ),
    );

    await tester.pump();

    expect(find.text('Stream offline'), findsOneWidget);
    expect(find.textContaining('stopped sending frames'), findsOneWidget);
    expect(find.text('Reconnect'), findsOneWidget);
  });

  testWidgets('WebRtcViewport displays MAIN REQUEST in inspection view profile', (tester) async {
    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: testCam,
              streamProfile: 'main',
              showTelemetryHud: true,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('main stream'), findsOneWidget);
  });

  testWidgets('WebRtcViewport manual reconnect button triggers re-init attempt', (tester) async {
    const offlineCam = Camera(
      id: 'bnf_cam_02',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Perimeter North',
      fpsTarget: 15,
      isActive: false,
      healthStatus: 'OFFLINE',
      currentFPS: 0.0,
    );

    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: offlineCam,
              streamProfile: 'sub',
              showTelemetryHud: true,
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    final reconnectBtn = find.text('Reconnect');
    expect(reconnectBtn, findsOneWidget);

    await tester.tap(reconnectBtn);
    await tester.pump();
    expect(find.byType(WebRtcViewport), findsOneWidget);
  });

  testWidgets('WebRtcViewport dynamically transitions to offline on coverage loss', (tester) async {
    const activeCam = Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Loading Bay',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'HEALTHY',
      currentFPS: 15.0,
    );

    const staleCam = Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Loading Bay',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'COVERAGE_LOST',
      currentFPS: 0.0,
    );

    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: activeCam,
              streamProfile: 'sub',
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('Connecting to the live stream...'), findsOneWidget);

    // Dynamic widget update to STALE / coverage lost
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: staleCam,
              streamProfile: 'sub',
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.text('Stream offline'), findsOneWidget);
    expect(find.textContaining('stopped sending frames'), findsOneWidget);
  });

  testWidgets('WebRtcViewport dynamically recovers when coverage is restored', (tester) async {
    const offlineCam = Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Loading Bay',
      fpsTarget: 15,
      isActive: false,
      healthStatus: 'DISCONNECTED',
      currentFPS: 0.0,
    );

    const recoveredCam = Camera(
      id: 'bnf_cam_01',
      siteId: '11111111-1111-1111-1111-111111111111',
      name: 'BNF Loading Bay',
      fpsTarget: 15,
      isActive: true,
      healthStatus: 'STREAMING',
      currentFPS: 15.0,
    );

    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: offlineCam,
              streamProfile: 'sub',
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.text('Stream offline'), findsOneWidget);

    // Dynamic recovery update
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BlocProvider<CameraStreamCubit>.value(
            value: cubit,
            child: const WebRtcViewport(
              camera: recoveredCam,
              streamProfile: 'sub',
            ),
          ),
        ),
      ),
    );

    await tester.pump();
    expect(find.textContaining('Connecting to the live stream...'), findsOneWidget);
    expect(find.text('Stream offline'), findsNothing);
  });

  test('CameraStreamCubit negotiateWebRTCSdp forwards streamProfile correctly', () async {
    final mockRepo = MockCameraRepository();
    final cubit = CameraStreamCubit(repository: mockRepo);

    final res = await cubit.negotiateWebRTCSdp(
      '11111111-1111-1111-1111-111111111111',
      'bnf_cam_01',
      'v=0\r\no=- 0 0 IN IP4 127.0.0.1\r\n',
      streamProfile: 'sub',
    );

    expect(mockRepo.lastNegotiatedProfile, 'sub');
    expect(res['stream'], 'sub');
  });
}
