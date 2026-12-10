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
}
