import 'package:equatable/equatable.dart';

class SecurityAccounts extends Equatable {
  final int? active;
  final int? admins;
  final int? disabled;
  final int? lockedNow;

  const SecurityAccounts({this.active, this.admins, this.disabled, this.lockedNow});

  factory SecurityAccounts.fromJson(Map<String, dynamic> j) => SecurityAccounts(
        active: (j['active'] as num?)?.toInt(),
        admins: (j['admins'] as num?)?.toInt(),
        disabled: (j['disabled'] as num?)?.toInt(),
        lockedNow: (j['locked_now'] as num?)?.toInt(),
      );

  @override
  List<Object?> get props => [active, admins, disabled, lockedNow];
}

class SecurityPolicy extends Equatable {
  final int? lockoutAfterFailedLogins;
  final int? lockoutMinutes;

  const SecurityPolicy({this.lockoutAfterFailedLogins, this.lockoutMinutes});

  factory SecurityPolicy.fromJson(Map<String, dynamic> j) => SecurityPolicy(
        lockoutAfterFailedLogins: (j['lockout_after_failed_logins'] as num?)?.toInt(),
        lockoutMinutes: (j['lockout_minutes'] as num?)?.toInt(),
      );

  @override
  List<Object?> get props => [lockoutAfterFailedLogins, lockoutMinutes];
}

/// Real security counters from the server: sign-ins in the last 24 hours, account states and the lockout rule.
class SecuritySummary extends Equatable {
  final int windowHours;
  final int? loginSuccess;
  final int? loginFailure;
  final int? refreshTokenReuse;
  final String? lastLoginFailureAt;
  final int? auditWriteFailures;
  final SecurityAccounts accounts;
  final SecurityPolicy policy;

  const SecuritySummary({
    this.windowHours = 24,
    this.loginSuccess,
    this.loginFailure,
    this.refreshTokenReuse,
    this.lastLoginFailureAt,
    this.auditWriteFailures,
    this.accounts = const SecurityAccounts(),
    this.policy = const SecurityPolicy(),
  });

  factory SecuritySummary.fromJson(Map<String, dynamic> j) => SecuritySummary(
        windowHours: (j['window_hours'] as num?)?.toInt() ?? 24,
        loginSuccess: (j['login_success'] as num?)?.toInt(),
        loginFailure: (j['login_failure'] as num?)?.toInt(),
        refreshTokenReuse: (j['refresh_token_reuse'] as num?)?.toInt(),
        lastLoginFailureAt: j['last_login_failure_at'] as String?,
        auditWriteFailures: (j['audit_write_failures'] as num?)?.toInt(),
        accounts: j['accounts'] is Map
            ? SecurityAccounts.fromJson((j['accounts'] as Map).cast<String, dynamic>())
            : const SecurityAccounts(),
        policy: j['policy'] is Map
            ? SecurityPolicy.fromJson((j['policy'] as Map).cast<String, dynamic>())
            : const SecurityPolicy(),
      );

  @override
  List<Object?> get props => [windowHours, loginSuccess, loginFailure, refreshTokenReuse, lastLoginFailureAt, auditWriteFailures, accounts, policy];
}
