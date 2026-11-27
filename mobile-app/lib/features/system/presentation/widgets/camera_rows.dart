/// The camera list as the API client hands it back: the client unwraps the
/// `cameras` key, so the answer is normally a list, but a whole object is
/// accepted too. Anything else is an empty list.
List<Map<String, dynamic>> cameraRows(dynamic r) {
  final raw = r is Map ? r['cameras'] : r;
  return [
    for (final c in (raw is List ? raw : const []))
      if (c is Map) Map<String, dynamic>.from(c)
  ];
}
