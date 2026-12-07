import '../entities/security_summary.dart';

abstract class ISecurityRepository {
  /// Sign-in counters, account states and the lockout rule, read from the server.
  Future<SecuritySummary> getSecuritySummary();
}
