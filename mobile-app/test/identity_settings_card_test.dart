import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/data/repositories/settings_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/system/domain/repositories/settings_repository.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/identity_settings_card.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _Api implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
  Map<String, dynamic> state = {'face_matching': false, 'cross_camera_linking': false, 'worker_ready': false, 'worker_detail': 'face models are not installed', 'updated_by': ''};
  final puts = <Map>[];
  @override
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams}) async => Map<String, dynamic>.from(state);
  @override
  Future<dynamic> put(String endpoint, {dynamic body}) async {
    puts.add(Map.from(body as Map));
    state = {...state, ...Map<String, dynamic>.from(body), 'updated_by': 'admin1'};
    return Map<String, dynamic>.from(state);
  }
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Cubit extends Cubit<SiteState> implements SiteCubit {
  _Cubit() : super(const SiteLoaded(sites: [Site(id: 's1', code: 'S', name: 'S', timezone: 'UTC', isActive: true)], selectedSite: Site(id: 's1', code: 'S', name: 'S', timezone: 'UTC', isActive: true)));
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  testWidgets('both switches start off, saving one sends both flags, models warning shows', (t) async {
    final api = _Api();
    if (sl.isRegistered<IApiClient>()) await sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
    if (sl.isRegistered<ISettingsRepository>()) await sl.unregister<ISettingsRepository>();
    sl.registerSingleton<ISettingsRepository>(SettingsRepositoryImpl(apiClient: api));
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BlocProvider<SiteCubit>.value(value: _Cubit(), child: const SingleChildScrollView(child: IdentitySettingsCard())))));
    await t.pumpAndSettle();
    final sw = t.widgetList<Switch>(find.byType(Switch)).toList();
    expect(sw.length, 2);
    expect(sw.every((s) => s.value == false), isTrue);
    expect(find.textContaining('lead for a person to confirm'), findsOneWidget);
    await t.tap(find.byType(Switch).first);
    await t.pumpAndSettle();
    expect(api.puts.single, {'face_matching': true, 'cross_camera_linking': false});
    expect(find.textContaining('face models are not available'), findsOneWidget);
    expect(find.textContaining('Last changed by admin1'), findsOneWidget);
  });

  testWidgets('times load from the server, save in server units, and bad values are refused before sending', (t) async {
    final api = _Api()..state = {..._Api().state, 'reid_window_sec': 600, 'track_hold_ms': 1500, 'id_tail_sec': 10, 'incident_cap_sec': 3600};
    if (sl.isRegistered<IApiClient>()) await sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
    if (sl.isRegistered<ISettingsRepository>()) await sl.unregister<ISettingsRepository>();
    sl.registerSingleton<ISettingsRepository>(SettingsRepositoryImpl(apiClient: api));
    t.view.physicalSize = const Size(1400, 2400);
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BlocProvider<SiteCubit>.value(value: _Cubit(), child: const SingleChildScrollView(child: IdentitySettingsCard())))));
    await t.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(t.widget<TextField>(fields.at(0)).controller!.text, '10');
    expect(t.widget<TextField>(fields.at(1)).controller!.text, '1.5');
    expect(t.widget<TextField>(fields.at(2)).controller!.text, '10');
    expect(t.widget<TextField>(fields.at(3)).controller!.text, '60');

    await t.enterText(fields.at(3), '0');
    await t.tap(find.text('Save times'));
    await t.pumpAndSettle();
    expect(api.puts, isEmpty);
    expect(find.textContaining('Safety stop'), findsWidgets);

    await t.enterText(fields.at(3), '90');
    await t.enterText(fields.at(0), '5');
    await t.tap(find.text('Save times'));
    await t.pumpAndSettle();
    expect(api.puts.single['reid_window_sec'], 300);
    expect(api.puts.single['incident_cap_sec'], 5400);
    expect(api.puts.single['track_hold_ms'], 1500);
    expect(api.puts.single['id_tail_sec'], 10);
    expect(find.text('Saved'), findsOneWidget);
  });
}
