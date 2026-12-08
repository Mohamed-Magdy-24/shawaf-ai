import 'package:equatable/equatable.dart';

import 'floor_point.dart';

/// Engine defaults, mirrored from `ai-workers/worker/zones_v2/doors.py`
/// (`DEFAULT_LOITER_SEC` / `DEFAULT_TAILGATE_WINDOW_SEC`).
const double kDefaultDoorLoiterSec = 10.0;
const double kDefaultDoorTailgateWindowSec = 1.5;

/// A door as a directed crossing machine (`doors.py` `Door`): two parallel
/// tripwires on the floor plane — [outerLine] on the approach side and
/// [innerLine] inside — plus an [insidePoint] that orients them.
///
/// Crossing outer then inner, in that order, is an entry; inner then outer
/// is an exit; crossing only the outer line and turning back is an approach
/// and is never a violation. The [name] is a local display label only:
/// the backend door payload has no name field, so it is never sent to or
/// returned by the server; the engine works on [id] and geometry only.
class Door extends Equatable {
  final String id;
  final String name;
  final FloorLine outerLine;
  final FloorLine innerLine;
  final FloorPoint insidePoint;
  final double loiterSec;
  final double tailgateWindowSec;
  final bool badgeControlled;

  const Door({
    required this.id,
    required this.name,
    required this.outerLine,
    required this.innerLine,
    required this.insidePoint,
    this.loiterSec = kDefaultDoorLoiterSec,
    this.tailgateWindowSec = kDefaultDoorTailgateWindowSec,
    this.badgeControlled = false,
  });

  factory Door.fromJson(Map<String, dynamic> j) => Door(
        id: '${j['id'] ?? j['door_id'] ?? ''}',
        name: j['name'] as String? ?? '',
        outerLine: FloorLine.fromJson(
            (j['outer_line'] as Map).cast<String, dynamic>()),
        innerLine: FloorLine.fromJson(
            (j['inner_line'] as Map).cast<String, dynamic>()),
        insidePoint: FloorPoint.fromJson(j['inside_point']),
        loiterSec:
            (j['loiter_sec'] as num?)?.toDouble() ?? kDefaultDoorLoiterSec,
        tailgateWindowSec: (j['tailgate_window_sec'] as num?)?.toDouble() ??
            kDefaultDoorTailgateWindowSec,
        badgeControlled: j['badge_controlled'] as bool? ?? false,
      );

  // The backend door payload (floorDoorJSON) has no `name` field and the
  // server decodes bodies strictly, so the display label is NOT sent —
  // sending it (or the old `door_id` key) fails every write with a 400.
  Map<String, dynamic> toJson() => {
        if (id.isNotEmpty) 'id': id,
        'name': name,
        'outer_line': outerLine.toJson(),
        'inner_line': innerLine.toJson(),
        'inside_point': insidePoint.toJson(),
        'loiter_sec': loiterSec,
        'tailgate_window_sec': tailgateWindowSec,
        'badge_controlled': badgeControlled,
      };

  Door copyWith({
    String? id,
    String? name,
    FloorLine? outerLine,
    FloorLine? innerLine,
    FloorPoint? insidePoint,
    double? loiterSec,
    double? tailgateWindowSec,
    bool? badgeControlled,
  }) =>
      Door(
        id: id ?? this.id,
        name: name ?? this.name,
        outerLine: outerLine ?? this.outerLine,
        innerLine: innerLine ?? this.innerLine,
        insidePoint: insidePoint ?? this.insidePoint,
        loiterSec: loiterSec ?? this.loiterSec,
        tailgateWindowSec: tailgateWindowSec ?? this.tailgateWindowSec,
        badgeControlled: badgeControlled ?? this.badgeControlled,
      );

  @override
  List<Object?> get props => [
        id,
        name,
        outerLine,
        innerLine,
        insidePoint,
        loiterSec,
        tailgateWindowSec,
        badgeControlled
      ];
}
