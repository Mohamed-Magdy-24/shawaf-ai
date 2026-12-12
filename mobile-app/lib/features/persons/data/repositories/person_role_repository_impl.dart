import '../../../../core/network/api_client.dart';
import '../../domain/entities/person_role.dart';
import '../../domain/repositories/person_role_repository.dart';

/// Person-role contracts, aligned with the roles backend (slice 1).
/// Roles live in the site subtree under `/person-roles`; the settings
/// and shadow summary under `/role-rules`:
///
///   GET    /api/v1/sites/{siteId}/person-roles
///          -> {"roles": [role]}
///   POST   /api/v1/sites/{siteId}/person-roles          (admin)
///          body {name, description, default_access,
///          default_mask_required, default_hairnet_required,
///          dwell_limit_min} -> 201 role (bare)
///   PATCH  /api/v1/sites/{siteId}/person-roles/{roleId} (admin)
///          partial body; dwell_limit_min is tri-state on the server
///          (absent = leave, null = clear, number = set) — this client
///          always sends it because the form edits the whole role
///          -> role (bare)
///   DELETE /api/v1/sites/{siteId}/person-roles/{roleId} (admin)
///          -> {"deleted": true}; 409 for a system role, a role still
///          assigned to people, or one with active visits
///   GET    /api/v1/sites/{siteId}/person-roles/{roleId}/rules
///          -> {"role_id": ..., "rules": [rule]}
///   PUT    /api/v1/sites/{siteId}/person-roles/{roleId}/rules (admin)
///          body {"rules": [rule...]} — whole-matrix atomic replace;
///          a rule with every dimension null is rejected (400), as is
///          an unknown zone_id; exactly one of zone_id / zone_type
///          -> {"role_id": ..., "rules": [...]}
///   GET    /api/v1/sites/{siteId}/role-rules/settings
///          -> {site_id, mode, visitor_role_id,
///              severity_by_zone_type, updated_by, updated_at}
///   PUT    /api/v1/sites/{siteId}/role-rules/settings   (admin)
///          body {mode, visitor_role_id, severity_by_zone_type} —
///          the server CLEARS visitor_role_id and the severity map
///          when they are omitted, so they are always sent
///          -> settings
///   GET    /api/v1/sites/{siteId}/role-rules/shadow-summary
///          (optional ?from=&to= RFC3339; default last 7 days)
///          -> {site_id, from, to, would_violate,
///              total_would_violate, suppressed, unknown_by_severity,
///              total_unknown, by_role}
///
/// A role is `{id, site_id, name, description, is_system,
/// default_access, default_mask_required, default_hairnet_required,
/// dwell_limit_min, sort_order, assigned_count, created_at,
/// updated_at}` and is served bare on create/update; a rule is `{id,
/// role_id, zone_id, zone_type, access, mask_required,
/// hairnet_required, dwell_limit_min, schedule}` with exactly one of
/// zone_id / zone_type set and null dimensions meaning "inherit". The
/// unwrapping below also tolerates the wrapped shapes other features
/// use.
class PersonRoleRepositoryImpl implements IPersonRoleRepository {
  final IApiClient _apiClient;

  PersonRoleRepositoryImpl({required IApiClient apiClient})
      : _apiClient = apiClient;

  static String _roles(String siteId) => '/api/v1/sites/$siteId/person-roles';
  static String _role(String siteId, String roleId) =>
      '${_roles(siteId)}/$roleId';
  static String _rules(String siteId, String roleId) =>
      '${_role(siteId, roleId)}/rules';
  static String _settings(String siteId) =>
      '/api/v1/sites/$siteId/role-rules/settings';
  static String _shadowSummary(String siteId) =>
      '/api/v1/sites/$siteId/role-rules/shadow-summary';

  /// Collection endpoints answer wrapped: {"roles": [...]} /
  /// {"rules": [...]} (a bare list is also accepted), like the person
  /// registry collections.
  List<dynamic> _list(dynamic response, String key) {
    if (response is List) return response;
    if (response is Map) {
      final v = response[key] ?? response['data'];
      if (v is List) return v;
    }
    throw Exception('Invalid server response for person roles endpoint');
  }

