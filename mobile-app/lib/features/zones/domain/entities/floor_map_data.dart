import 'package:equatable/equatable.dart';

import 'camera_calibration.dart';
import 'door.dart';
import 'zone.dart';

/// Everything the floor-map page shows for one site: its zones and doors on
/// the shared floor plan, and the calibration state of its cameras.
class FloorMapData extends Equatable {
  final String siteId;
  final List<Zone> zones;
  final List<Door> doors;
  final List<CameraCalibrationStatus> calibrations;

  const FloorMapData({
    required this.siteId,
    this.zones = const [],
    this.doors = const [],
    this.calibrations = const [],
  });

  FloorMapData copyWith({
    List<Zone>? zones,
    List<Door>? doors,
    List<CameraCalibrationStatus>? calibrations,
  }) =>
      FloorMapData(
        siteId: siteId,
        zones: zones ?? this.zones,
        doors: doors ?? this.doors,
        calibrations: calibrations ?? this.calibrations,
      );

  @override
  List<Object?> get props => [siteId, zones, doors, calibrations];
}
