import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/ui/avatar.dart';
import '../../domain/repositories/person_repository.dart';

/// Enrollment photo bytes are fetched once per session and kept in memory
/// only (never written to disk), the same discipline as the employee
/// photo cache. Cleared on sign-out via SessionCaches.
class PersonPhotoCache {
  PersonPhotoCache._();

  /// Most photos kept at once. The oldest is dropped first, so a long
  /// session cannot grow without limit.
  static const int capacity = 200;
  static final Map<String, Future<Uint8List>> _byKey = {};

  static Future<Uint8List> load(String siteId, String personId) =>
      _byKey.putIfAbsent('$siteId/$personId', () {
        final f = sl<IPersonRepository>().getPhoto(siteId, personId);
        f.catchError((Object _) {
          _byKey.remove('$siteId/$personId');
          return Uint8List(0);
        });
        while (_byKey.length >= capacity) {
          _byKey.remove(_byKey.keys.first);
        }
        return f;
      });

  /// Called on sign-out so the next person on this device never inherits
  /// photos.
  static void clear() => _byKey.clear();

  static void forget(String siteId, String personId) =>
      _byKey.remove('$siteId/$personId');
}

/// Round registry photo, falling back to initials when the person has no
/// photo on file or it cannot be shown.
class PersonPhoto extends StatelessWidget {
  final String siteId;
  final String personId;
  final String name;
  final bool hasPhoto;
  final double size;

  const PersonPhoto({
    super.key,
    required this.siteId,
    required this.personId,
    required this.name,
    required this.hasPhoto,
    this.size = 46,
  });

  @override
  Widget build(BuildContext context) {
    if (!hasPhoto || !sl.isRegistered<IPersonRepository>()) {
      return InitialsAvatar(name: name, size: size);
    }
    return SizedBox(
      width: size,
      height: size,
      child: FutureBuilder<Uint8List>(
        future: PersonPhotoCache.load(siteId, personId),
        builder: (context, snap) {
          final bytes = snap.data;
          if (bytes != null && bytes.isNotEmpty) {
            return ClipOval(
                child: Image.memory(bytes,
                    fit: BoxFit.cover,
                    width: size,
                    height: size,
                    cacheWidth: (size * 2).round(),
                    gaplessPlayback: true));
          }
          return InitialsAvatar(name: name, size: size);
        },
      ),
    );
  }
}
