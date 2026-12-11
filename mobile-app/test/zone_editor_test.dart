import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/widgets/zone_editor.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _Repo implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Auth extends AuthCubit {
  _Auth(String role) : super(repository: _Repo()) {
    emit(AuthAuthenticated(token: 't', username: 'u', role: role, siteId: 's'));
  }
}

class FakeApi implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
  dynamic saved = {'has_zone': false, 'polygon': []};
  final calls = <String>[];
  dynamic body;
  @override
  Future<dynamic> get(String e, {Map<String, String>? queryParams}) async { calls.add('GET $e'); return saved; }
  @override
  Future<dynamic> put(String e, {dynamic body}) async { calls.add('PUT $e'); this.body = body; return {'ok': true, 'worker': 'applied_to_running_camera'}; }
  @override
  Future<dynamic> delete(String e) async { calls.add('DELETE $e'); return {'ok': true}; }
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

const cam = Camera(id: 'c1', siteId: 's1', name: 'Cam', fpsTarget: 5, isActive: true, healthStatus: 'X', currentFPS: 0);

Future<FakeApi> pump(WidgetTester t, String role, {dynamic saved, ValueNotifier<int>? unsaved, ValueNotifier<bool>? live}) async {
  final api = FakeApi();
  if (saved != null) api.saved = saved;
  if (sl.isRegistered<IApiClient>()) sl.unregister<IApiClient>();
  sl.registerSingleton<IApiClient>(api);
  addTearDown(() => sl.unregister<IApiClient>());
  await t.binding.setSurfaceSize(const Size(900, 2400));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(MaterialApp(
      home: Scaffold(
          body: BlocProvider<AuthCubit>(
              create: (_) => _Auth(role),
              child: SingleChildScrollView(
                  child: ZoneEditor(camera: cam, unsavedPoints: unsaved, liveState: live, playerBuilder: (c, size) {
                    WidgetsBinding.instance.addPostFrameCallback((_) => size.value = const Size(704, 576));
                    return const ColoredBox(color: Colors.black);
                  }))))));
  await t.pump();
  await t.pump();
  return api;
}

void main() {
  testWidgets('drawn but unsaved corners are reported and warned about, then cleared on save', (t) async {
    final unsaved = ValueNotifier<int>(0);
    await pump(t, 'admin', unsaved: unsaved);
    final r = t.getRect(find.byKey(const ValueKey('zone-draw-surface')));
    for (final f in [const Offset(.4, .2), const Offset(.6, .2), const Offset(.5, .8)]) {
      await t.tapAt(Offset(r.left + r.width * f.dx, r.top + r.height * f.dy));
      await t.pump();
    }
    expect(unsaved.value, 3);
    expect(find.textContaining('NOT SAVED YET'), findsOneWidget);
    await t.enterText(find.byKey(const ValueKey('zone-name')), 'Press area');
    await t.pump();
    await t.tap(find.textContaining('SAVE ZONE ('));
    await t.pump();
    await t.pump();
    expect(unsaved.value, 0);
    expect(find.textContaining('NOT SAVED YET'), findsNothing);
  });

  test('tap on the letterbox bar is ignored, tap on the video maps to 0..1', () {
    const box = Size(1600, 900), video = Size(704, 576);
    expect(tapToNormalized(const Offset(10, 450), box, video), isNull);
    final c = tapToNormalized(const Offset(800, 450), box, video)!;
    expect(c.dx, closeTo(0.5, 0.001));
    expect(c.dy, closeTo(0.5, 0.001));
  });

  testWidgets('admin draws 3 points, saves to the real zone endpoint, then removes it', (t) async {
    final api = await pump(t, 'admin');
    expect(api.calls.first, 'GET /api/v1/sites/s1/cameras/c1/zone');
    expect(find.textContaining('NO intrusion alerts'), findsOneWidget);
    expect(find.text('SAVE ZONE (0 points)'), findsOneWidget);
    final surface = find.byKey(const ValueKey('zone-draw-surface'));
    final r = t.getRect(surface);
    for (final f in [const Offset(.4, .2), const Offset(.6, .2), const Offset(.5, .8)]) {
      await t.tapAt(Offset(r.left + r.width * f.dx, r.top + r.height * f.dy));
      await t.pump();
    }
    expect(find.text('SAVE ZONE (3 points)'), findsOneWidget);
    // A zone cannot be saved without a name.
    expect(t.widget<ElevatedButton>(find.widgetWithText(ElevatedButton, 'SAVE ZONE (3 points)')).onPressed, isNull);
    await t.enterText(find.byKey(const ValueKey('zone-name')), 'Press area');
    await t.pump();
    await t.tap(find.text('SAVE ZONE (3 points)'));
    await t.pumpAndSettle();
    expect(api.calls, contains('PUT /api/v1/sites/s1/cameras/c1/zone'));
    expect((api.body['polygon'] as List).length, 3);
    expect(api.body['name'], 'Press area');
    expect(api.body['rule_mode'], 'FORBIDDEN');
    expect(api.body['days'], [0, 1, 2, 3, 4, 5, 6]);
    for (final p in api.body['polygon']) {
      expect(p[0], inInclusiveRange(0.0, 1.0));
      expect(p[1], inInclusiveRange(0.0, 1.0));
    }
    expect(find.textContaining('applied to the running camera'), findsOneWidget);
    await t.tap(find.text('Remove saved zone'));
    await t.pumpAndSettle();
    expect(api.calls, contains('DELETE /api/v1/sites/s1/cameras/c1/zone'));
    expect(find.textContaining('No intrusion alerts will be raised'), findsOneWidget);
  });

  testWidgets('viewer cannot draw or save', (t) async {
    await pump(t, 'viewer');
    expect(find.byKey(const ValueKey('zone-draw-surface')), findsNothing);
    expect(find.textContaining('SAVE ZONE'), findsNothing);
  });

  testWidgets('saved zone from the backend is shown as saved', (t) async {
    await pump(t, 'admin', saved: {'has_zone': true, 'polygon': [[0.1, 0.1], [0.9, 0.1], [0.9, 0.9]]});
    expect(find.textContaining('A zone is saved'), findsOneWidget);
  });

  testWidgets('drawing is paused while the video is down and works again when it is back', (t) async {
    final live = ValueNotifier<bool>(false);
    await pump(t, 'admin', live: live);
    expect(find.byKey(const ValueKey('zone-draw-surface')), findsNothing);
    expect(find.byKey(const ValueKey('zone-draw-paused')), findsOneWidget);
    live.value = true;
    await t.pump();
    expect(find.byKey(const ValueKey('zone-draw-surface')), findsOneWidget);
    expect(find.byKey(const ValueKey('zone-draw-paused')), findsNothing);
    await t.tap(find.byKey(const ValueKey('zone-draw-surface')));
    await t.pump();
    live.value = false;
    await t.pump();
    expect(find.byKey(const ValueKey('zone-draw-surface')), findsNothing);
  });
}
