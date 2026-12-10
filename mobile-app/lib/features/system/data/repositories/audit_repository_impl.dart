import '../../../../core/network/api_client.dart';
import '../../domain/audit_entry.dart';
import '../../domain/entities/system_snapshots.dart';
import '../../domain/repositories/audit_repository.dart';

/// The audit trail read over `IApiClient`. The query, the entry parsing
/// and the cursor are copied from the page it replaces.
class AuditRepositoryImpl implements IAuditRepository {
  final IApiClient _apiClient;

  AuditRepositoryImpl({required IApiClient apiClient})
      : _apiClient = apiClient;

  @override
  Future<AuditPage> getAuditPage(
      {String? action, int beforeId = 0, int limit = 50}) async {
    final q = <String, String>{'limit': '$limit'};
    if (action != null) q['action'] = action;
    if (beforeId > 0) q['before_id'] = '$beforeId';
    final r = await _apiClient.get('/api/v1/audit', queryParams: q) as Map;
    return AuditPage(
      entries: [
        for (final e in r['entries'] as List)
          AuditEntry.fromJson((e as Map).cast<String, dynamic>()),
      ],
      nextBeforeId: (r['next_before_id'] as num?)?.toInt() ?? 0,
    );
  }
}
