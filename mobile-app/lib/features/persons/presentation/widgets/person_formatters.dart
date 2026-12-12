import 'package:intl/intl.dart';

/// The display form of a stored violation type, the same transform
/// `SurveillanceEvent.label` applies: `restricted_zone.entry.detected`
/// reads "restricted zone entry detected".
String violationTypeLabel(String type) =>
    type.replaceAll(RegExp(r'[_.]+'), ' ').trim().toLowerCase();

/// "ppe missing ×3 · restricted zone entry ×2" — highest counts first,
/// the order an operator reads a breakdown in.
String byTypeSummary(Map<String, int> byType) {
  final entries = byType.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return entries.map((e) => '${violationTypeLabel(e.key)} ×${e.value}').join(' · ');
}

/// A dwell duration the way the reports show it: "1 h 24 min", "12 min",
/// "45 s". Zero reads "0 s" — a recorded figure, never blanked.
String formatDuration(int seconds) {
  final h = seconds ~/ 3600;
  final m = (seconds % 3600) ~/ 60;
  final s = seconds % 60;
  if (h > 0) return m > 0 ? '$h h $m min' : '$h h';
  if (m > 0) return s > 0 ? '$m min $s s' : '$m min';
  return '$s s';
}

String formatDateTime(DateTime? t) =>
    t == null ? 'Not recorded' : DateFormat('MMM d, yyyy, HH:mm').format(t.toLocal());

String formatTime(DateTime? t) =>
    t == null ? '—' : DateFormat('HH:mm').format(t.toLocal());

/// The display form of a role-rule code (spec ROLE_BASED_RULES §3.4):
/// `zone_access_denied` reads "Zone access denied". Unknown codes are
/// shown as stored, never guessed into a friendlier lie.
String ruleCodeLabel(String code) => switch (code) {
      'zone_access_denied' => 'Zone access denied',
      'ppe_mask_missing' => 'Mask missing',
      'ppe_hairnet_missing' => 'Hairnet missing',
      'dwell_over_limit' => 'Stayed over the dwell limit',
      _ => violationTypeLabel(code),
    };

/// "Zone access denied ×3 · Mask missing ×1" — the by-rule breakdown,
/// highest counts first, like [byTypeSummary].
String byRuleSummary(Map<String, int> byRule) {
  final entries = byRule.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  return entries.map((e) => '${ruleCodeLabel(e.key)} ×${e.value}').join(' · ');
}

/// Unknown-alert severity, as the queue labels it. Severity reads by
/// icon and label, never by colour alone.
String alertSeverityLabel(String severity) => switch (severity) {
      'critical' => 'Critical',
      'elevated' => 'Elevated',
      'routine' => 'Routine',
      _ => severity,
    };

/// Why the person is unknown, in the operator's terms: a clear face
/// with no match is a different fact from an unusable face.
String alertCauseLabel(String identityStatus) => switch (identityStatus) {
      'not_enrolled' => 'Unknown person — not enrolled',
      'not_identifiable' => 'Face not clear enough to identify',
      _ => 'Unknown person',
    };

/// How a resolved alert ended, for the history rows.
String alertStatusLabel(String status) => switch (status) {
      'pending' => 'Waiting',
      'enrolled' => 'Enrolled',
      'visit' => 'Marked as visit',
      'dismissed' => 'Dismissed',
      'auto_cancelled' => 'Identified later',
      _ => status,
    };
