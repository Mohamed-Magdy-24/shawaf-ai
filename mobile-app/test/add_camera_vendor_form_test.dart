import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/add_camera_page.dart';
import 'package:shawaf_ai_mobile/features/sites/domain/repositories/site_repository.dart';
import 'package:shawaf_ai_mobile/features/sites/presentation/cubit/site_cubit.dart';
import 'package:shawaf_ai_mobile/models/models.dart';

class _SiteRepo implements ISiteRepository {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Sites extends SiteCubit {
  _Sites({required bool loaded}) : super(repository: _SiteRepo()) {
    if (loaded) {
      const s = Site(id: 's1', code: 'A', name: 'A', timezone: 'UTC', isActive: true);
      emit(const SiteLoaded(sites: [s], selectedSite: s));
    } else {
      emit(const SiteEmptyError());
    }
  }
}

Widget _app({required bool loaded}) => MaterialApp(
      home: MultiBlocProvider(providers: [
        BlocProvider<AuthCubit>(create: (_) => AuthCubit(repository: _FakeRepo())),
        BlocProvider<SiteCubit>(create: (_) => _Sites(loaded: loaded)),
      ], child: const AddCameraPage()),
    );

class _FakeRepo implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

void main() {
  testWidgets('brand + stream fill the path at once; channel starts at 1 and is typeable',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 3000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_app(loaded: true));
    await tester.pumpAndSettle(); // let the page build-in finish: blocks are untappable while fading in
    expect(find.text('Camera number'), findsNothing); // hidden until brand chosen
    await tester.tap(find.text('Select brand'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dahua').last);
    await tester.pumpAndSettle();
    expect(find.text('Camera number'), findsOneWidget);
    await tester.tap(find.text('Select stream'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sub stream').last);
    await tester.pumpAndSettle();
    expect(find.text('/cam/realmonitor?channel=1&subtype=1'), findsOneWidget);
    // typeable channel
    final ch = find.widgetWithText(TextField, '1');
    await tester.enterText(ch, '2');
    await tester.pumpAndSettle();
    expect(find.text('/cam/realmonitor?channel=2&subtype=1'), findsOneWidget);
  });

  testWidgets('without a site the page says to create one instead of showing a dead form', (tester) async {
    await tester.pumpWidget(_app(loaded: false));
    await tester.pumpAndSettle();
    expect(find.text('Create a site first'), findsOneWidget);
    expect(find.text('Select brand'), findsNothing);
  });
}