  /// A single role is served bare; the wrapped shapes are tolerated.
  PersonRole _one(dynamic response) {
    if (response is Map) {
      var v = response['role'] ?? response['data'] ?? response;
      if (v is Map && v['role'] is Map) v = v['role'];
      if (v is Map) return PersonRole.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for person roles endpoint');
  }

  List<RoleZoneRule> _ruleList(dynamic response) => [
        for (final r in _list(response, 'rules'))
          RoleZoneRule.fromJson((r as Map).cast<String, dynamic>()),
      ];

  @override
  Future<List<PersonRole>> getRoles(String siteId) async {
    final response = await _apiClient.get(_roles(siteId));
    return [
      for (final r in _list(response, 'roles'))
        PersonRole.fromJson((r as Map).cast<String, dynamic>()),
    ];
  }

  /// The create/update payload: the whole role as the form shows it.
  /// `sort_order` is the server's to assign, so it is not sent.
  Map<String, dynamic> _roleBody({
    required String name,
    required String description,
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    required int? dwellLimitMin,
  }) =>
      {
        'name': name,
        'description': description,
        'default_access': defaultAccess.wire,
        'default_mask_required': defaultMaskRequired,
        'default_hairnet_required': defaultHairnetRequired,
        // Always present: on update, null is what clears an existing
        // limit (absent would leave it in place).
        'dwell_limit_min': dwellLimitMin,
      };

  @override
  Future<PersonRole> createRole(
    String siteId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  }) async =>
      _one(await _apiClient.post(
        _roles(siteId),
        body: _roleBody(
          name: name,
          description: description,
          defaultAccess: defaultAccess,
          defaultMaskRequired: defaultMaskRequired,
          defaultHairnetRequired: defaultHairnetRequired,
          dwellLimitMin: dwellLimitMin,
        ),
      ));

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
  }) async =>
      _one(await _apiClient.patch(
        _role(siteId, roleId),
        body: _roleBody(
          name: name,
          description: description,
          defaultAccess: defaultAccess,
          defaultMaskRequired: defaultMaskRequired,
          defaultHairnetRequired: defaultHairnetRequired,
          dwellLimitMin: dwellLimitMin,
        ),
      ));

  @override
  Future<void> deleteRole(String siteId, String roleId) async {
    await _apiClient.delete(_role(siteId, roleId));
  }

  @override
  Future<List<RoleZoneRule>> getRules(String siteId, String roleId) async =>
      _ruleList(await _apiClient.get(_rules(siteId, roleId)));

  @override
  Future<List<RoleZoneRule>> replaceRules(
    String siteId,
    String roleId,
    List<RoleZoneRule> rules,
  ) async {
    // Defense in depth (the matrix cubit drops empty cells too): an
    // all-null rule is a 400 on the server, and omitting the cell is
    // how "inherit everything" is expressed, so it never goes out.
    final response = await _apiClient.put(
      _rules(siteId, roleId),
      body: {
        'rules': [
          for (final rule in rules)
            if (!rule.isEmpty) rule.toJson(),
        ],
      },
    );
    return _ruleList(response);
  }

  @override
  Future<RoleRulesSettings> getSettings(String siteId) async {
    final response = await _apiClient.get(_settings(siteId));
    if (response is Map) {
      final v = response['settings'] ?? response['data'] ?? response;
      if (v is Map) {
        return RoleRulesSettings.fromJson(v.cast<String, dynamic>());
      }
    }
    throw Exception('Invalid server response for role rules settings');
  }

  @override
  Future<RoleRulesSettings> updateSettings(
    String siteId, {
    required RoleMode mode,
    String? visitorRoleId,
    Map<String, String> severityByZoneType = const {},
  }) async {
    // Every field is always sent, visitor_role_id included as an
    // explicit null: the server clears whatever the body omits, so a
    // mode-only change that left these out would silently drop the
    // visitor role and the severity map.
    final response = await _apiClient.put(
      _settings(siteId),
      body: {
        'mode': mode.wire,
        'visitor_role_id': visitorRoleId,
        'severity_by_zone_type': severityByZoneType,
      },
    );
    if (response is Map) {
      final v = response['settings'] ?? response['data'] ?? response;
      if (v is Map) {
        return RoleRulesSettings.fromJson(v.cast<String, dynamic>());
      }
    }
    throw Exception('Invalid server response for role rules settings');
  }

  @override
  Future<ShadowSummary> getShadowSummary(String siteId) async {
    // No from/to: the server's default window (last 7 days) is the
    // one the roles screen reports.
    final response = await _apiClient.get(_shadowSummary(siteId));
    if (response is Map) {
      final v = response['summary'] ?? response['data'] ?? response;
      if (v is Map) return ShadowSummary.fromJson(v.cast<String, dynamic>());
    }
    throw Exception('Invalid server response for shadow summary endpoint');
  }
}
