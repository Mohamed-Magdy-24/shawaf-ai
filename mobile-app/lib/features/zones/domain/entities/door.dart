import 'package:equatable/equatable.dart';

import 'floor_point.dart';

/// Engine defaults, mirrored from `ai-workers/worker/zones_v2/doors.py`
/// (`DEFAULT_LOITER_SEC` / `DEFAULT_TAILGATE_WINDOW_SEC`).
const double kDefaultDoorLoiterSec = 10.0;
const double kDefaultDoorTailgateWindowSec = 1.5;

/// What a door is for. The wire value is the backend's own string.
///
/// - [entrance]: an ordinary way in or out; crossings are counted, that
///   is all.
/// - [restricted]: a door only some people may use; an entry by anyone
///   else is a violation.
/// - [dwell]: a door into a room people stay in for a while (the bathroom
///   door is the case this exists for). Entry opens a dwell episode and
///   exit closes it; stays longer than the door's dwell threshold are
///   flagged in the per-person dwell report. Crossings are all that is
///   ever measured — there is no sensing inside the room.
enum DoorKind {
  entrance('entrance'),
  restricted('restricted'),
  dwell('dwell');

  final String wire;

  const DoorKind(this.wire);

  static DoorKind fromWire(String? value) => DoorKind.values.firstWhere(
        (k) => k.wire == value,
        orElse: () => DoorKind.entrance,
      );
}

/// A door as a directed crossing machine (`doors.py` `Door`): two parallel
/// tripwires on the floor plane — [outerLine] on the approach side and
/// [innerLine] inside — plus an [insidePoint] that orients them.
///
/// Crossing outer then inner, in that order, is an entry; inner then outer
/// is an exit; crossing only the outer line and turning back is an approach
/// and is never a violation. The [name] is a display label persisted by
/// the backend (migration 00035) and returned on reads; the engine works
/// on [id] and geometry only.
class Door extends Equatable {
  final String id;
  final String name;
  final FloorLine outerLine;
  final FloorLine innerLine;
  final FloorPoint insidePoint;
  final double loiterSec;
  final double tailgateWindowSec;
  final bool badgeControlled;

  /// What the door is for; see [DoorKind]. Doors saved before kinds
  /// existed read as [DoorKind.entrance].
  final DoorKind kind;

  /// Dwell doors only: a stay longer than this many minutes is flagged
  /// in the dwell report. Null on other kinds (and on a dwell door the
  /// operator has not set a threshold for yet — the editor requires one
  /// before such a door can be saved).
  final int? dwellThresholdMin;

  /// Dwell doors only: also raise an inbox alert when a stay passes the
  /// threshold. Off by default — over-threshold stays are report-only
  /// unless the operator turns this on.
  final bool dwellAlertInbox;

  const Door({
    required this.id,
    required this.name,
    required this.outerLine,
    required this.innerLine,
    required this.insidePoint,
    this.loiterSec = kDefaultDoorLoiterSec,
    this.tailgateWindowSec = kDefaultDoorTailgateWindowSec,
    this.badgeControlled = false,
    this.kind = DoorKind.entrance,
    this.dwellThresholdMin,
    this.dwellAlertInbox = false,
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
        kind: DoorKind.fromWire(j['kind'] as String?),
        dwellThresholdMin: (j['dwell_threshold_min'] as num?)?.toInt(),
        dwellAlertInbox: j['dwell_alert_inbox'] as bool? ?? false,
      );

  // The server decodes bodies strictly: keys must match floorDoorJSON
  // exactly (`id`, never the old `door_id`). `name` is accepted and
  // persisted since migration 00035.
  Map<String, dynamic> toJson() => {
        if (id.isNotEmpty) 'id': id,
        'name': name,
        'outer_line': outerLine.toJson(),
        'inner_line': innerLine.toJson(),
        'inside_point': insidePoint.toJson(),
        'loiter_sec': loiterSec,
        'tailgate_window_sec': tailgateWindowSec,
        'badge_controlled': badgeControlled,
        'kind': kind.wire,
        if (dwellThresholdMin != null) 'dwell_threshold_min': dwellThresholdMin,
        if (kind == DoorKind.dwell) 'dwell_alert_inbox': dwellAlertInbox,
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
    DoorKind? kind,
    int? dwellThresholdMin,
    bool? dwellAlertInbox,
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
        kind: kind ?? this.kind,
        dwellThresholdMin: dwellThresholdMin ?? this.dwellThresholdMin,
        dwellAlertInbox: dwellAlertInbox ?? this.dwellAlertInbox,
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
        badgeControlled,
        kind,
        dwellThresholdMin,
        dwellAlertInbox
      ];
}
