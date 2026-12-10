/// Parses the line the server sends ([x1, y1, x2, y2] or null).
List<double>? parseGateLine(dynamic raw) {
  if (raw is! List || raw.length != 4) return null;
  final v = [
    for (final n in raw)
      if (n is num) n.toDouble()
  ];
  return v.length == 4 ? v : null;
}
