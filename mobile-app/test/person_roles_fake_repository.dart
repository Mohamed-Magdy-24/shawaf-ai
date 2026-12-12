import 'package:shawaf_ai_mobile/features/persons/domain/entities/person_role.dart';
import 'package:shawaf_ai_mobile/features/persons/domain/repositories/person_role_repository.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/zone.dart';

PersonRole role(
  String id, {
  String name = 'Worker',
  bool isSystem = true,
  RoleAccess defaultAccess = RoleAccess.denied,
  bool mask = true,
  bool hairnet = true,
  int? dwell,
  int assigned = 0,
  int sortOrder = 0,
}) =>
    PersonRole(
      id: id,
      siteId: 's1',
      name: name,
      description: '',
      isSystem: isSystem,
      defaultAccess: defaultAccess,
      defaultMaskRequired: mask,
      defaultHairnetRequired: hairnet,
      dwellLimitMin: dwell,
      sortOrder: sortOrder,
      assignedCount: assigned,
    );

class FakePersonRoleRepository implements IPersonRoleRepository {
  bool deny = false;
  bool shadowDeny = false;
  List<PersonRole> stored = [
    role('r-worker', assigned: 12),
    role('r-mgmt',
        name: 'Management',
        defaultAccess: RoleAccess.allowed,
        mask: false,
        hairnet: false,
        assigned: 3,
        sortOrder: 1),
    role('r-visitor', name: 'Visitor', isSystem: false, sortOrder: 2),
  ];
  List<RoleZoneRule> rules = const [];
  RoleRulesSettings settings = const RoleRulesSettings(
    siteId: 's1',
    mode: RoleMode.shadow,
    visitorRoleId: 'r-visitor',
    severityByZoneType: {'restricted_entry': 'critical'},
  );
  ShadowSummary shadow = const ShadowSummary(
    wouldViolate: {'zone_access_denied': 4, 'ppe_hairnet_missing': 2},
    totalWouldViolate: 6,
    suppressed: 9,
    unknownBySeverity: {'routine': 3, 'critical': 1},
    totalUnknown: 4,
    byRole: {'Worker': 6},
  );

  /// Last settings write, so tests can prove a mode change never clears
  /// the visitor role or severity overrides the server would drop.
  ({
    RoleMode mode,
    String? visitorRoleId,
    Map<String, String> severity
  })? lastSettingsWrite;
  List<RoleZoneRule>? lastRulesWrite;
  int created = 0;

  @override
  Future<List<PersonRole>> getRoles(String siteId) async {
    if (deny) throw Exception('offline');
    return List.of(stored);
  }

  @override
  Future<PersonRole> createRole(
    String siteId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  }) async {
    if (deny) {
      throw Exception('A role with this name already exists in this site.');
    }
    created++;
    final r = PersonRole(
      id: 'r-new$created',
      siteId: siteId,
      name: name,
      description: description,
      isSystem: false,
      defaultAccess: defaultAccess,
      defaultMaskRequired: defaultMaskRequired,
      defaultHairnetRequired: defaultHairnetRequired,
      dwellLimitMin: dwellLimitMin,
      sortOrder: 100,
      assignedCount: 0,
    );
    stored = [...stored, r];
    return r;
  }

  @override
  Future<PersonRole> updateRole(
    String siteId,
    String roleId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  }) async {
    if (deny) throw Exception('offline');
    final old = stored.firstWhere((r) => r.id == roleId);
    final updated = PersonRole(
      id: old.id,
      siteId: old.siteId,
      name: name,
      description: description,
      isSystem: old.isSystem,
      defaultAccess: defaultAccess,
      defaultMaskRequired: defaultMaskRequired,
      defaultHairnetRequired: defaultHairnetRequired,
      dwellLimitMin: dwellLimitMin,
      sortOrder: old.sortOrder,
      assignedCount: old.assignedCount,
    );
    stored = [for (final r in stored) r.id == roleId ? updated : r];
    return updated;
  }

  @override
  Future<void> deleteRole(String siteId, String roleId) async {
    if (deny) throw Exception('This role cannot be deleted.');
    stored = [
      for (final r in stored)
        if (r.id != roleId) r
    ];
  }

  @override
  Future<List<RoleZoneRule>> getRules(String siteId, String roleId) async {
    if (deny) throw Exception('offline');
    return List.of(rules);
  }

  @override
  Future<List<RoleZoneRule>> replaceRules(
      String siteId, String roleId, List<RoleZoneRule> newRules) async {
    if (deny) throw Exception('offline');
    lastRulesWrite = List.of(newRules);
    rules = List.of(newRules);
    return List.of(rules);
  }

  @override
  Future<RoleRulesSettings> getSettings(String siteId) async {
    if (deny) throw Exception('offline');
    return settings;
  }

  @override
  Future<RoleRulesSettings> updateSettings(
    String siteId, {
    required RoleMode mode,
    String? visitorRoleId,
    Map<String, String> severityByZoneType = const {},
  }) async {
    if (deny) throw Exception('Only an administrator can do this.');
    lastSettingsWrite = (
      mode: mode,
      visitorRoleId: visitorRoleId,
      severity: severityByZoneType,
    );
    settings = RoleRulesSettings(
      siteId: siteId,
      mode: mode,
      visitorRoleId: visitorRoleId,
      severityByZoneType: severityByZoneType,
    );
    return settings;
  }

  @override
  Future<ShadowSummary> getShadowSummary(String siteId) async {
    if (shadowDeny) throw Exception('offline');
    return shadow;
  }
}

/// A zones repository that only answers the zone list the matrix editor
/// needs; everything else is unimplemented on purpose.
class FakeZonesListRepository {
  List<Zone> zones = const [
    Zone(
      id: 'z-line',
      name: 'Line 1',
      type: ZoneType.ppeRequired,
      polygon: [],
      schedule: ZoneSchedule(),
    ),
    Zone(
      id: 'z-store',
      name: 'Store',
      type: ZoneType.restrictedEntry,
      polygon: [],
      schedule: ZoneSchedule(),
    ),
  ];
  bool deny = false;
}
