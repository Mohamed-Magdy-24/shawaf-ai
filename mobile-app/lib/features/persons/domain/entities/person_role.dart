import 'package:equatable/equatable.dart';

import '../../../zones/domain/entities/zone.dart';

/// Whether a role may be in a place at all. The wire value is the
/// backend's own string; an absent or unknown value reads as [denied] —
/// when the server says nothing the app must never present access as
/// granted.
enum RoleAccess {
  allowed('allowed', 'Allowed'),
  denied('denied', 'Denied');

  final String wire;
  final String label;

  const RoleAccess(this.wire, this.label);

  static RoleAccess fromWire(String? value) => RoleAccess.values.firstWhere(
        (a) => a.wire == value,
        orElse: () => RoleAccess.denied,
      );
}

/// How strictly the site's role rules are applied. [shadow] evaluates
/// the rules and reports what would have violated without raising real
/// violations; [enforce] raises them. An absent or unknown value reads
/// as [off] — the app never claims enforcement the server did not say.
enum RoleMode {
  off('off', 'Off'),
  shadow('shadow', 'Shadow'),
  enforce('enforce', 'Enforce');

  final String wire;
  final String label;

  const RoleMode(this.wire, this.label);

  static RoleMode fromWire(String? value) => RoleMode.values.firstWhere(
        (m) => m.wire == value,
        orElse: () => RoleMode.off,
      );
}

/// How severe an unknown-person alert is. The wire values are the
/// backend's own strings; an absent or unknown value has no severity
/// here (null), never a guessed one.
enum AlertSeverity {
  routine('routine', 'Routine'),
  elevated('elevated', 'Elevated'),
  critical('critical', 'Critical');

  final String wire;
  final String label;

  const AlertSeverity(this.wire, this.label);

  static AlertSeverity? fromWire(String? value) {
    for (final s in AlertSeverity.values) {
      if (s.wire == value) return s;
    }
    return null;
  }
}

/// The backend's severity seed for one zone type, mirrored so the
/// settings editor can name what "Default" resolves to: restricted
/// entry is critical, PPE-required (production) is elevated,
/// everything else routine. The server stays the authority — an
/// override saved here is sent explicitly, and clearing it returns
/// the zone type to this seed.
AlertSeverity defaultAlertSeverity(ZoneType type) => switch (type) {
      ZoneType.restrictedEntry => AlertSeverity.critical,
      ZoneType.ppeRequired => AlertSeverity.elevated,
      _ => AlertSeverity.routine,
    };

/// One role a person can hold at a site (worker, management, visitor,
/// ...). The role carries the defaults that apply wherever no zone rule
/// overrides them: whether the role may be present at all, whether a
/// mask / hairnet is required, and an optional dwell limit in minutes.
///
/// [isSystem] roles are seeded by the server and cannot be deleted;
/// [assignedCount] is how many people currently hold the role, which is
/// also what blocks deletion while it is non-zero.
class PersonRole extends Equatable {
  final String id;
  final String siteId;
  final String name;
  final String description;
  final bool isSystem;
  final RoleAccess defaultAccess;
  final bool defaultMaskRequired;
  final bool defaultHairnetRequired;

  /// Minutes the role may stay in one place before it counts as
  /// overstaying; null inherits the door threshold, 0 is no limit.
  final int? dwellLimitMin;
  final int sortOrder;
  final int assignedCount;
  final DateTime? createdAt;
  final DateTime? updatedAt;

  const PersonRole({
    required this.id,
    required this.siteId,
    required this.name,
    this.description = '',
    this.isSystem = false,
    required this.defaultAccess,
    required this.defaultMaskRequired,
    required this.defaultHairnetRequired,
    this.dwellLimitMin,
    this.sortOrder = 0,
    this.assignedCount = 0,
    this.createdAt,
    this.updatedAt,
  });

  /// The defaults in one honest line for list rows, composed from the
  /// fields themselves so it can never promise more than the role says.
  String get defaultsSummary {
    final ppe = switch ((defaultMaskRequired, defaultHairnetRequired)) {
      (true, true) => 'Mask + hairnet required by default',
      (true, false) => 'Mask required by default',
      (false, true) => 'Hairnet required by default',
      (false, false) => 'No mask or hairnet required by default',
    };
    return [
      'Access ${defaultAccess.wire} by default',
      ppe,
      if (dwellLimitMin == 0) 'Dwell: No limit',
      if (dwellLimitMin != null && dwellLimitMin != 0)
        'Dwell limit $dwellLimitMin min',
    ].join(' · ');
  }

