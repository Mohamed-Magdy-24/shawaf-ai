import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/features/cameras/presentation/widgets/camera_admin_actions.dart';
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

const cam = Camera(
    id: 'c1', siteId: 's', name: 'Cam', fpsTarget: 5, isActive: true,
    healthStatus: 'X', currentFPS: 0);

Future<void> pump(WidgetTester t, String role) => t.pumpWidget(MaterialApp(
    home: Scaffold(
        body: BlocProvider<AuthCubit>(
            create: (_) => _Auth(role),
            child: const CameraAdminActions(camera: cam, compact: true)))));

void main() {
  testWidgets('admin sees EDIT and DELETE on a tile', (t) async {
    await pump(t, 'admin');
    expect(find.text('EDIT'), findsOneWidget);
    expect(find.text('DELETE'), findsOneWidget);
    await t.tap(find.text('DELETE'));
    await t.pumpAndSettle();
    expect(find.text('Delete camera?'), findsOneWidget);
  });
  testWidgets('operator does not', (t) async {
    await pump(t, 'operator');
    expect(find.text('EDIT'), findsNothing);
    expect(find.text('DELETE'), findsNothing);
  });
}
