import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_state.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/widgets/identity_settings_card.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _Api implements IApiClient {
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
}
