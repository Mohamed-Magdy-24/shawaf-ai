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
