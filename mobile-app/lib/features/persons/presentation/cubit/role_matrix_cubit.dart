import 'dart:async';

import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../zones/domain/entities/zone.dart';
import '../../../zones/domain/repositories/zones_repository.dart';
import '../../domain/entities/person_role.dart';
import '../../domain/repositories/person_role_repository.dart';
import 'person_error_message.dart';
import 'role_matrix_state.dart';

export 'role_matrix_state.dart';

/// Edits one role's zone-rule matrix: the overrides per zone and per
/// zone type over the role's defaults.
///
/// Edits are local until [save] replaces the whole matrix on the
/// server in one atomic call — there is no half-saved matrix. A cell
/// edited back to "inherit everything" leaves the matrix entirely,
/// because that is how the server represents it.
class RoleMatrixCubit extends Cubit<RoleMatrixState> {
  final IPersonRoleRepository _repository;
  final IZonesRepository _zonesRepository;

  RoleMatrixCubit({
    required IPersonRoleRepository repository,
    required IZonesRepository zonesRepository,
  })  : _repository = repository,
        _zonesRepository = zonesRepository,
        super(const RoleMatrixInitial());

  RoleMatrixLoaded? get _loaded {
    final s = state;
    return s is RoleMatrixLoaded ? s : null;
  }

  /// Loads the role's rules and the site's zones in parallel — the
  /// zones are the rows of the matrix, the rules its filled cells.
  ///
  /// The rules are the subject: without them there is nothing honest
  /// to edit, so their failure is an error state. The zones only
  /// supply the per-zone rows; if they fail, the matrix still opens
  /// with the zone-type rules editable and [RoleMatrixLoaded.zonesError]
  /// explaining the missing rows.
  Future<void> load(String siteId, PersonRole role) async {
    emit(const RoleMatrixLoading());
    // The zones outcome is captured as a value up front so a zones
    // failure can never surface as an unhandled error while the rules
    // are still in flight (or after they have already failed).
    final zonesOutcome = _zonesRepository.getZones(siteId).then(
          (zones) => (zones: zones, error: null as String?),
          onError: (Object e) =>
              (zones: const <Zone>[], error: personErrorMessage(e)),
        );
    final List<RoleZoneRule> rules;
    try {
      rules = await _repository.getRules(siteId, role.id);
    } catch (_) {
      emit(const RoleMatrixError(
          'The role rules could not be loaded. Check the connection and try again.'));
      return;
    }
    final zones = await zonesOutcome;
    emit(RoleMatrixLoaded(
      siteId: siteId,
      role: role,
      zones: zones.zones,
      // A stored cell that overrides nothing should not exist; if one
      // ever arrives it is dropped here so the editor never shows —
      // or re-sends — a rule the server would reject.
      rules: [
        for (final rule in rules)
          if (!rule.isEmpty) rule
      ],
      zonesError: zones.error,
    ));
  }

  /// Applies one cell edit locally: the rule replaces any cell with
  /// the same key, or leaves the matrix when it now inherits
  /// everything. Nothing reaches the server until [save].
  void updateRule(RoleZoneRule rule) {
    final loaded = _loaded;
    if (loaded == null) return;
    emit(loaded.copyWith(
      rules: [
        for (final r in loaded.rules)
          if (r.key != rule.key) r,
        if (!rule.isEmpty) rule,
      ],
      dirty: true,
      clearSaveError: true,
    ));
  }

  static bool _sameRules(List<RoleZoneRule> a, List<RoleZoneRule> b) {
    if (a.length != b.length) return false;
    final byKey = {for (final rule in b) rule.key: rule};
    return a.every((rule) => byKey[rule.key] == rule);
  }

  /// Saves the whole matrix in one atomic replace and adopts the
  /// matrix as the server stored it. Returns null on success or the
  /// message to show; on failure the edits stay, still dirty, with
  /// [RoleMatrixLoaded.saveError] set — a failed save never loses the
  /// operator's work or pretends it landed.
  Future<String?> save() async {
    final loaded = _loaded;
    if (loaded == null) return 'The role rules are not loaded yet.';
    if (loaded.saving) return null;
    final sent = [
      for (final rule in loaded.rules)
        if (!rule.isEmpty) rule,
    ];
    emit(loaded.copyWith(saving: true, clearSaveError: true));
    try {
      final saved =
          await _repository.replaceRules(loaded.siteId, loaded.role.id, sent);
      final current = _loaded;
      if (current != null) {
        // Edits made while the save was in flight are not on the
        // server yet: keep them and stay dirty rather than adopting
        // the saved matrix over the top of them.
        final editedMeanwhile = !_sameRules(current.rules, sent);
        emit(current.copyWith(
          rules: editedMeanwhile ? current.rules : saved,
          dirty: editedMeanwhile,
          saving: false,
          clearSaveError: true,
        ));
      }
      return null;
    } catch (e) {
      final message = personErrorMessage(e);
      final current = _loaded;
      if (current != null) {
        emit(current.copyWith(
          saving: false,
          dirty: true,
          saveError: message,
        ));
      }
      return message;
    }
  }

  /// Throws the local edits away and reads the matrix back from the
  /// server, so what is on screen is again what is enforced.
  void discard() {
    final loaded = _loaded;
    if (loaded == null) return;
    unawaited(load(loaded.siteId, loaded.role));
  }
}
