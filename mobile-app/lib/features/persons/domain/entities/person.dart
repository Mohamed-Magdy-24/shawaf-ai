import 'package:equatable/equatable.dart';

/// One person in the site's governed registry (spec:
/// PERSON_IDENTITY_AND_REPORTS.md). A person exists here only because an
/// operator enrolled them by hand with the site's own [businessId], a name
/// and a photo — the agent never creates registry entries on its own.
///
/// [photoEvidenceId] points at the enrollment photo in evidence storage;
/// the photo bytes themselves are fetched through the repository and are
/// never part of this entity.
class Person extends Equatable {
  final String id;
  final String siteId;
  final String businessId;
  final String fullName;
  final String? photoEvidenceId;
  final int violationCount;

  /// The person's role (spec: ROLE_BASED_RULES.md): exactly one per
  /// person, Worker by default. The server serves it as
  /// `role: {id, name, is_system}` on the person JSON.
  final String? roleId;
  final String? roleName;
  final bool roleIsSystem;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const Person({
    required this.id,
    required this.siteId,
    required this.businessId,
    required this.fullName,
    this.photoEvidenceId,
    this.violationCount = 0,
    this.roleId,
    this.roleName,
    this.roleIsSystem = false,
    this.createdAt,
    this.updatedAt,
  });

  bool get hasPhoto => photoEvidenceId != null && photoEvidenceId!.isNotEmpty;

  factory Person.fromJson(Map<String, dynamic> j) => Person(
        id: '${j['id'] ?? ''}',
        siteId: '${j['site_id'] ?? ''}',
        businessId: '${j['business_id'] ?? ''}',
        fullName: j['full_name'] as String? ?? '',
        // The backend's person JSON names the photo reference photo_id.
        photoEvidenceId: _photoId(j['photo_id'] ?? j['photo_evidence_id']),
        violationCount: (j['violation_count'] as num?)?.toInt() ?? 0,
        roleId: _roleField(j, 'id'),
        roleName: _roleField(j, 'name'),
        roleIsSystem: j['role'] is Map && (j['role'] as Map)['is_system'] == true,
        createdAt: DateTime.tryParse('${j['created_at'] ?? ''}'),
        updatedAt: DateTime.tryParse('${j['updated_at'] ?? ''}'),
      );

  static String? _roleField(Map<String, dynamic> j, String key) {
    final role = j['role'];
    if (role is! Map) return null;
    final v = role[key] as String?;
    return (v?.isEmpty ?? true) ? null : v;
  }

  static String? _photoId(dynamic v) {
    final s = v as String?;
    return (s?.isEmpty ?? true) ? null : s;
  }

  /// The create/update payload: only what the operator typed. The server
  /// owns the id, the photo reference and the counters.
  Map<String, dynamic> toPayload() => {
        'business_id': businessId,
        'full_name': fullName,
      };

  Person copyWith({
    String? businessId,
    String? fullName,
    String? photoEvidenceId,
    int? violationCount,
    String? roleId,
    String? roleName,
    bool? roleIsSystem,
  }) =>
      Person(
        id: id,
        siteId: siteId,
        businessId: businessId ?? this.businessId,
        fullName: fullName ?? this.fullName,
        photoEvidenceId: photoEvidenceId ?? this.photoEvidenceId,
        violationCount: violationCount ?? this.violationCount,
        roleId: roleId ?? this.roleId,
        roleName: roleName ?? this.roleName,
        roleIsSystem: roleIsSystem ?? this.roleIsSystem,
        createdAt: createdAt,
        updatedAt: updatedAt,
      );

  @override
  List<Object?> get props => [
        id,
        siteId,
        businessId,
        fullName,
        photoEvidenceId,
        violationCount,
        roleId,
        roleName,
        roleIsSystem,
        createdAt,
        updatedAt,
      ];
}
