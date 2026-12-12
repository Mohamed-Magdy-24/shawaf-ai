import 'package:equatable/equatable.dart';

/// One unknown-person alert (spec ROLE_BASED_RULES §3.6): a person the
/// agent could not match to the registry or an active visit. An alert
/// accuses nobody — it waits in the queue for the operator to enroll
/// the person, mark a visit, or dismiss it with a reason. It is never
/// a violation and never counts as one.
class UnknownAlert extends Equatable {
  final String id;
  final String siteId;
  final String? zoneId;
  final String zoneName;
  final String zoneType;
  final String cameraId;
  final String cameraName;

  /// `routine` | `elevated` | `critical`, derived server-side from the
  /// zone type (a restricted zone is critical).
  final String severity;

  /// `not_enrolled` (clear face, no match) or `not_identifiable`
  /// (the face was not usable). The copy differs; the queue does not
  /// treat them as the same fact.
  final String identityStatus;

  /// PPE seen on the person, recorded as context for the operator —
  /// never as violations against an unclassified unknown.
  final Map<String, dynamic> ppeObservations;

  final String snapshotPath;
  final String clipPath;

  /// Whether the worker captured a usable face embedding. When false,
  /// marking a visit still records it, but re-sightings will alert
  /// again until a usable photo exists — the UI says so plainly.
  final bool hasEmbedding;

  final DateTime? firstSeenAt;
  final DateTime? lastSeenAt;
  final int sightingCount;

  /// `pending` | `enrolled` | `visit` | `dismissed` | `auto_cancelled`.
  final String status;
  final String? resolvedPersonId;
  final String? resolvedVisitId;
  final String? dismissReason;
  final String? resolvedBy;
  final DateTime? resolvedAt;
  final String rulesVersion;

  const UnknownAlert({
    required this.id,
    required this.siteId,
    this.zoneId,
    this.zoneName = '',
    this.zoneType = '',
    this.cameraId = '',
    this.cameraName = '',
    this.severity = 'routine',
    this.identityStatus = 'not_enrolled',
    this.ppeObservations = const {},
    this.snapshotPath = '',
    this.clipPath = '',
    this.hasEmbedding = false,
    this.firstSeenAt,
    this.lastSeenAt,
    this.sightingCount = 1,
    this.status = 'pending',
    this.resolvedPersonId,
    this.resolvedVisitId,
    this.dismissReason,
    this.resolvedBy,
    this.resolvedAt,
    this.rulesVersion = '',
  });

  bool get isPending => status == 'pending';
  bool get isCritical => severity == 'critical';
  bool get hasSnapshot => snapshotPath.isNotEmpty;
  bool get hasClip => clipPath.isNotEmpty;
  bool get faceNotClear => identityStatus == 'not_identifiable';

  factory UnknownAlert.fromJson(Map<String, dynamic> j) => UnknownAlert(
        id: '${j['id'] ?? ''}',
        siteId: '${j['site_id'] ?? ''}',
        zoneId: _text(j['zone_id']),
        zoneName: j['zone_name'] as String? ?? '',
        zoneType: j['zone_type'] as String? ?? '',
        cameraId: '${j['camera_id'] ?? ''}',
        cameraName: j['camera_name'] as String? ?? '',
        severity: j['severity'] as String? ?? 'routine',
        identityStatus: j['identity_status'] as String? ?? 'not_enrolled',
        ppeObservations: j['ppe_observations'] is Map
            ? (j['ppe_observations'] as Map).cast<String, dynamic>()
            : const {},
        snapshotPath: j['snapshot_path'] as String? ?? '',
        clipPath: j['clip_path'] as String? ?? '',
        hasEmbedding: j['has_embedding'] == true,
        firstSeenAt: DateTime.tryParse('${j['first_seen_at'] ?? ''}'),
        lastSeenAt: DateTime.tryParse('${j['last_seen_at'] ?? ''}'),
        sightingCount: (j['sighting_count'] as num?)?.toInt() ?? 1,
        status: j['status'] as String? ?? 'pending',
        resolvedPersonId: _text(j['resolved_person_id']),
        resolvedVisitId: _text(j['resolved_visit_id']),
        dismissReason: _text(j['dismiss_reason']),
        resolvedBy: _text(j['resolved_by']),
        resolvedAt: DateTime.tryParse('${j['resolved_at'] ?? ''}'),
        rulesVersion: j['rules_version'] as String? ?? '',
      );

  static String? _text(dynamic v) =>
      v is String && v.trim().isNotEmpty ? v : null;

  @override
  List<Object?> get props => [
        id, siteId, zoneId, zoneName, zoneType, cameraId, cameraName,
        severity, identityStatus, ppeObservations, snapshotPath, clipPath,
        hasEmbedding, firstSeenAt, lastSeenAt, sightingCount, status,
        resolvedPersonId, resolvedVisitId, dismissReason, resolvedBy,
        resolvedAt, rulesVersion,
      ];
}

/// A marked visit: the unknown person is expected, recognised under
/// the Visitor role until [validUntil], and never re-alerts inside
/// the window. The temporary embedding behind that recognition is
/// deleted at expiry; this record remains for the report.
class Visit extends Equatable {
  final String id;
  final String visitorName;
  final String hostName;
  final String purpose;
  final DateTime? validFrom;
  final DateTime? validUntil;

  /// Empty means the Visitor role's matrix decides.
  final List<String> allowedZoneIds;
  final String status;
  final bool hasEmbedding;

  const Visit({
    required this.id,
    this.visitorName = '',
    this.hostName = '',
    this.purpose = '',
    this.validFrom,
    this.validUntil,
    this.allowedZoneIds = const [],
    this.status = 'active',
    this.hasEmbedding = false,
  });

  factory Visit.fromJson(Map<String, dynamic> j) => Visit(
        id: '${j['id'] ?? ''}',
        visitorName: j['visitor_name'] as String? ?? '',
        hostName: j['host_name'] as String? ?? '',
        purpose: j['purpose'] as String? ?? '',
        validFrom: DateTime.tryParse('${j['valid_from'] ?? ''}'),
        validUntil: DateTime.tryParse('${j['valid_until'] ?? ''}'),
        allowedZoneIds: [
          for (final z in ((j['allowed_zone_ids'] as List?) ?? const [])) '$z',
        ],
        status: j['status'] as String? ?? 'active',
        hasEmbedding: j['has_embedding'] == true,
      );

  @override
  List<Object?> get props => [
        id, visitorName, hostName, purpose, validFrom, validUntil,
        allowedZoneIds, status, hasEmbedding,
      ];
}

/// A role the operator can assign when enrolling from an alert. The
/// full role editor is its own surface; the queue only needs the
/// picker's id, name and system marker.
class RoleOption extends Equatable {
  final String id;
  final String name;
  final bool isSystem;

  const RoleOption({required this.id, required this.name, this.isSystem = false});

  factory RoleOption.fromJson(Map<String, dynamic> j) => RoleOption(
        id: '${j['id'] ?? ''}',
        name: j['name'] as String? ?? '',
        isSystem: j['is_system'] == true,
      );

  @override
  List<Object?> get props => [id, name, isSystem];
}
