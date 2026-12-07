import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/security/domain/entities/security_summary.dart';
import 'package:shawaf_ai_mobile/features/security/domain/repositories/security_repository.dart';
import 'package:shawaf_ai_mobile/features/security/presentation/cubit/security_cubit.dart';

class _FakeSecurityRepository implements ISecurityRepository {
  bool deny = false;

  @override
  Future<SecuritySummary> getSecuritySummary() async {
    if (deny) throw Exception('403');
    return SecuritySummary.fromJson(const {
      'window_hours': 24,
      'login_success': 32,
      'login_failure': 5,
      'refresh_token_reuse': 1,
      'last_login_failure_at': '2026-12-01T07:35:51Z',
      'audit_write_failures': 0,
      'accounts': {'active': 3, 'admins': 1, 'disabled': 1, 'locked_now': 2},
      'policy': {'lockout_after_failed_logins': 5, 'lockout_minutes': 15},
    });
  }
}

void main() {
  group('SecurityCubit', () {
    test('load emits SecurityLoaded with the server counters', () async {
      final cubit = SecurityCubit(repository: _FakeSecurityRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<SecurityInitial>());
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<SecurityLoaded>());
      final summary = (state as SecurityLoaded).summary;
      expect(summary.loginSuccess, 32);
      expect(summary.loginFailure, 5);
      expect(summary.accounts.lockedNow, 2);
      expect(summary.policy.lockoutMinutes, 15);
      expect(summary.policy.lockoutAfterFailedLogins, 5);
    });

    test('load failure emits SecurityError with the page message, not zeros', () async {
      final cubit = SecurityCubit(repository: _FakeSecurityRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<SecurityError>());
      expect((state as SecurityError).message, contains('Security data could not be loaded'));
    });

    test('refresh keeps the loaded summary visible while loading', () async {
      final cubit = SecurityCubit(repository: _FakeSecurityRepository());
      addTearDown(cubit.close);
      await cubit.load();
      final pending = cubit.load();
      final loading = cubit.state;
      expect(loading, isA<SecurityLoading>());
      expect((loading as SecurityLoading).summary?.loginSuccess, 32);
      await pending;
      expect(cubit.state, isA<SecurityLoaded>());
    });
  });
}
