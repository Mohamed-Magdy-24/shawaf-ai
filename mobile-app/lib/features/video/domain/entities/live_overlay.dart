import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

/// One person the AI worker really detected in the latest inferred frame (0..1 coordinates).
class OverlayPerson {
  final double x1, y1, x2, y2, confidence;
  final int trackId;
  final bool inZone;

  /// Face-match lead, present only while the admin has face matching on.
  final String? employeeId, employeeName, department;
  final double? identityConfidence;

  /// 'worker' (matched to an enrolled employee, a lead to confirm), 'visitor' (looked at, no match, matching on)
  /// or 'person' (the worker cannot tell: matching off, nobody enrolled, or too early).
  final String role;

  /// Seconds this person has been inside the zone; null when outside it.
  final double? dwellSec;

  /// True while this person has a violation no supervisor has closed. The server decides; the video only draws it.
  final bool violating;
  const OverlayPerson(this.x1, this.y1, this.x2, this.y2, this.confidence,
      this.trackId, this.inZone,
      {this.employeeId,
      this.employeeName,
      this.department,
      this.identityConfidence,
      this.role = 'person',
      this.dwellSec,
      this.violating = false});

  // Value equality: every poll parses fresh instances, and the painter's
  // shouldRepaint compares snapshots — without it, unchanged polls repaint.
  @override
  bool operator ==(Object other) =>
      other is OverlayPerson &&
      other.x1 == x1 &&
      other.y1 == y1 &&
      other.x2 == x2 &&
      other.y2 == y2 &&
      other.confidence == confidence &&
      other.trackId == trackId &&
      other.inZone == inZone &&
      other.employeeId == employeeId &&
      other.employeeName == employeeName &&
      other.department == department &&
      other.identityConfidence == identityConfidence &&
      other.role == role &&
      other.dwellSec == dwellSec &&
      other.violating == violating;

  @override
  int get hashCode => Object.hash(x1, y1, x2, y2, confidence, trackId, inZone,
      employeeId, employeeName, department, identityConfidence, role, dwellSec, violating);
}

/// How long the zone has been occupied or empty, measured by the worker from real tracks.
class ZoneTimerState {
  final bool occupied, seenOccupied;
  final int people;
  final double stateSec, watchingSec;
  const ZoneTimerState(
      {required this.occupied,
      required this.seenOccupied,
      required this.people,
      required this.stateSec,
      required this.watchingSec});

  static ZoneTimerState? parse(dynamic j) {
    if (j is! Map) return null;
    double d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;
    return ZoneTimerState(
        occupied: j['occupied'] == true,
        seenOccupied: j['seen_occupied'] == true,
        people: (j['people'] as num?)?.toInt() ?? 0,
        stateSec: d(j['state_sec']),
        watchingSec: d(j['watching_sec']));
  }

  @override
  bool operator ==(Object other) =>
      other is ZoneTimerState &&
      other.occupied == occupied &&
      other.seenOccupied == seenOccupied &&
      other.people == people &&
      other.stateSec == stateSec &&
      other.watchingSec == watchingSec;

  @override
  int get hashCode =>
      Object.hash(occupied, seenOccupied, people, stateSec, watchingSec);

}

/// Worker overlay snapshot. [people] is empty when the worker looked and saw nobody.
class LiveOverlay {
  final int frameWidth, frameHeight, ageMs;
  final List<Offset> polygon;
  final List<OverlayPerson> people;
  final ZoneTimerState? zoneTimer;
  const LiveOverlay(
      this.frameWidth, this.frameHeight, this.ageMs, this.polygon, this.people,
      {this.zoneTimer});

  static LiveOverlay? parse(dynamic json) {
    if (json is! Map) return null;
    final o = json['overlay'];
    if (o is! Map) return null;
    double d(dynamic v) => (v as num?)?.toDouble() ?? 0.0;
    final poly = <Offset>[
      for (final p in (o['polygon'] as List? ?? const []))
        if (p is List && p.length == 2) Offset(d(p[0]), d(p[1]))
    ];
    final people = <OverlayPerson>[
      for (final b in (o['detections'] as List? ?? const []))
        if (b is Map)
          OverlayPerson(
              d(b['x1']),
              d(b['y1']),
              d(b['x2']),
              d(b['y2']),
              d(b['confidence']),
              (b['track_id'] as num?)?.toInt() ?? -1,
              b['in_zone'] == true,
              employeeId: b['employee_id'] as String?,
              employeeName: b['employee_name'] as String?,
              department: b['department'] as String?,
              identityConfidence:
                  (b['identity_confidence'] as num?)?.toDouble(),
              role: (b['role'] as String?) ?? 'person',
              dwellSec: (b['dwell_sec'] as num?)?.toDouble(),
              violating: b['violating'] == true)
    ];
    return LiveOverlay(
        (o['frame_width'] as num?)?.toInt() ?? 0,
        (o['frame_height'] as num?)?.toInt() ?? 0,
        (o['age_ms'] as num?)?.toInt() ?? 1 << 30,
        poly,
        people,
        zoneTimer: ZoneTimerState.parse(o['zone_timer']));
  }

  // Equality describes the drawn snapshot, so two polls of the same frame are
  // equal and the painter can skip the repaint. ageMs is excluded on purpose:
  // it is freshness metadata the widget reads for its stale chip, not drawn
  // content, and it changes on every poll by definition.
  @override
  bool operator ==(Object other) =>
      other is LiveOverlay &&
      other.frameWidth == frameWidth &&
      other.frameHeight == frameHeight &&
      listEquals(other.polygon, polygon) &&
      listEquals(other.people, people) &&
      other.zoneTimer == zoneTimer;

  @override
  int get hashCode => Object.hash(frameWidth, frameHeight,
      Object.hashAll(polygon), Object.hashAll(people), zoneTimer);
}
