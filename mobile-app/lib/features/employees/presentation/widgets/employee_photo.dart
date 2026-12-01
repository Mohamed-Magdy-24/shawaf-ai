import 'dart:typed_data';
import 'package:material_ui/material_ui.dart';
import '../../../../core/di/service_locator.dart';
import '../../../../core/ui/avatar.dart';
import '../../domain/repositories/employee_repository.dart';

/// Decrypted photo bytes are fetched once per session and kept in memory only (never written to disk).
class EmployeePhotoCache {
  EmployeePhotoCache._();
  /// Most photos kept at once. The oldest is dropped first, so a long session cannot grow without limit.
  static const int capacity = 200;
  static final Map<String, Future<Uint8List>> _byKey = {};
  static Future<Uint8List> load(
          String siteId, String employeeId, String photoId) =>
      _byKey.putIfAbsent('$siteId/$employeeId/$photoId', () {
        final f = sl<IEmployeeProfileRepository>()
            .getPhoto(siteId, employeeId, photoId);
        f.catchError((Object _) {
          _byKey.remove('$siteId/$employeeId/$photoId');
          return Uint8List(0);
        });
        while (_byKey.length >= capacity) {
          _byKey.remove(_byKey.keys.first);
        }
        return f;
      });
  /// Called on sign-out so the next person on this device never inherits photos.
  static void clear() => _byKey.clear();
  static void forget(String siteId, String employeeId, String photoId) =>
      _byKey.remove('$siteId/$employeeId/$photoId');
}

/// Round employee photo, falling back to initials when none is on file or it cannot be shown.
class EmployeePhoto extends StatelessWidget {
  final String siteId, employeeId, name;
  final String? photoId;
  final double size;
  const EmployeePhoto(
      {super.key,
      required this.siteId,
      required this.employeeId,
      required this.name,
      required this.photoId,
      this.size = 46});

  @override
  Widget build(BuildContext context) {
    final id = photoId;
    if (id == null) return InitialsAvatar(name: name, size: size);
    return SizedBox(
      width: size,
      height: size,
      child: FutureBuilder<Uint8List>(
        future: EmployeePhotoCache.load(siteId, employeeId, id),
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
