import '../entities/system_snapshots.dart';

/// The one read behind the audit trail page: the append-only audit
/// trail, one page at a time, newest first.
abstract class IAuditRepository {
  /// One page of audit records. [action] filters to one server action
  /// code (null shows everything); [beforeId] pages older than a record
  /// id (0 starts at the newest); [limit] is the page size.
  Future<AuditPage> getAuditPage(
      {String? action, int beforeId = 0, int limit = 50});
}
