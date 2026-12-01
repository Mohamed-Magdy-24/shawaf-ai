/// One line of the append-only audit trail, as the server returns it.
class AuditEntry {
  final int id;
  final DateTime at;
  final String actorType;
  final String actorLabel;
  final String action;
  final String resource;
  final Map<String, dynamic> details;

  const AuditEntry({
    required this.id,
    required this.at,
    required this.actorType,
    required this.actorLabel,
    required this.action,
    required this.resource,
    required this.details,
  });

  factory AuditEntry.fromJson(Map<String, dynamic> j) => AuditEntry(
        id: (j['id'] as num).toInt(),
        at: DateTime.parse(j['at'] as String).toLocal(),
        actorType: (j['actor_type'] as String?) ?? '',
        actorLabel: (j['actor_label'] as String?) ?? '',
        action: j['action'] as String,
        resource: (j['resource'] as String?) ?? '',
        details: (j['details'] as Map?)?.cast<String, dynamic>() ?? const {},
      );

  /// Plain words for the actions the server records. An unknown code is shown as it is, never hidden.
  static const _labels = <String, String>{
    'LOGIN_SUCCESS': 'Signed in',
    'LOGIN_FAILURE': 'Sign-in failed',
    'LOGOUT': 'Signed out',
    'REFRESH_TOKEN_REUSE': 'Old session token reused',
    'INCIDENT_MUTATION_ACKNOWLEDGE': 'Violation acknowledged',
    'INCIDENT_MUTATION_RESOLVE': 'Violation resolved',
    'INCIDENT_MUTATION_DISMISS': 'Violation dismissed',
    'VIOLATION_EVIDENCE_DOWNLOAD': 'Evidence downloaded',
    'VIOLATIONS_CLEANED': 'Violations cleaned',
    'VIOLATION_DELETED': 'Violation deleted',
    'CAMERA_UPDATED': 'Camera changed',
    'CAMERA_DELETED': 'Camera deleted',
    'RETENTION_CHANGED': 'Retention changed',
    'RETENTION_SWEPT': 'Old evidence deleted',
    'SITE_CREATED': 'Site created',
    'NVR_DELETED': 'NVR deleted',
    'SYSTEM_STARTUP': 'Server started',
    'WS_TICKET_MINTED': 'Live connection opened',
    'CRITICAL_ACTION': 'Critical action',
  };

  String get label => _labels[action] ?? action;

  /// Short, human summary of the details (key: value), without long ids.
  String get summary => details.entries
      .where((e) => e.value != null && '${e.value}'.isNotEmpty && e.key != 'token_id')
      .map((e) => '${e.key}: ${e.value}')
      .join('  ·  ');
}

/// The filters offered on the audit page: a label and the server action code (null shows everything).
const auditFilters = <(String, String?)>[
  ('All', null),
  ('Sign-ins', 'LOGIN_SUCCESS'),
  ('Failed sign-ins', 'LOGIN_FAILURE'),
  ('Acknowledged', 'INCIDENT_MUTATION_ACKNOWLEDGE'),
  ('Evidence downloads', 'VIOLATION_EVIDENCE_DOWNLOAD'),
  ('Cleaned', 'VIOLATIONS_CLEANED'),
  ('Retention', 'RETENTION_CHANGED'),
];
