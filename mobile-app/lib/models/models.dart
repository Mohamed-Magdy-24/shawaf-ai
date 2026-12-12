import 'dart:convert';
import 'package:equatable/equatable.dart';

part 'models_people.dart';

class Site extends Equatable {
  final String id;
  final String code;
  final String name;
  final String timezone;
  final bool isActive;

  const Site({
    required this.id,
    required this.code,
    required this.name,
    required this.timezone,
    required this.isActive,
  });

  factory Site.fromJson(Map<String, dynamic> json) {
    return Site(
      id: json['id'] ?? '',
      code: json['code'] ?? '',
      name: json['name'] ?? '',
      timezone: json['timezone'] ?? '', // empty = the server sent none; the UI says so instead of inventing a zone
      isActive: json['is_active'] ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'code': code,
        'name': name,
        'timezone': timezone,
        'is_active': isActive,
      };

  @override
  List<Object?> get props => [id, code, name, timezone, isActive];
}

class Camera extends Equatable {
  final String id;
  final String siteId;
  final String name;

  /// 0 means the camera has no stored target ('not set').
  final int fpsTarget;
  String get fpsTargetLabel => fpsTarget > 0 ? '$fpsTarget' : 'not set';

  /// One readable frame-rate line, or empty when nothing is known.
  String get fpsSummary {
    final live = currentFPS > 0 ? currentFPS.toStringAsFixed(1) : null;
    if (live != null && fpsTarget > 0) return '$live of $fpsTarget FPS';
    if (live != null) return '$live FPS';
    if (fpsTarget > 0) return 'Target $fpsTarget FPS';
    return '';
  }
  final bool isActive;
  final String healthStatus;

  /// Honest label for the stored health signal. DISCONNECTED only means the
  /// worker has sent no heartbeat (inference not running); it does not mean
  /// the camera or its live view is down.
  String get healthLabel {
    switch (healthStatus.toUpperCase()) {
      case 'STREAMING':
        return 'STREAMING';
      case 'COVERAGE_LOST':
        return 'COVERAGE LOST';
      case 'DEGRADED':
        return 'DEGRADED';
      default:
        return 'NO WORKER SIGNAL';
    }
  }

  bool get hasLiveHealthSignal {
    final h = healthStatus.toUpperCase();
    return h == 'STREAMING' || h == 'COVERAGE_LOST' || h == 'DEGRADED';
  }

  final double currentFPS;
  final String? lastHeartbeat;
  final String? rtspUrl;
  final String? nvrId;
  final String? onvifHost;
  final String? inferenceStatus;
  final String? inferenceMessage;

  const Camera({
    required this.id,
    required this.siteId,
    required this.name,
    required this.fpsTarget,
    required this.isActive,
    required this.healthStatus,
    required this.currentFPS,
    this.lastHeartbeat,
    this.rtspUrl,
    this.nvrId,
    this.onvifHost,
    this.inferenceStatus,
    this.inferenceMessage,
  });

  factory Camera.fromJson(Map<String, dynamic> json) {
    return Camera(
      id: json['id'] ?? json['camera_id'] ?? '',
      siteId: json['site_id'] ?? '',
      name: json['name'] ?? '',
      fpsTarget: (json['fps_target'] as num?)?.toInt() ?? 0,
      isActive: json['is_active'] ?? true,
      healthStatus: json['health_status'] ?? 'DISCONNECTED',
      currentFPS: (json['current_fps'] as num?)?.toDouble() ?? 0.0,
      lastHeartbeat: json['last_heartbeat'],
      rtspUrl: json['rtsp_url'] ?? json['rtsp_sub_url'],
      nvrId: json['nvr_id'],
      onvifHost: json['onvif_host'],
      inferenceStatus: json['inference_status'],
      inferenceMessage: json['inference_message'],
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'site_id': siteId,
        'name': name,
        'fps_target': fpsTarget,
        'is_active': isActive,
        'health_status': healthStatus,
        'current_fps': currentFPS,
        'last_heartbeat': lastHeartbeat,
        'rtsp_url': rtspUrl,
        'nvr_id': nvrId,
        'onvif_host': onvifHost,
      };

  @override
  List<Object?> get props => [
        id,
        siteId,
        name,
        fpsTarget,
        isActive,
        healthStatus,
        currentFPS,
        lastHeartbeat,
        rtspUrl,
        nvrId,
        onvifHost
      ];
}

class Zone extends Equatable {
  final String id;
  final String siteId;
  final String cameraId;
  final String name;
  final String zoneType;
  final String severity;
  final List<List<double>> polygon;
  final bool isActive;

  const Zone({
    required this.id,
    required this.siteId,
    required this.cameraId,
    required this.name,
    required this.zoneType,
    required this.severity,
    required this.polygon,
    required this.isActive,
  });

  factory Zone.fromJson(Map<String, dynamic> json) {
    List<List<double>> poly = [];
    if (json['polygon'] != null) {
      var raw = json['polygon'];
      if (raw is String) {
        raw = jsonDecode(raw);
      }
      if (raw is List) {
        for (var pt in raw) {
          if (pt is List && pt.length >= 2) {
            poly.add([(pt[0] as num).toDouble(), (pt[1] as num).toDouble()]);
          }
        }
      }
    }
    return Zone(
      id: json['id'] ?? '',
      siteId: json['site_id'] ?? '',
      cameraId: json['camera_id'] ?? '',
      name: json['name'] ?? '',
      zoneType: json['zone_type'] ?? 'INTRUSION',
      severity: (json['severity'] as String?) ?? 'UNKNOWN',
      polygon: poly,
      isActive: json['is_active'] ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'site_id': siteId,
        'camera_id': cameraId,
        'name': name,
        'zone_type': zoneType,
        'severity': severity,
        'polygon': polygon,
        'is_active': isActive,
      };

  @override
  List<Object?> get props =>
      [id, siteId, cameraId, name, zoneType, severity, polygon, isActive];
}

class SurveillanceEvent extends Equatable {
  final String id;
  final String siteId;
  final String cameraId;
  final String zoneId;
  final String eventType;
  final String severity;
  final String state;
  final double confidence;
  final int trackId;
  final DateTime occurredAt;
  final Map<String, dynamic> metadata;

