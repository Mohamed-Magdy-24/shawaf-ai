import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../zones/domain/entities/zone.dart';
import '../../../zones/domain/repositories/zones_repository.dart';
import '../../domain/entities/unknown_alert.dart';
import '../../domain/repositories/unknown_alert_repository.dart';
import 'person_error_message.dart';
import 'unknown_alerts_state.dart';

export 'unknown_alerts_state.dart';

/// The outcome of one resolution: the updated alert on success, or
/// the message to show (a 409 from a second operator included).
typedef AlertResolveOutcome = ({UnknownAlert? alert, String? error});

/// The unknown-person queue for one site (spec ROLE_BASED_RULES
/// §3.6): pending alerts first, critical first — the server's order,
/// kept as served. Filters are server-side; roles and zones load
/// alongside for the resolve forms and degrade to empty pickers
/// rather than blocking the queue.
class UnknownAlertsCubit extends Cubit<UnknownAlertsState> {
  final IUnknownAlertRepository _repository;
  final IZonesRepository? _zonesRepository;

  UnknownAlertsCubit({
    required IUnknownAlertRepository repository,
    IZonesRepository? zonesRepository,
  })  : _repository = repository,
        _zonesRepository = zonesRepository,
        super(const UnknownAlertsInitial());

  Future<void> load(
    String siteId, {
    String? status = 'pending',
    String? severity,
  }) async {
    final current = state;
    final previous = current is UnknownAlertsData ? current as UnknownAlertsData : null;
    emit(UnknownAlertsLoading(
      siteId: siteId,
      alerts: previous != null && previous.siteId == siteId
          ? previous.alerts
          : const [],
      roles: previous?.roles ?? const [],
      zones: previous?.zones ?? const [],
      statusFilter: status,
      severityFilter: severity,
    ));
    try {
      final alerts = await _repository.getAlerts(
        siteId,
        status: status,
        severity: severity,
      );
      // Picker data is best-effort: the queue itself must never wait
      // on, or fail with, the role/zone lists.
      var roles = <RoleOption>[];
      var zones = <Zone>[];
      try {
        roles = await _repository.getRoles(siteId);
      } catch (_) {}
      try {
        zones = await _zonesRepository?.getZones(siteId) ?? const [];
      } catch (_) {}
      emit(UnknownAlertsLoaded(
        siteId: siteId,
        alerts: alerts,
        roles: roles,
        zones: zones,
        statusFilter: status,
        severityFilter: severity,
      ));
    } catch (e) {
      emit(UnknownAlertsError(personErrorMessage(e), siteId: siteId));
    }
  }

  Future<AlertResolveOutcome> enroll(
    String alertId, {
    required String businessId,
    required String fullName,
    String? roleId,
  }) =>
      _resolve(alertId, (siteId) => _repository.enrollFromAlert(
            siteId,
            alertId,
            businessId: businessId,
            fullName: fullName,
            roleId: roleId,
          ));

  Future<AlertResolveOutcome> markAsVisit(
    String alertId, {
    String visitorName = '',
    String hostName = '',
    String purpose = '',
    required DateTime validFrom,
    required DateTime validUntil,
    List<String> allowedZoneIds = const [],
  }) =>
      _resolve(alertId, (siteId) async {
        final result = await _repository.markAsVisit(
          siteId,
          alertId,
          visitorName: visitorName,
          hostName: hostName,
          purpose: purpose,
          validFrom: validFrom,
          validUntil: validUntil,
          allowedZoneIds: allowedZoneIds,
        );
        return result.alert;
      });

  Future<AlertResolveOutcome> dismiss(String alertId, {required String reason}) =>
      _resolve(alertId, (siteId) => _repository.dismiss(siteId, alertId, reason: reason));

  Future<AlertResolveOutcome> _resolve(
    String alertId,
    Future<UnknownAlert> Function(String siteId) action,
  ) async {
    final current = state;
    if (current is! UnknownAlertsLoaded) {
      return (alert: null, error: 'The queue is not loaded yet.');
    }
    emit(current.copyWith(resolvingId: alertId));
    try {
      final updated = await action(current.siteId);
      final alerts = [
        for (final a in current.alerts) a.id == alertId ? updated : a,
      ];
      // A resolved alert leaves the pending queue; under any other
      // filter it stays, showing its outcome.
      final visible = current.statusFilter == 'pending'
          ? alerts.where((a) => a.isPending).toList()
          : alerts;
      emit(current.copyWith(alerts: visible, clearResolving: true));
      return (alert: updated, error: null);
    } catch (e) {
      emit(current.copyWith(clearResolving: true));
      return (alert: null, error: personErrorMessage(e));
    }
  }
}
