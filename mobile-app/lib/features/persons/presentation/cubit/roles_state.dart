import 'package:equatable/equatable.dart';

import '../../domain/entities/person_role.dart';

abstract class RolesState extends Equatable {
  const RolesState();

  @override
  List<Object?> get props => [];
}

class RolesInitial extends RolesState {
  const RolesInitial();
}

class RolesLoading extends RolesState {
  /// The last loaded roles, settings and shadow summary for [siteId],
  /// kept so a refresh does not blank the screen it already showed.
  /// All three are empty/null when nothing has loaded for this site
  /// yet — data from another site is never carried over.
  final String? siteId;
  final List<PersonRole> roles;
  final RoleRulesSettings? settings;
  final ShadowSummary? shadow;

  const RolesLoading({
    this.siteId,
    this.roles = const [],
    this.settings,
    this.shadow,
  });

  @override
  List<Object?> get props => [siteId, roles, settings, shadow];
}

class RolesLoaded extends RolesState {
  final String siteId;
  final List<PersonRole> roles;
  final RoleRulesSettings settings;

  /// The shadow summary, when it loaded. Its failure is non-fatal —
  /// the roles themselves are the screen's subject — so a failed
  /// summary leaves [shadow] null (or keeps the previous one) and
  /// explains itself in [shadowError] instead of failing the load.
  final ShadowSummary? shadow;
  final String? shadowError;

  const RolesLoaded(
    this.siteId,
    this.roles,
    this.settings, {
    this.shadow,
    this.shadowError,
  });

  RolesLoaded copyWith({
    List<PersonRole>? roles,
    RoleRulesSettings? settings,
    ShadowSummary? shadow,
    bool clearShadow = false,
    String? shadowError,
    bool clearShadowError = false,
  }) =>
      RolesLoaded(
        siteId,
        roles ?? this.roles,
        settings ?? this.settings,
        shadow: clearShadow ? null : (shadow ?? this.shadow),
        shadowError:
            clearShadowError ? null : (shadowError ?? this.shadowError),
      );

  @override
  List<Object?> get props => [siteId, roles, settings, shadow, shadowError];
}

class RolesError extends RolesState {
  final String message;

  const RolesError(this.message);

  @override
  List<Object?> get props => [message];
}
