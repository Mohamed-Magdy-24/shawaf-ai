import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/pages/add_camera_page.dart';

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
    await tester.pumpWidget(MaterialApp(
      home: BlocProvider<AuthCubit>(
          create: (_) => AuthCubit(repository: _FakeRepo()),
          child: const AddCameraPage()),
    ));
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
}