  /// Human label for the stored event type, e.g. restricted_zone.entry.detected -> restricted zone entry detected.
  String get label => eventType.replaceAll(RegExp(r'[_.]+'), ' ').trim().toLowerCase();

  String? get employeeName => metadata['employee_name'] as String?;
  String? get incidentId => metadata['incident_id'] as String?;
  String? get employeeId => metadata['employee_id'] as String?;
  String? get siteName => metadata['site_name'] as String?;
  String? get cameraName => metadata['camera_name'] as String?;

  /// Where it happened and under which rule, as stored with the violation. Null when the sighting was not inside a named zone.
  String? get zoneName => _text(metadata['zone_name']);
  String? get ruleText => _text(metadata['rule_text']);
  String? get personName => _text(metadata['person_name']) ?? _text(metadata['employee_name']);
  String? get department => _text(metadata['department']);

  /// The role-rule decision snapshot (migration 00040): the role held
  /// and the rule that fired when this violation was decided. Null on
  /// legacy violations, which were never role-evaluated.
  String? get roleName => _text(metadata['role_name']);
  String? get ruleCode => _text(metadata['rule_code']);
  String? get identityStatus => _text(metadata['identity_status']);
  String? get visitId => _text(metadata['visit_id']);
  bool get hasRoleSnapshot => roleName != null || ruleCode != null;
  static String? _text(dynamic v) => v is String && v.trim().isNotEmpty ? v : null;
  String? get snapshotUrl =>
      (metadata['snapshot_url'] as String?) ??
      (metadata['snapshot_rel_path'] as String?);
  String? get acknowledgedBy => metadata['acknowledged_by'] as String?;
  String? get acknowledgedAt => metadata['acknowledged_at'] as String?;
  String? get resolvedBy => metadata['resolved_by'] as String?;
  String? get resolvedAt => metadata['resolved_at'] as String?;
  String? get notes =>
      (metadata['notes'] as String?) ??
      (metadata['operator_notes'] as String?) ??
      (metadata['dismissal_reason'] as String?);

  const SurveillanceEvent({
    required this.id,
    required this.siteId,
    required this.cameraId,
    required this.zoneId,
    required this.eventType,
    required this.severity,
    required this.state,
    required this.confidence,
    required this.trackId,
    required this.occurredAt,
    required this.metadata,
  });

  SurveillanceEvent copyWith({
    String? id,
    String? siteId,
    String? cameraId,
    String? zoneId,
    String? eventType,
    String? severity,
    String? state,
    double? confidence,
    int? trackId,
    DateTime? occurredAt,
    Map<String, dynamic>? metadata,
  }) {
    return SurveillanceEvent(
      id: id ?? this.id,
      siteId: siteId ?? this.siteId,
      cameraId: cameraId ?? this.cameraId,
      zoneId: zoneId ?? this.zoneId,
      eventType: eventType ?? this.eventType,
      severity: severity ?? this.severity,
      state: state ?? this.state,
      confidence: confidence ?? this.confidence,
      trackId: trackId ?? this.trackId,
      occurredAt: occurredAt ?? this.occurredAt,
      metadata: metadata ?? this.metadata,
    );
  }

  factory SurveillanceEvent.fromJson(Map<String, dynamic> json) {
    Map<String, dynamic> meta = {};
    if (json['metadata'] != null) {
      if (json['metadata'] is String) {
        try {
          meta = jsonDecode(json['metadata']);
        } catch (_) {}
      } else if (json['metadata'] is Map<String, dynamic>) {
        meta = json['metadata'];
      }
    }
    // Live events carry the zone, rule and person at the top level; stored violations carry them in metadata.
    for (final k in const ['zone_name', 'rule_text', 'employee_name', 'employee_id', 'camera_name', 'incident_id', 'role_name', 'rule_code', 'identity_status', 'visit_id', 'rules_version']) {
      if (json[k] != null) meta.putIfAbsent(k, () => json[k]);
    }
    return SurveillanceEvent(
      id: json['id'] ?? '',
      siteId: json['site_id'] ?? '',
      cameraId: json['camera_id'] ?? '',
      zoneId: json['zone_id'] ?? '',
      eventType: json['event_type'] ?? 'UNKNOWN',
      severity: (json['severity'] as String?) ?? 'UNKNOWN',
      state: json['state'] ?? 'NEW',
      confidence: (json['confidence'] as num?)?.toDouble() ?? 1.0,
      trackId: json['track_id'] ?? 0,
      occurredAt: json['occurred_at'] != null
          ? DateTime.tryParse(json['occurred_at']) ?? DateTime.now()
          : DateTime.now(),
      metadata: meta,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'site_id': siteId,
        'camera_id': cameraId,
        'zone_id': zoneId,
        'event_type': eventType,
        'severity': severity,
        'state': state,
        'confidence': confidence,
        'track_id': trackId,
        'occurred_at': occurredAt.toIso8601String(),
        'metadata': metadata,
      };

  @override
  List<Object?> get props => [
        id,
        siteId,
        cameraId,
        zoneId,
        eventType,
        severity,
        state,
        confidence,
        trackId,
        occurredAt,
        metadata
      ];
}
