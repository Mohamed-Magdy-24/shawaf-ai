import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/entities/person_role.dart';
import '../../domain/repositories/person_role_repository.dart';
import 'person_error_message.dart';
import 'roles_state.dart';

export 'roles_state.dart';

/// The site's person roles, the role-rules settings, and the shadow
/// summary that shows what the rules would have done. Loads follow
/// the person registry's shape; mutations return null on success or
/// the message to show, and update the loaded state in place so the
/// screen never reloads to reflect its own change.
class RolesCubit extends Cubit<RolesState> {
  final IPersonRoleRepository _repository;

  RolesCubit({required IPersonRoleRepository repository})
      : _repository = repository,
        super(const RolesInitial());

  RolesLoaded? get _loaded {
    final s = state;
    return s is RolesLoaded ? s : null;
  }

  /// Display order everywhere: the server's sort order, then name, so
  /// roles the server left unordered still list predictably.
  static List<PersonRole> _sorted(Iterable<PersonRole> roles) =>
      [...roles]..sort((a, b) {
          final byOrder = a.sortOrder.compareTo(b.sortOrder);
          return byOrder != 0
              ? byOrder
              : a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });

  Future<void> load(String siteId) async {
    // A refresh of the same site keeps what is on screen; another
    // site's roles are never shown under this site's name.
    final current = state;
    final keepLoaded =
        current is RolesLoaded && current.siteId == siteId ? current : null;
    final keepLoading =
        current is RolesLoading && current.siteId == siteId ? current : null;
    emit(RolesLoading(
      siteId: siteId,
      roles: keepLoaded?.roles ?? keepLoading?.roles ?? const [],
      settings: keepLoaded?.settings ?? keepLoading?.settings,
      shadow: keepLoaded?.shadow ?? keepLoading?.shadow,
    ));
    final List<PersonRole> roles;
    final RoleRulesSettings settings;
    try {
      (roles, settings) = await (
        _repository.getRoles(siteId),
        _repository.getSettings(siteId),
      ).wait;
    } catch (_) {
      emit(const RolesError(
          'Roles could not be loaded. Check the connection and try again.'));
      return;
    }
    // The shadow summary is evidence shown beside the roles, not the
    // subject of the screen: its failure must not take the roles down
    // with it, so it loads separately and reports its own error.
    ShadowSummary? shadow;
    String? shadowError;
    try {
      shadow = await _repository.getShadowSummary(siteId);
    } catch (e) {
      shadowError = personErrorMessage(e);
    }
    emit(RolesLoaded(
      siteId,
      _sorted(roles),
      settings,
      shadow: shadow,
      shadowError: shadowError,
    ));
  }

  /// Puts [saved] into the loaded list (replacing any role with the
  /// same id) in display order. When nothing is loaded there is no
  /// list to update; the next [load] reads the server's truth.
  void _upsert(PersonRole saved) {
    final loaded = _loaded;
    if (loaded == null) return;
    emit(loaded.copyWith(
      roles: _sorted([
        for (final r in loaded.roles)
          if (r.id != saved.id) r,
        saved,
      ]),
    ));
  }

  Future<String?> createRole(
    String siteId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  }) async {
    try {
      final role = await _repository.createRole(
        siteId,
        name: name,
        description: description,
        defaultAccess: defaultAccess,
        defaultMaskRequired: defaultMaskRequired,
        defaultHairnetRequired: defaultHairnetRequired,
        dwellLimitMin: dwellLimitMin,
      );
      _upsert(role);
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }

  Future<String?> updateRole(
    String siteId,
    String roleId, {
    required String name,
    String description = '',
    required RoleAccess defaultAccess,
    required bool defaultMaskRequired,
    required bool defaultHairnetRequired,
    int? dwellLimitMin,
  }) async {
    try {
      final role = await _repository.updateRole(
        siteId,
        roleId,
        name: name,
        description: description,
        defaultAccess: defaultAccess,
        defaultMaskRequired: defaultMaskRequired,
        defaultHairnetRequired: defaultHairnetRequired,
        dwellLimitMin: dwellLimitMin,
      );
      _upsert(role);
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }

  /// Deletes the role. A server refusal (system role, still assigned,
  /// active visits) comes back as the message to show and the role
  /// stays in the list, because it still exists.
  Future<String?> deleteRole(String siteId, String roleId) async {
    try {
      await _repository.deleteRole(siteId, roleId);
      final loaded = _loaded;
      if (loaded != null) {
        emit(loaded.copyWith(roles: [
          for (final r in loaded.roles)
            if (r.id != roleId) r,
        ]));
      }
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }

  /// Switches the site between off / shadow / enforce.
  ///
  /// The settings endpoint replaces the record wholesale and clears
  /// whatever the body omits, so the current visitor role and
  /// severity map are always sent back unchanged — changing the mode
  /// must never silently drop them. When nothing is loaded the
  /// current settings are read first, for the same reason.
  Future<String?> setMode(String siteId, RoleMode mode) async {
    try {
      final loaded = _loaded;
      final current = (loaded != null && loaded.siteId == siteId)
          ? loaded.settings
          : await _repository.getSettings(siteId);
      final saved = await _repository.updateSettings(
        siteId,
        mode: mode,
        visitorRoleId: current.visitorRoleId,
        severityByZoneType: current.severityByZoneType,
      );
      final after = _loaded;
      if (after != null && after.siteId == siteId) {
        emit(after.copyWith(settings: saved));
      }
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }

  /// Saves the visitor role and the per-zone-type unknown-alert
  /// severity overrides.
  ///
  /// Same wholesale-replace rule as [setMode]: the current mode is
  /// always sent back unchanged, so editing these settings can never
  /// silently switch enforcement. [severityByZoneType] is the full
  /// override map (zone-type wire value -> severity wire value);
  /// entries the editor does not know about ride along untouched
  /// because the caller merges its edits over the loaded map. When
  /// nothing is loaded the current settings are read first.
  Future<String?> saveVisitorAndSeverity(
    String siteId, {
    required String? visitorRoleId,
    required Map<String, String> severityByZoneType,
  }) async {
    try {
      final loaded = _loaded;
      final current = (loaded != null && loaded.siteId == siteId)
          ? loaded.settings
          : await _repository.getSettings(siteId);
      final saved = await _repository.updateSettings(
        siteId,
        mode: current.mode,
        visitorRoleId: visitorRoleId,
        severityByZoneType: severityByZoneType,
      );
      final after = _loaded;
      if (after != null && after.siteId == siteId) {
        emit(after.copyWith(settings: saved));
      }
      return null;
    } catch (e) {
      return personErrorMessage(e);
    }
  }

  /// Reloads only the shadow summary — e.g. after the operator has
  /// let shadow mode run a while and wants the latest evidence. A
  /// failure keeps the previous summary and records why it is stale.
  Future<void> refreshShadow(String siteId) async {
    if (_loaded == null) return;
    try {
      final shadow = await _repository.getShadowSummary(siteId);
      final loaded = _loaded;
      if (loaded != null && loaded.siteId == siteId) {
        emit(loaded.copyWith(shadow: shadow, clearShadowError: true));
      }
    } catch (e) {
      final loaded = _loaded;
      if (loaded != null && loaded.siteId == siteId) {
        emit(loaded.copyWith(shadowError: personErrorMessage(e)));
      }
    }
  }
}
