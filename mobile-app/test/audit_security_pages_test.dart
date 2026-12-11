import 'package:material_ui/material_ui.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/core/di/service_locator.dart';
import 'package:shawaf_ai_mobile/core/network/api_client.dart';
import 'package:shawaf_ai_mobile/features/security/data/repositories/security_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/cubit/security_cubit.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/pages/security_page.dart';
import 'package:shawaf_ai_mobile/features/system/data/repositories/audit_repository_impl.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/cubit/audit_cubit.dart';
import 'package:shawaf_ai_mobile/features/system/presentation/pages/audit_trail_page.dart';

class _Api implements IApiClient {
  @override
  Future<dynamic> getRaw(String endpoint, {Map<String, String>? queryParams}) =>
      get(endpoint, queryParams: queryParams);
  final calls = <String>[];
  bool deny = false;
  @override
  Future<dynamic> get(String endpoint, {Map<String, String>? queryParams}) async {
    calls.add('$endpoint ${queryParams ?? {}}');
    if (deny) throw Exception('403');
    if (endpoint == '/api/v1/security/summary') {
      return {
        'window_hours': 24, 'login_success': 32, 'login_failure': 5, 'refresh_token_reuse': 1,
        'last_login_failure_at': '2026-12-01T07:35:51Z', 'audit_write_failures': 0,
        'accounts': {'active': 3, 'admins': 1, 'disabled': 1, 'locked_now': 2},
        'policy': {'lockout_after_failed_logins': 5, 'lockout_minutes': 15},
      };
    }
    final before = int.tryParse(queryParams?['before_id'] ?? '') ?? 0;
    if (before == 0) {
      return {
        'entries': [
          {'id': 9, 'at': '2026-12-01T09:10:10Z', 'actor_type': 'user', 'actor_label': 'admin', 'action': 'LOGIN_SUCCESS', 'resource': 'operators', 'details': {'ip': '10.0.0.5', 'token_id': 'secret-token-id'}},
          {'id': 8, 'at': '2026-12-01T09:00:00Z', 'actor_type': 'user', 'actor_label': 'admin', 'action': 'SOMETHING_NEW', 'resource': 'x', 'details': {}},
        ],
        'next_before_id': 8,
      };
    }
    return {
      'entries': [
        {'id': 7, 'at': '2026-12-01T08:00:00Z', 'actor_type': 'user', 'actor_label': 'admin', 'action': 'LOGOUT', 'resource': 'operators', 'details': {}},
      ],
      'next_before_id': 0,
    };
  }

  @override
  dynamic noSuchMethod(Invocation i) => null;
}

Future<_Api> _pump(WidgetTester t, Widget page) async {
  final api = _Api();
  if (sl.isRegistered<IApiClient>()) await sl.unregister<IApiClient>();
  sl.registerSingleton<IApiClient>(api);
  t.view.physicalSize = const Size(1400, 1600);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(home: Scaffold(body: page)));
  await t.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('audit trail lists records in plain words, hides token ids, keeps unknown codes, pages older ones', (t) async {
    final api = await _pump(t, BlocProvider<AuditCubit>(create: (_) => AuditCubit(repository: AuditRepositoryImpl(apiClient: sl<IApiClient>())), child: const AuditTrailPage()));
    expect(find.text('Signed in'), findsOneWidget);
    expect(find.text('SOMETHING_NEW'), findsOneWidget);
    expect(find.textContaining('ip: 10.0.0.5'), findsOneWidget);
    expect(find.textContaining('secret-token-id'), findsNothing);
    await t.tap(find.byKey(const Key('audit-older')));
    await t.pumpAndSettle();
    expect(find.text('Signed out'), findsOneWidget);
    expect(find.byKey(const Key('audit-older')), findsNothing);
    expect(api.calls.last, contains('before_id'));
  });

  testWidgets('audit filter asks the server for that action only', (t) async {
    final api = await _pump(t, BlocProvider<AuditCubit>(create: (_) => AuditCubit(repository: AuditRepositoryImpl(apiClient: sl<IApiClient>())), child: const AuditTrailPage()));
    await t.tap(find.text('Failed sign-ins'));
    await t.pumpAndSettle();
    expect(api.calls.last, contains('LOGIN_FAILURE'));
  });

  testWidgets('audit trail says so when the server refuses, and shows no fake rows', (t) async {
    final api = _Api()..deny = true;
    if (sl.isRegistered<IApiClient>()) await sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BlocProvider<AuditCubit>(create: (_) => AuditCubit(repository: AuditRepositoryImpl(apiClient: api)), child: const AuditTrailPage()))));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('audit-error')), findsOneWidget);
    expect(find.byKey(const Key('audit-older')), findsNothing);
  });

  testWidgets('security page shows the server counters and the lockout rule', (t) async {
    await _pump(t, BlocProvider<SecurityCubit>(create: (_) => SecurityCubit(repository: SecurityRepositoryImpl(apiClient: sl<IApiClient>())), child: const SecurityPage()));
    expect(find.descendant(of: find.byKey(const Key('sec-login-success')), matching: find.text('32')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('sec-login-failure')), matching: find.text('5')), findsOneWidget);
    expect(find.descendant(of: find.byKey(const Key('sec-locked')), matching: find.text('2')), findsOneWidget);
    expect(find.textContaining('locked for 15 minutes after 5 failed sign-ins'), findsOneWidget);
  });

  testWidgets('security page shows an error, not zeros, when the server refuses', (t) async {
    final api = _Api()..deny = true;
    if (sl.isRegistered<IApiClient>()) await sl.unregister<IApiClient>();
    sl.registerSingleton<IApiClient>(api);
    await t.pumpWidget(MaterialApp(home: Scaffold(body: BlocProvider<SecurityCubit>(create: (_) => SecurityCubit(repository: SecurityRepositoryImpl(apiClient: api)), child: const SecurityPage()))));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('security-error')), findsOneWidget);
    expect(find.byKey(const Key('sec-login-success')), findsNothing);
  });
}