  factory PersonRole.fromJson(Map<String, dynamic> j) => PersonRole(
        id: '${j['id'] ?? ''}',
        siteId: '${j['site_id'] ?? ''}',
        name: j['name'] as String? ?? '',
        description: j['description'] as String? ?? '',
        isSystem: j['is_system'] as bool? ?? false,
        defaultAccess: RoleAccess.fromWire(j['default_access'] as String?),
        defaultMaskRequired: j['default_mask_required'] as bool? ?? false,
        defaultHairnetRequired: j['default_hairnet_required'] as bool? ?? false,
        dwellLimitMin: (j['dwell_limit_min'] as num?)?.toInt(),
        sortOrder: (j['sort_order'] as num?)?.toInt() ?? 0,
        assignedCount: (j['assigned_count'] as num?)?.toInt() ?? 0,
        createdAt: DateTime.tryParse('${j['created_at'] ?? ''}'),
        updatedAt: DateTime.tryParse('${j['updated_at'] ?? ''}'),
      );

  PersonRole copyWith({
    String? name,
    String? description,
    bool? isSystem,
    RoleAccess? defaultAccess,
    bool? defaultMaskRequired,
    bool? defaultHairnetRequired,
    int? dwellLimitMin,
    bool clearDwellLimitMin = false,
    int? sortOrder,
    int? assignedCount,
  }) =>
      PersonRole(
        id: id,
        siteId: siteId,
        name: name ?? this.name,
        description: description ?? this.description,
        isSystem: isSystem ?? this.isSystem,
        defaultAccess: defaultAccess ?? this.defaultAccess,
        defaultMaskRequired: defaultMaskRequired ?? this.defaultMaskRequired,
        defaultHairnetRequired:
            defaultHairnetRequired ?? this.defaultHairnetRequired,
        dwellLimitMin:
            clearDwellLimitMin ? null : (dwellLimitMin ?? this.dwellLimitMin),
        sortOrder: sortOrder ?? this.sortOrder,
        assignedCount: assignedCount ?? this.assignedCount,
        createdAt: createdAt,
        updatedAt: updatedAt,
      );

  @override
  List<Object?> get props => [
        id,
        siteId,
        name,
        description,
        isSystem,
        defaultAccess,
        defaultMaskRequired,
        defaultHairnetRequired,
        dwellLimitMin,
        sortOrder,
        assignedCount,
        createdAt,
        updatedAt,
      ];
}

/// One cell of a role's rule matrix: the overrides for either one
/// specific zone ([zoneId] set) or every zone of a kind ([zoneType]
/// set) — exactly one of the two, as the server requires.
///
/// Every dimension is nullable and null means "inherit": the value
/// falls through to the less specific rule and finally to the role's
/// defaults (see [resolveRoleRule]). A rule whose dimensions are all
/// null says nothing and is rejected by the server, so such a cell is
/// simply omitted from the matrix instead ([isEmpty]).
class RoleZoneRule extends Equatable {
  final String? zoneId;
  final ZoneType? zoneType;
  final RoleAccess? access;
  final bool? maskRequired;
  final bool? hairnetRequired;
  final int? dwellLimitMin;

  /// When this rule applies; null inherits. A schedule with no windows
  /// is always active and therefore says nothing beyond inheriting, so
  /// it does not count as a set dimension (see [hasSchedule]).
  final ZoneSchedule? schedule;

  const RoleZoneRule({
    this.zoneId,
    this.zoneType,
    this.access,
    this.maskRequired,
    this.hairnetRequired,
    this.dwellLimitMin,
    this.schedule,
  });

  /// The matrix key of this cell: one cell per zone and per zone type.
  String get key =>
      zoneId != null ? 'zone:$zoneId' : 'type:${zoneType?.wire ?? ''}';

  bool get hasSchedule => schedule != null && schedule!.windows.isNotEmpty;

  /// True when the rule overrides nothing. Such a rule must not be
  /// sent: the server rejects an all-null rule, and omitting the cell
  /// is how "inherit everything" is expressed.
  bool get isEmpty =>
      access == null &&
      maskRequired == null &&
      hairnetRequired == null &&
      dwellLimitMin == null &&
      !hasSchedule;

  factory RoleZoneRule.fromJson(Map<String, dynamic> j) => RoleZoneRule(
        zoneId: _nonEmpty(j['zone_id']),
        zoneType: j['zone_type'] == null
            ? null
            : ZoneType.fromWire(j['zone_type'] as String?),
        access: j['access'] == null
            ? null
            : RoleAccess.fromWire(j['access'] as String?),
        maskRequired: j['mask_required'] as bool?,
        hairnetRequired: j['hairnet_required'] as bool?,
        dwellLimitMin: (j['dwell_limit_min'] as num?)?.toInt(),
        schedule:
            j['schedule'] == null ? null : ZoneSchedule.fromJson(j['schedule']),
      );

