import 'package:equatable/equatable.dart';

import '../../../zones/domain/entities/zone.dart';
import '../../domain/entities/person_role.dart';

abstract class RoleMatrixState extends Equatable {
  const RoleMatrixState();

  @override
  List<Object?> get props => [];
}

class RoleMatrixInitial extends RoleMatrixState {
  const RoleMatrixInitial();
}

class RoleMatrixLoading extends RoleMatrixState {
  const RoleMatrixLoading();
}

/// One role's rule matrix, loaded and editable.
///
/// [rules] holds only the cells that override something — a cell that
/// inherits everything is absent, exactly as the server stores it.
/// [dirty] means the matrix on screen differs from the server's and
/// has not been saved; [saving] is a save in flight; [saveError] is
/// why the last save failed (the edits are still here and still
/// dirty). [zonesError] means the site's zones could not be loaded:
/// the per-zone rows are missing, but the zone-type rules remain
/// editable, so the matrix still opens instead of failing whole.
class RoleMatrixLoaded extends RoleMatrixState {
  final String siteId;
  final PersonRole role;
  final List<Zone> zones;
  final List<RoleZoneRule> rules;
  final bool dirty;
  final bool saving;
  final String? saveError;
  final String? zonesError;

  const RoleMatrixLoaded({
    required this.siteId,
    required this.role,
    required this.zones,
    required this.rules,
    this.dirty = false,
    this.saving = false,
    this.saveError,
    this.zonesError,
  });

  /// The override cell for this specific zone, if the operator set one.
  RoleZoneRule? ruleForZone(Zone zone) {
    for (final rule in rules) {
      if (rule.zoneId == zone.id) return rule;
    }
    return null;
  }

  /// The override cell for every zone of this kind, if one was set.
  RoleZoneRule? ruleForType(ZoneType type) {
    for (final rule in rules) {
      if (rule.zoneId == null && rule.zoneType == type) return rule;
    }
    return null;
  }

  /// What this role may actually do in [zone] once the specific-zone
  /// rule, the zone-type rule and the role defaults are resolved —
  /// the preview the editor shows next to each row.
  EffectiveRoleRule effectiveForZone(Zone zone) =>
      resolveRoleRule(role: role, rules: rules, zone: zone);

  /// What this role may do in a zone of [type] that has no rule of
  /// its own: the type rule over the role defaults.
  EffectiveRoleRule effectiveForType(ZoneType type) =>
      resolveRoleRule(role: role, rules: rules, zoneType: type);

  RoleMatrixLoaded copyWith({
    List<Zone>? zones,
    List<RoleZoneRule>? rules,
    bool? dirty,
    bool? saving,
    String? saveError,
    bool clearSaveError = false,
    String? zonesError,
    bool clearZonesError = false,
  }) =>
      RoleMatrixLoaded(
        siteId: siteId,
        role: role,
        zones: zones ?? this.zones,
        rules: rules ?? this.rules,
        dirty: dirty ?? this.dirty,
        saving: saving ?? this.saving,
        saveError: clearSaveError ? null : (saveError ?? this.saveError),
        zonesError: clearZonesError ? null : (zonesError ?? this.zonesError),
      );

  @override
  List<Object?> get props =>
      [siteId, role, zones, rules, dirty, saving, saveError, zonesError];
}

class RoleMatrixError extends RoleMatrixState {
  final String message;

  const RoleMatrixError(this.message);

  @override
  List<Object?> get props => [message];
}
