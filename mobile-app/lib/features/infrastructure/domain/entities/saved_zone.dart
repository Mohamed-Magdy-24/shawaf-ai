import '../../../cameras/domain/zone_rule.dart';

/// One saved zone as the backend reports it.
class SavedZone {
  final String id, cameraId, cameraName;
  final ZoneRule rule;
  const SavedZone(
      {required this.id,
      required this.cameraId,
      required this.cameraName,
      required this.rule});

  /// Returns null for an entry that is not a usable zone, so one bad row never breaks the page.
  static SavedZone? tryParse(dynamic j) {
    if (j is! Map || j['camera_id'] is! String) return null;
    final cameraId = j['camera_id'] as String;
    final name = j['name'] is String ? j['name'] as String : '';
    final rule = ZoneRule.fromJson(j['rule']);
    return SavedZone(
      id: '${j['id'] ?? cameraId}',
      cameraId: cameraId,
      cameraName:
          j['camera_name'] is String && (j['camera_name'] as String).isNotEmpty
              ? j['camera_name'] as String
              : cameraId,
      rule: rule.name.isEmpty ? rule.copyWith(name: name) : rule,
    );
  }
}
