import 'package:equatable/equatable.dart';
import '../audit_entry.dart';

/// Everything the settings page's accounts tab renders: the accounts on
/// this server, in the server's order, each row the map the server
/// returned (username, is_admin, disabled). The create, reset, disable
/// and delete flows are dialog machinery on the page; they are not part
/// of the snapshot.
class AccountsSnapshot extends Equatable {
  final List<Map<String, dynamic>> accounts;

  const AccountsSnapshot({required this.accounts});

  @override
  List<Object?> get props => [accounts];
}

/// One page of the audit trail as the repository returns it: the entries
/// and the cursor the next older page starts from (0 when there is none).
class AuditPage extends Equatable {
  final List<AuditEntry> entries;
  final int nextBeforeId;

  const AuditPage({required this.entries, required this.nextBeforeId});

  @override
  List<Object?> get props => [entries, nextBeforeId];
}

/// Everything the audit page renders for one filter: every entry loaded
/// so far for that filter (older pages append), and the cursor for the
/// next older page. The filter itself is the page's presentation state;
/// the snapshot only records which action it was loaded for, so a stale
/// snapshot is never rendered under a different filter.
class AuditSnapshot extends Equatable {
  final String? action;
  final List<AuditEntry> entries;
  final int nextBeforeId;

  const AuditSnapshot({
    required this.action,
    required this.entries,
    required this.nextBeforeId,
  });

  @override
  List<Object?> get props => [action, entries, nextBeforeId];
}

/// Everything the diagnostics page renders: the backend health document
/// as the server returns it. The status words and the uptime wording are
/// the page's own derivation from this document.
class DiagnosticsSnapshot extends Equatable {
  final Map<String, dynamic> health;

  const DiagnosticsSnapshot({required this.health});

  @override
  List<Object?> get props => [health];
}
