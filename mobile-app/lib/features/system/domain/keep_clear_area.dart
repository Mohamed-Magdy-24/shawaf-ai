import 'dart:ui' show Offset;

/// Parses the area the server sends (a list of [x, y] corners, or null).
List<Offset>? parseKeepClear(dynamic raw) {
  if (raw is! List) return null;
  final out = <Offset>[];
  for (final p in raw) {
    if (p is List && p.length == 2 && p[0] is num && p[1] is num) {
      out.add(Offset((p[0] as num).toDouble(), (p[1] as num).toDouble()));
    }
  }
  return out.length >= 3 ? out : null;
}
