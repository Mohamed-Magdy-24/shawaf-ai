import '../entities/person_role.dart';

/// The site's person roles, their zone-rule matrices, and the
/// site-wide role-rules settings (mode, visitor role, unknown-person
/// severity).
///
/// Endpoint contract (roles backend slice 1; see the implementation
/// for the exact routes). Roles and their rules live under
/// `/person-roles` in the site subtree; the settings and the shadow
/// summary under `/role-rules`. Writes are administrator-only on the
/// server.
abstract class IPersonRoleRepository {
  /// Every role defined at the site, in the server's order.
  ///
  /// `GET /api/v1/sites/{siteId}/person-roles` -> `{"roles": [role]}`
  Future<List<PersonRole>> getRoles(String siteId);

  /// Defines a new role with its defaults. The server assigns the id
  /// and the sort position.
  ///
  /// `POST /api/v1/sites/{siteId}/person-roles` (admin) -> 201 role
  Future<PersonRole> createRole(
    String siteId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  });

  /// Saves the whole role as edited in the form. [dwellLimitMin] is
  /// always sent, so null clears an existing limit rather than leaving
  /// it — the endpoint's tri-state (absent = leave) is deliberately
  /// not used, because the form always shows the current value.
  ///
  /// `PATCH /api/v1/sites/{siteId}/person-roles/{roleId}` (admin)
  /// -> role
  Future<PersonRole> updateRole(
    String siteId,
    String roleId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  });

  /// Deletes the role. The server refuses with 409 while the role is
  /// a system role, still assigned to people, or has active visits;
  /// that refusal reaches the caller as the thrown error's message.
  ///
  /// `DELETE /api/v1/sites/{siteId}/person-roles/{roleId}` (admin)
  /// -> `{"deleted": true}`
  Future<void> deleteRole(String siteId, String roleId);

  /// The role's whole rule matrix: one [RoleZoneRule] per overridden
  /// zone / zone type. Cells that inherit everything are absent.
  ///
  /// `GET /api/v1/sites/{siteId}/person-roles/{roleId}/rules`
  /// -> `{"role_id": ..., "rules": [rule]}`
  Future<List<RoleZoneRule>> getRules(String siteId, String roleId);

  /// Replaces the role's whole matrix atomically and returns the
  /// matrix as stored. Rules that override nothing
  /// ([RoleZoneRule.isEmpty]) are dropped before sending: the server
  /// rejects an all-null rule, and omitting the cell is how
  /// "inherit everything" is expressed.
  ///
  /// `PUT /api/v1/sites/{siteId}/person-roles/{roleId}/rules` (admin),
  /// body `{"rules": [rule...]}` -> `{"role_id": ..., "rules": [...]}`
  Future<List<RoleZoneRule>> replaceRules(
    String siteId,
    String roleId,
    List<RoleZoneRule> rules,
  );

  /// The site's role-rules settings.
  ///
  /// `GET /api/v1/sites/{siteId}/role-rules/settings` -> settings
  Future<RoleRulesSettings> getSettings(String siteId);

  /// Replaces the site's role-rules settings wholesale. The server
  /// clears [visitorRoleId] and [severityByZoneType] when they are
  /// omitted from the body, so this call always sends them: a caller
  /// changing only the mode must pass the current values back (the
  /// roles cubit does exactly that).
  ///
  /// `PUT /api/v1/sites/{siteId}/role-rules/settings` (admin),
  /// body `{mode, visitor_role_id, severity_by_zone_type}` -> settings
  Future<RoleRulesSettings> updateSettings(
    String siteId, {
    required RoleMode mode,
    String? visitorRoleId,
    Map<String, String> severityByZoneType = const {},
  });

  /// What shadow mode would have raised over the server's default
  /// window (the last 7 days).
  ///
  /// `GET /api/v1/sites/{siteId}/role-rules/shadow-summary` -> summary
  Future<ShadowSummary> getShadowSummary(String siteId);
}
