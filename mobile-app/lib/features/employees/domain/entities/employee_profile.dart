import 'package:equatable/equatable.dart';
import '../../../../models/models.dart';

class PhotoMeta extends Equatable {
  final String id;
  final int width, height;
  const PhotoMeta(this.id, this.width, this.height);
  factory PhotoMeta.fromJson(Map<String, dynamic> j) =>
      PhotoMeta(j['id'] as String? ?? '', (j['width'] as num?)?.toInt() ?? 0, (j['height'] as num?)?.toInt() ?? 0);
  @override
  List<Object?> get props => [id, width, height];
}

class EmployeeViolation extends Equatable {
  final String id, type, cameraName, status;
  final DateTime createdAt;
  final bool hasClip;
  final String? incidentId;
  const EmployeeViolation({this.incidentId, required this.id, required this.type, required this.cameraName, required this.status, required this.createdAt, required this.hasClip});
  factory EmployeeViolation.fromJson(Map<String, dynamic> j) => EmployeeViolation(
        id: j['id'] as String? ?? '',
        type: j['type'] as String? ?? '',
        cameraName: j['camera_name'] as String? ?? j['camera_id'] as String? ?? '',
        status: j['status'] as String? ?? '',
        createdAt: DateTime.tryParse(j['created_at'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0),
        hasClip: j['has_clip'] == true,
        incidentId: j['incident_id'] as String?,
      );
  @override
  List<Object?> get props => [id, type, cameraName, status, createdAt, hasClip, incidentId];
}

class AuditEntry extends Equatable {
  final String action, actor;
  final DateTime at;
  const AuditEntry(this.action, this.actor, this.at);
  factory AuditEntry.fromJson(Map<String, dynamic> j) =>
      AuditEntry(j['action'] as String? ?? '', j['actor'] as String? ?? '', DateTime.tryParse(j['at'] as String? ?? '') ?? DateTime.fromMillisecondsSinceEpoch(0));
  @override
  List<Object?> get props => [action, actor, at];
}

/// Everything on file for one employee, as the server returns it. Photos and audit are empty for non-admins.
class EmployeeProfile extends Equatable {
  final Employee employee;
  final List<PhotoMeta> photos;
  final List<EmployeeViolation> violations;
  final List<AuditEntry> audit;
  const EmployeeProfile({required this.employee, required this.photos, required this.violations, required this.audit});

  factory EmployeeProfile.fromJson(Map<String, dynamic> j) => EmployeeProfile(
        employee: Employee.fromJson(j['employee'] as Map<String, dynamic>),
        photos: [for (final p in (j['photos'] as List? ?? const [])) PhotoMeta.fromJson(p as Map<String, dynamic>)],
        violations: [for (final v in (j['violations'] as List? ?? const [])) EmployeeViolation.fromJson(v as Map<String, dynamic>)],
        audit: [for (final a in (j['audit'] as List? ?? const [])) AuditEntry.fromJson(a as Map<String, dynamic>)],
      );

  @override
  List<Object?> get props => [employee, photos, violations, audit];
}

/// Per-file result of a photo upload, with the reason when a photo was refused.
class PhotoVerdict extends Equatable {
  final String name;
  final bool ok;
  final String? reason;
  const PhotoVerdict(this.name, this.ok, this.reason);
  factory PhotoVerdict.fromJson(Map<String, dynamic> j) => PhotoVerdict(j['name'] as String? ?? '', j['ok'] == true, j['reason'] as String?);
  @override
  List<Object?> get props => [name, ok, reason];
}
