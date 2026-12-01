/// In-memory caches that hold a signed-in person's data (photos, evidence images).
/// Each registers its clear function once; sign-out empties them all.
class SessionCaches {
  SessionCaches._();
  static final List<void Function()> _clearers = [];

  static void register(void Function() clear) => _clearers.add(clear);

  static void clearAll() {
    for (final clear in _clearers) {
      clear();
    }
  }
}
