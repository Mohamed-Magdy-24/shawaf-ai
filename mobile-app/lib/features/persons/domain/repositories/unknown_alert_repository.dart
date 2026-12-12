import 'dart:typed_data';

import '../entities/unknown_alert.dart';

/// The unknown-person resolution queue of one site (spec
/// ROLE_BASED_RULES §3.6, §5). Alerts arrive pending, critical first;
/// the operator resolves each by enrolling the person, marking a
/// visit, or dismissing with a reason. Resolving an alert another
/// operator already resolved answers 409 — surfaced, never hidden.
abstract class IUnknownAlertRepository {
  /// The queue, filtered server-side. Null filters mean "all".
  Future<List<UnknownAlert>> getAlerts(
    String siteId, {
    String? status,
    String? severity,
    String? identityStatus,
  });

  /// Roles for the enroll picker's assignment. Read-only here; role
  /// definitions are edited on the roles surface.
  Future<List<RoleOption>> getRoles(String siteId);

  /// Enrolls the person from the alert: the snapshot becomes the
  /// enrollment photo server-side and the alert links to the new
  /// person. [roleId] null lets the server default (Worker).
  Future<UnknownAlert> enrollFromAlert(
    String siteId,
    String alertId, {
    required String businessId,
    required String fullName,
    String? roleId,
  });

  /// Marks the alert as a visit. Bounds are explicit so the window is
  /// the operator's local day, never a server-side guess. Empty
  /// [allowedZoneIds] means the Visitor role's matrix decides.
  Future<({UnknownAlert alert, Visit visit})> markAsVisit(
    String siteId,
    String alertId, {
    String visitorName = '',
    String hostName = '',
    String purpose = '',
    required DateTime validFrom,
    required DateTime validUntil,
    List<String> allowedZoneIds = const [],
  });

  /// Dismisses with a required reason; audit-logged server-side.
  Future<UnknownAlert> dismiss(String siteId, String alertId, {required String reason});

  /// Evidence photo bytes for one alert.
  Future<Uint8List> getAlertSnapshot(String siteId, String alertId);

  /// Evidence clip bytes for one alert.
  Future<Uint8List> getAlertClip(String siteId, String alertId);
}
