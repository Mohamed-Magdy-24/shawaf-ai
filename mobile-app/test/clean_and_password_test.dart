import 'dart:convert';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shawaf_ai_mobile/core/ui/password_field.dart';
import 'package:shawaf_ai_mobile/features/alerts/presentation/widgets/clean_violations.dart';
import 'package:shawaf_ai_mobile/features/auth/domain/repositories/auth_repository.dart';
import 'package:shawaf_ai_mobile/features/auth/presentation/cubit/auth_cubit.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/core/network/media_api.dart';
import 'package:shawaf_ai_mobile/features/alerts/data/repositories/alert_repository_impl.dart';

class _Repo implements IAuthRepository {
  @override
  dynamic noSuchMethod(Invocation i) => null;
}

class _Auth extends AuthCubit {
  _Auth(String role) : super(repository: _Repo()) {
    emit(AuthAuthenticated(token: 't', username: 'u', role: role, siteId: 's'));
  }
}

void main() {
  testWidgets('password field is hidden by default and the eye shows and hides it', (t) async {
    final c = TextEditingController(text: 'secret-value');
    await t.pumpWidget(MaterialApp(home: Scaffold(body: PasswordField(controller: c, decoration: const InputDecoration(labelText: 'Password')))));
    bool obscured() => t.widget<EditableText>(find.byType(EditableText)).obscureText;
    expect(obscured(), isTrue);
    await t.tap(find.byKey(const Key('password-visibility')));
    await t.pump();
    expect(obscured(), isFalse);
    await t.tap(find.byKey(const Key('password-visibility')));
    await t.pump();
    expect(obscured(), isTrue);
  });

  for (final role in ['admin', 'operator']) {
    testWidgets('Clean button is shown to admin only ($role)', (t) async {
      await t.pumpWidget(MaterialApp(
          home: Scaffold(body: BlocProvider<AuthCubit>(create: (_) => _Auth(role), child: const CleanViolationsButton()))));
      expect(find.byKey(const Key('clean-violations')), role == 'admin' ? findsOneWidget : findsNothing);
    });
  }

  test('delete and clean call the right endpoints, and a refusal surfaces the server message', () async {
    final calls = <String>[];
    final mock = MockClient((r) async {
          calls.add('${r.method} ${r.url.path} ${r.body}');
          if (r.url.path.endsWith('/boom')) {
            return http.Response(jsonEncode({'error': {'message': 'Only the IT admin can do this.'}}), 403);
          }
          return http.Response(jsonEncode({'ok': true, 'violations': 2, 'files_removed': 3}), 200);
        });
    final apiClient = ApiClient(baseUrl: 'http://x', httpClient: mock);
    final api = AlertRepositoryImpl(apiClient: apiClient, media: MediaApi(apiClient, baseUrl: 'http://x', httpClient: mock));
    await api.deleteViolation('s1', 'v1');
    final r = await api.cleanViolations('s1', olderThanDays: 7);
    await api.cleanViolations('s1');
    expect(calls[0], 'DELETE /api/v1/sites/s1/violations/v1 ');
    expect(calls[1], contains('POST /api/v1/sites/s1/violations/clean'));
    expect(jsonDecode(calls[1].split(' ').last), {'confirm': 'DELETE', 'older_than_days': 7});
    expect(jsonDecode(calls[2].split(' ').last), {'confirm': 'DELETE'});
    expect(r['violations'], 2);
    await expectLater(api.deleteViolation('s1', 'boom'), throwsA(predicate((e) => e.toString().contains('Only the IT admin'))));
  });
}
