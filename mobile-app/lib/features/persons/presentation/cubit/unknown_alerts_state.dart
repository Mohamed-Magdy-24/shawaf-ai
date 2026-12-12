import 'package:equatable/equatable.dart';

import '../../../zones/domain/entities/zone.dart';
import '../../domain/entities/unknown_alert.dart';

abstract class UnknownAlertsState extends Equatable {
  const UnknownAlertsState();

  @override
  List<Object?> get props => [];
}

class UnknownAlertsInitial extends UnknownAlertsState {
  const UnknownAlertsInitial();
}

/// Queue data shared by the loading and loaded states, so filtering
/// or resolving never blanks what the operator is looking at.
mixin UnknownAlertsData {
  String get siteId;
  List<UnknownAlert> get alerts;
  List<RoleOption> get roles;
  List<Zone> get zones;
  String? get statusFilter;
  String? get severityFilter;
  int get pendingCount => alerts.where((a) => a.isPending).length;
}

class UnknownAlertsLoading extends UnknownAlertsState with UnknownAlertsData {
  @override
  final String siteId;
  @override
  final List<UnknownAlert> alerts;
  @override
  final List<RoleOption> roles;
  @override
  final List<Zone> zones;
  @override
  final String? statusFilter;
  @override
  final String? severityFilter;

  const UnknownAlertsLoading({
    required this.siteId,
    this.alerts = const [],
    this.roles = const [],
    this.zones = const [],
    this.statusFilter,
    this.severityFilter,
  });

  @override
  List<Object?> get props => [siteId, alerts, roles, zones, statusFilter, severityFilter];
}

class UnknownAlertsLoaded extends UnknownAlertsState with UnknownAlertsData {
  @override
  final String siteId;
  @override
  final List<UnknownAlert> alerts;
  @override
  final List<RoleOption> roles;
  @override
  final List<Zone> zones;
  @override
  final String? statusFilter;
  @override
  final String? severityFilter;

  /// The alert a resolution is in flight for, if any.
  final String? resolvingId;

  const UnknownAlertsLoaded({
    required this.siteId,
    this.alerts = const [],
    this.roles = const [],
    this.zones = const [],
    this.statusFilter,
    this.severityFilter,
    this.resolvingId,
  });

  UnknownAlertsLoaded copyWith({List<UnknownAlert>? alerts, String? resolvingId, bool clearResolving = false}) =>
      UnknownAlertsLoaded(
        siteId: siteId,
        alerts: alerts ?? this.alerts,
        roles: roles,
        zones: zones,
        statusFilter: statusFilter,
        severityFilter: severityFilter,
        resolvingId: clearResolving ? null : (resolvingId ?? this.resolvingId),
      );

  @override
  List<Object?> get props =>
      [siteId, alerts, roles, zones, statusFilter, severityFilter, resolvingId];
}

class UnknownAlertsError extends UnknownAlertsState {
  final String message;
  final String siteId;

  const UnknownAlertsError(this.message, {required this.siteId});

  @override
  List<Object?> get props => [message, siteId];
}