  static String? _nonEmpty(dynamic v) {
    final s = v as String?;
    return (s?.isEmpty ?? true) ? null : s;
  }

  /// The wire shape: exactly one of `zone_id` / `zone_type`, and every
  /// dimension present with null for "inherit".
  Map<String, dynamic> toJson() => {
        if (zoneId != null) 'zone_id': zoneId else 'zone_type': zoneType?.wire,
        'access': access?.wire,
        'mask_required': maskRequired,
        'hairnet_required': hairnetRequired,
        'dwell_limit_min': dwellLimitMin,
        'schedule': hasSchedule ? schedule!.toJson() : null,
      };

  /// The clear flags exist because null is a real value here ("back to
  /// inherit"), so passing nothing cannot mean both "keep" and "clear".
  RoleZoneRule copyWith({
    RoleAccess? access,
    bool clearAccess = false,
    bool? maskRequired,
    bool clearMask = false,
    bool? hairnetRequired,
    bool clearHairnet = false,
    int? dwellLimitMin,
    bool clearDwell = false,
    ZoneSchedule? schedule,
    bool clearSchedule = false,
  }) =>
      RoleZoneRule(
        zoneId: zoneId,
        zoneType: zoneType,
        access: clearAccess ? null : (access ?? this.access),
        maskRequired: clearMask ? null : (maskRequired ?? this.maskRequired),
        hairnetRequired:
            clearHairnet ? null : (hairnetRequired ?? this.hairnetRequired),
        dwellLimitMin:
            clearDwell ? null : (dwellLimitMin ?? this.dwellLimitMin),
        schedule: clearSchedule ? null : (schedule ?? this.schedule),
      );

  @override
  List<Object?> get props => [
        zoneId,
        zoneType,
        access,
        maskRequired,
        hairnetRequired,
        dwellLimitMin,
        schedule,
      ];
}

/// The site-wide role-rules settings: the enforcement [mode], which
/// role unknown people are treated as ([visitorRoleId], if any), and
/// how severe an unknown person is per zone type
/// ([severityByZoneType], zone-type wire value -> `routine` /
/// `elevated` / `critical`).
///
/// The server replaces this record wholesale on update: a field left
/// out of the update body is cleared, not kept. Callers changing one
/// field must send the current values of the others back — the
/// repository and cubit do this, and nothing else should call the
/// endpoint directly.
class RoleRulesSettings extends Equatable {
  final String siteId;
  final RoleMode mode;
  final String? visitorRoleId;
  final Map<String, String> severityByZoneType;

  const RoleRulesSettings({
    required this.siteId,
    required this.mode,
    this.visitorRoleId,
    this.severityByZoneType = const {},
  });

  factory RoleRulesSettings.fromJson(Map<String, dynamic> j) =>
      RoleRulesSettings(
        siteId: '${j['site_id'] ?? ''}',
        mode: RoleMode.fromWire(j['mode'] as String?),
        visitorRoleId: RoleZoneRule._nonEmpty(j['visitor_role_id']),
        severityByZoneType: {
          for (final e
              in ((j['severity_by_zone_type'] as Map?) ?? const {}).entries)
            '${e.key}': '${e.value}',
        },
      );

  /// The operator's severity override for [type], or null when the
  /// zone type follows the backend seed ([defaultAlertSeverity]).
  AlertSeverity? severityOverrideFor(ZoneType type) =>
      AlertSeverity.fromWire(severityByZoneType[type.wire]);

  /// The severity an unknown person in a [type] zone actually gets:
  /// the override when set, the seed otherwise.
  AlertSeverity severityFor(ZoneType type) =>
      severityOverrideFor(type) ?? defaultAlertSeverity(type);

  /// The clear flag exists because null is a real value for
  /// [visitorRoleId] ("no visitor role designated").
  RoleRulesSettings copyWith({
    RoleMode? mode,
    String? visitorRoleId,
    bool clearVisitorRole = false,
    Map<String, String>? severityByZoneType,
  }) =>
      RoleRulesSettings(
        siteId: siteId,
        mode: mode ?? this.mode,
        visitorRoleId:
            clearVisitorRole ? null : (visitorRoleId ?? this.visitorRoleId),
        severityByZoneType: severityByZoneType ?? this.severityByZoneType,
      );

  @override
  List<Object?> get props => [siteId, mode, visitorRoleId, severityByZoneType];
}

