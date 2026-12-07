import 'package:equatable/equatable.dart';

import 'floor_point.dart';

/// Engine defaults, mirrored from `ai-workers/worker/zones_v2/zones.py`
/// (`DEFAULT_HYSTERESIS_M` / `DEFAULT_MIN_DWELL_SEC`). New zones start from
/// these; the operator can change them per zone.
const double kDefaultZoneHysteresisM = 0.3;
const double kDefaultZoneMinDwellSec = 2.0;

/// The zone kinds the v2 engine enforces (`zones.py` `ZoneType`).
/// The wire value is the engine's own string.
enum ZoneType {
  smokingAllowed('smoking_allowed'),
  smokingForbidden('smoking_forbidden'),
  restrictedEntry('restricted_entry'),
  ppeRequired('ppe_required'),
  vehicleOnly('vehicle_only'),
  pedestrianWalkway('pedestrian_walkway'),
  loiteringWatch('loitering_watch');

  final String wire;

  const ZoneType(this.wire);

  static ZoneType fromWire(String? value) => ZoneType.values.firstWhere(
        (t) => t.wire == value,
        orElse: () => ZoneType.smokingForbidden,
      );
}

/// One recurring active window for a zone, in local wall-clock time.
/// Mirrors `zones.py` `ScheduleWindow`: [days] holds weekday numbers
/// (Monday = 0 .. Sunday = 6) and null means every day; [startMin] and
/// [endMin] are minutes since midnight, start inclusive, end exclusive.
/// When `endMin <= startMin` the window wraps past midnight and its
/// early-morning part belongs to the day the window started.
class ScheduleWindow extends Equatable {
  final Set<int>? days;
  final int startMin;
  final int endMin;

  const ScheduleWindow({this.days, required this.startMin, required this.endMin});

  bool get wrapsMidnight => endMin <= startMin;

  factory ScheduleWindow.fromJson(Map<String, dynamic> j) => ScheduleWindow(
        days: j['days'] == null
            ? null
            : {for (final d in (j['days'] as List)) (d as num).toInt()},
        startMin: (j['start_min'] as num).toInt(),
        endMin: (j['end_min'] as num).toInt(),
      );

  Map<String, dynamic> toJson() => {
        'days': days == null ? null : (days!.toList()..sort()),
        'start_min': startMin,
        'end_min': endMin,
      };

  ScheduleWindow copyWith({
    Set<int>? days,
    bool everyDay = false,
    int? startMin,
    int? endMin,
  }) =>
      ScheduleWindow(
        days: everyDay ? null : (days ?? this.days),
        startMin: startMin ?? this.startMin,
        endMin: endMin ?? this.endMin,
      );

  @override
  List<Object?> get props => [days, startMin, endMin];
}

/// When a zone's rules apply. No windows means always active
/// (`zones.py` `ZoneSchedule`).
class ZoneSchedule extends Equatable {
  final List<ScheduleWindow> windows;

  const ZoneSchedule([this.windows = const []]);

  bool get alwaysActive => windows.isEmpty;

  factory ZoneSchedule.fromJson(dynamic j) {
    if (j is! Map) return const ZoneSchedule();
    final w = j['windows'];
    if (w is! List) return const ZoneSchedule();
    return ZoneSchedule([
      for (final e in w)
        ScheduleWindow.fromJson((e as Map).cast<String, dynamic>())
    ]);
  }

  Map<String, dynamic> toJson() =>
      {'windows': [for (final w in windows) w.toJson()]};

  @override
  List<Object?> get props => [windows];
}

/// A polygon on the shared floor map, in metres (`zones.py` `Zone`).
/// One zone, drawn once on the floor plan, is enforced identically by every
/// camera whose homography covers that floor area.
class Zone extends Equatable {
  final String id;
  final String name;
  final ZoneType type;
  final List<FloorPoint> polygon;
  final ZoneSchedule schedule;
  final double hysteresisM;
  final double minDwellSec;

  const Zone({
    required this.id,
    required this.name,
    required this.type,
    required this.polygon,
    this.schedule = const ZoneSchedule(),
    this.hysteresisM = kDefaultZoneHysteresisM,
    this.minDwellSec = kDefaultZoneMinDwellSec,
  });

  /// The engine refuses a zone with fewer than 3 polygon points, or a
  /// negative hysteresis / dwell, so the editor enforces the same rules.
  bool get isValid =>
      polygon.length >= 3 && hysteresisM >= 0 && minDwellSec >= 0;

  factory Zone.fromJson(Map<String, dynamic> j) => Zone(
        id: '${j['id'] ?? j['zone_id'] ?? ''}',
        name: j['name'] as String? ?? '',
        type: ZoneType.fromWire((j['type'] ?? j['zone_type']) as String?),
        polygon: [
          for (final p in ((j['polygon'] as List?) ?? const []))
            FloorPoint.fromJson(p)
        ],
        schedule: ZoneSchedule.fromJson(j['schedule']),
        hysteresisM:
            (j['hysteresis_m'] as num?)?.toDouble() ?? kDefaultZoneHysteresisM,
        minDwellSec:
            (j['min_dwell_sec'] as num?)?.toDouble() ?? kDefaultZoneMinDwellSec,
      );

  Map<String, dynamic> toJson() => {
        if (id.isNotEmpty) 'id': id,
        'name': name,
        'type': type.wire,
        'polygon': [for (final p in polygon) p.toJson()],
        'schedule': schedule.toJson(),
        'hysteresis_m': hysteresisM,
        'min_dwell_sec': minDwellSec,
      };

  Zone copyWith({
    String? id,
    String? name,
    ZoneType? type,
    List<FloorPoint>? polygon,
    ZoneSchedule? schedule,
    double? hysteresisM,
    double? minDwellSec,
  }) =>
      Zone(
        id: id ?? this.id,
        name: name ?? this.name,
        type: type ?? this.type,
        polygon: polygon ?? this.polygon,
        schedule: schedule ?? this.schedule,
        hysteresisM: hysteresisM ?? this.hysteresisM,
        minDwellSec: minDwellSec ?? this.minDwellSec,
      );

  @override
  List<Object?> get props =>
      [id, name, type, polygon, schedule, hysteresisM, minDwellSec];
}
