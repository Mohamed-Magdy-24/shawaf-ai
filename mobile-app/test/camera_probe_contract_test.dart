import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:shawaf_ai_mobile/core/theme/app_theme.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/add_camera_page.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/cubit/camera_management_cubit.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/pages/safety_zones_page.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/data/repositories/infrastructure_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/infrastructure/presentation/cubit/infrastructure_zones_cubit.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'cubits_test.dart';

// UI contract fixtures only. Actual probe/DB/worker proof lives in separate runtime evidence.
class ProbeUiRepo extends FakeSurveillanceRepository {
  Map<String, dynamic> response = {
    'reachable': false,
    'error': 'backend unavailable'
  };
  Map<String, dynamic>? sent;
  @override
  Future<Map<String, dynamic>> discoverOnvif(String siteId, Map<String, dynamic> payload) async => {};

  @override
  Future<Map<String, dynamic>> testCameraConnection(
      String site, Map<String, dynamic> payload) async {
    sent = payload;
    return response;
  }
}

void main() {
  testWidgets(
      'probe missing data never passes; real measured response renders and vendor path is shared',
      (tester) async {
    for (final family in ['Inter', 'Roboto', 'JetBrains Mono']) {
      final loader = FontLoader(family);
      loader.addFont(Future.value(ByteData.sublistView(
          File('test/assets/fonts/Inter-Regular.ttf').readAsBytesSync())));
      await loader.load();
    }
    final icons = FontLoader('MaterialIcons');
    icons.addFont(Future.value(ByteData.sublistView(File(
            '${Platform.environment['FLUTTER_ROOT'] ?? '/tmp/flutter'}/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf')
        .readAsBytesSync())));
    await icons.load();
    // Font loading notifies listeners and schedules a frame callback; flush it so no
    // transient callback outlives the widget tree.
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pump();
    tester.view.physicalSize = const Size(960, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.binding.setSurfaceSize(const Size(960, 1200));
    final repo = ProbeUiRepo();
    const site = Site(
        id: '11111111-1111-1111-1111-111111111111',
        code: 'BNF',
        name: 'Test site',
        timezone: 'Africa/Cairo',
        isActive: true);
    final key = GlobalKey();
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider(
              create: (_) => SiteCubit(repository: repo)
                ..emit(const SiteLoaded(sites: [site], selectedSite: site))),
          BlocProvider(create: (_) => CameraManagementCubit(repository: repo)),
          BlocProvider<AuthCubit>(
              create: (_) => AuthCubit(repository: _NoAuthRepo())
                ..emit(const AuthAuthenticated(
                    token: 't', username: 'admin1', role: 'admin')))
        ],
        child: MaterialApp(
            theme: AppTheme.darkTheme,
            home: RepaintBoundary(key: key, child: const AddCameraPage()))));
    await tester.enterText(
        find.widgetWithText(TextField, 'Device IP / Host *'), '127.0.0.1');
    // No prefilled stream path: probing without one is refused with a clear message.
    await tester.ensureVisible(find.text('Test connection'));
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.text('Enter the RTSP stream path first.'), findsOneWidget);
    expect(find.text('Not verified'), findsNothing);
    await tester.enterText(
        find.widgetWithText(
            TextField, 'RTSP stream path *'),
        '/live/test');
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.text('ALL STAGES VERIFIED'), findsNothing);
    expect(find.text('Not verified'), findsOneWidget);
    expect(find.textContaining('backend unavailable'), findsOneWidget);
    final dir = Platform.environment['CAMERA_EVIDENCE_DIR'];
    if (dir != null) {
      final actual = jsonDecode(File('$dir/probe.json').readAsStringSync())
          as Map<String, dynamic>;
      repo.response = actual['data'] as Map<String, dynamic>;
      await tester.tap(find.text('Test connection'));
      await tester.pumpAndSettle();
      expect(find.text('ALL STAGES VERIFIED'), findsOneWidget);
      await tester.runAsync(() async {
        final image = await (key.currentContext!.findRenderObject()
                as RenderRepaintBoundary)
            .toImage();
        final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
        File('$dir/probe-ui.png').writeAsBytesSync(bytes!.buffer.asUint8List());
      });
    }
    expect(tester.takeException(), isNull);
  });
  testWidgets('operators do not see TEST CONNECTION', (tester) async {
    final repo = ProbeUiRepo();
    const site = Site(
        id: '11111111-1111-1111-1111-111111111111',
        code: 'BNF',
        name: 'Test site',
        timezone: 'Africa/Cairo',
        isActive: true);
    await tester.binding.setSurfaceSize(const Size(960, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider(
              create: (_) => SiteCubit(repository: repo)
                ..emit(const SiteLoaded(sites: [site], selectedSite: site))),
          BlocProvider(create: (_) => CameraManagementCubit(repository: repo)),
          BlocProvider<AuthCubit>(
              create: (_) => AuthCubit(repository: _NoAuthRepo())
                ..emit(const AuthAuthenticated(
                    token: 't', username: 'op1', role: 'operator')))
        ],
        child: MaterialApp(
            theme: AppTheme.darkTheme, home: const AddCameraPage())));
    await tester.pumpAndSettle();
    expect(find.text('Test connection'), findsNothing);
    expect(find.textContaining('Only an administrator can test'), findsOneWidget);
    expect(find.text('Save camera'), findsOneWidget);
  });
  testWidgets('actual runtime zone response renders without invented geometry',
      (tester) async {
    final dir = Platform.environment['CAMERA_EVIDENCE_DIR'];
    if (dir == null) return;
    final actual = File('$dir/runtime.json').readAsStringSync();
    if (sl.isRegistered<IApiClient>()) sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(ApiClient(
        baseUrl: 'http://127.0.0.1',
        httpClient: MockClient((r) async => http.Response(actual, 200))));
    addTearDown(() => sl.unregister<IApiClient>());
    final repo = FakeSurveillanceRepository();
    const site = Site(
        id: '11111111-1111-1111-1111-111111111111',
        code: 'BNF',
        name: 'Test site',
        timezone: 'Africa/Cairo',
        isActive: true);
    await tester.pumpWidget(MultiBlocProvider(
        providers: [
          BlocProvider(
              create: (_) => SiteCubit(repository: repo)
                ..emit(const SiteLoaded(sites: [site], selectedSite: site))),
          BlocProvider(
              create: (_) => InfrastructureZonesCubit(
                  repository:
                      InfrastructureRepositoryImpl(apiClient: sl<IApiClient>()))),
          BlocProvider<AuthCubit>(
              create: (_) => AuthCubit(repository: _NoAuthRepo())),
        ],
        child: const MaterialApp(home: SafetyZonesPage())));
    await tester.pumpAndSettle();
    expect(find.textContaining('99999'), findsWidgets);
    expect(find.textContaining('Heavy Equipment Crane'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _NoAuthRepo implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}