/// What shadow mode observed over a window: violations the rules
/// *would* have raised ([wouldViolate] by rule code, [byRole] by role
/// name), how many were [suppressed] as duplicates, and the unknown
/// people seen, by severity. This is the evidence an operator reads
/// before switching the site from shadow to enforce.
class ShadowSummary extends Equatable {
  final DateTime? from;
  final DateTime? to;
  final Map<String, int> wouldViolate;
  final int totalWouldViolate;
  final int suppressed;
  final Map<String, int> unknownBySeverity;
  final int totalUnknown;
  final Map<String, int> byRole;

  const ShadowSummary({
    this.from,
    this.to,
    this.wouldViolate = const {},
    this.totalWouldViolate = 0,
    this.suppressed = 0,
    this.unknownBySeverity = const {},
    this.totalUnknown = 0,
    this.byRole = const {},
  });

  /// Nothing would have violated and no unknown person was seen.
  bool get isEmpty =>
      totalWouldViolate == 0 && suppressed == 0 && totalUnknown == 0;

  factory ShadowSummary.fromJson(Map<String, dynamic> j) => ShadowSummary(
        from: DateTime.tryParse('${j['from'] ?? ''}'),
        to: DateTime.tryParse('${j['to'] ?? ''}'),
        wouldViolate: _counts(j['would_violate']),
        totalWouldViolate: (j['total_would_violate'] as num?)?.toInt() ?? 0,
        suppressed: (j['suppressed'] as num?)?.toInt() ?? 0,
        unknownBySeverity: _counts(j['unknown_by_severity']),
        totalUnknown: (j['total_unknown'] as num?)?.toInt() ?? 0,
        byRole: _counts(j['by_role']),
      );

  static Map<String, int> _counts(dynamic v) => {
        for (final e in ((v as Map?) ?? const {}).entries)
          '${e.key}': (e.value as num?)?.toInt() ?? 0,
      };

  @override
  List<Object?> get props => [
        from,
        to,
        wouldViolate,
        totalWouldViolate,
        suppressed,
        unknownBySeverity,
        totalUnknown,
        byRole,
      ];
}

/// A role's rule for one place after inheritance is resolved: every
/// dimension has a definite answer, so the UI can show what will
/// actually happen instead of making the operator chase nulls through
/// the matrix. [dwellLimitMin] and [schedule] stay nullable because
/// null dwell inherits the door threshold (0 = no limit) and a null
/// schedule is "always"; both are real answers, not missing ones.
class EffectiveRoleRule extends Equatable {
  final RoleAccess access;
  final bool maskRequired;
  final bool hairnetRequired;
  final int? dwellLimitMin;
  final ZoneSchedule? schedule;

  const EffectiveRoleRule({
    required this.access,
    required this.maskRequired,
    required this.hairnetRequired,
    this.dwellLimitMin,
    this.schedule,
  });

  @override
  List<Object?> get props =>
      [access, maskRequired, hairnetRequired, dwellLimitMin, schedule];
}

/// Resolves what [role] may do in [zone] (or in zones of [zoneType],
/// which defaults to the zone's own type) given the role's [rules].
///
/// Precedence is per dimension, most specific first: the rule for the
/// specific zone, then the rule for its zone type, then the role's
/// defaults. A dimension one level leaves null falls through on its
/// own, so a zone rule can tighten the mask requirement without
/// restating the access the type rule already set. This mirrors the
/// server's evaluation; it exists so the matrix editor can preview the
/// outcome of an edit before it is saved.
EffectiveRoleRule resolveRoleRule({
  required PersonRole role,
  required List<RoleZoneRule> rules,
  Zone? zone,
  ZoneType? zoneType,
}) {
  final type = zoneType ?? zone?.type;
  RoleZoneRule? specific;
  RoleZoneRule? byType;
  for (final rule in rules) {
    if (zone != null && rule.zoneId == zone.id) specific ??= rule;
    if (type != null && rule.zoneId == null && rule.zoneType == type) {
      byType ??= rule;
    }
  }
  return EffectiveRoleRule(
    access: specific?.access ?? byType?.access ?? role.defaultAccess,
    maskRequired: specific?.maskRequired ??
        byType?.maskRequired ??
        role.defaultMaskRequired,
    hairnetRequired: specific?.hairnetRequired ??
        byType?.hairnetRequired ??
        role.defaultHairnetRequired,
    dwellLimitMin:
        specific?.dwellLimitMin ?? byType?.dwellLimitMin ?? role.dwellLimitMin,
    schedule: (specific?.hasSchedule ?? false)
        ? specific!.schedule
        : (byType?.hasSchedule ?? false)
            ? byType!.schedule
            : null,
  );
}
