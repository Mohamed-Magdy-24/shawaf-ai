import 'package:equatable/equatable.dart';

import 'floor_point.dart';

/// One calibration correspondence: a pixel in the camera image and the floor
/// position (metres) that pixel shows. The engine needs at least 4 of these
/// per camera (`geometry.py` `estimate_homography`).
class CalibrationPoint extends Equatable {
  final double imageX;
  final double imageY;
  final FloorPoint floor;

  const CalibrationPoint({
    required this.imageX,
    required this.imageY,
    required this.floor,
  });

  factory CalibrationPoint.fromJson(Map<String, dynamic> j) {
    final image = FloorPoint.fromJson(j['image']);
    return CalibrationPoint(
      imageX: image.x,
      imageY: image.y,
      floor: FloorPoint.fromJson(j['floor']),
    );
  }

  Map<String, dynamic> toJson() => {
        'image': [imageX, imageY],
        'floor': floor.toJson(),
      };

  @override
  List<Object?> get props => [imageX, imageY, floor];
}

/// How well a computed homography reproduces the floor positions the
/// operator entered: the server projects every entered image point back
/// through the homography and reports the error in metres.
class ReprojectionStats extends Equatable {
  final double rmsM;
  final double maxM;
  final int points;

  const ReprojectionStats({
    required this.rmsM,
    required this.maxM,
    required this.points,
  });

  factory ReprojectionStats.fromJson(Map<String, dynamic> j) =>
      ReprojectionStats(
        rmsM: (j['rms_m'] as num).toDouble(),
        maxM: (j['max_m'] as num).toDouble(),
        points: (j['points'] as num).toInt(),
      );

  @override
  List<Object?> get props => [rmsM, maxM, points];
}

/// One camera's floor calibration: its correspondences and, once the server
/// has computed it, the homography (3x3, image pixels -> floor metres) with
/// its reprojection sanity numbers. [frameEndpoint], when the server
/// provides one, serves a still frame of the camera for point picking.
class CameraCalibration extends Equatable {
  final String cameraId;
  final String cameraName;
  final List<CalibrationPoint> points;
  final List<List<double>>? homography;
  final ReprojectionStats? reprojection;
  final String? frameEndpoint;

  const CameraCalibration({
    required this.cameraId,
    required this.cameraName,
    this.points = const [],
    this.homography,
    this.reprojection,
    this.frameEndpoint,
  });

  bool get isCalibrated => homography != null;

  factory CameraCalibration.fromJson(Map<String, dynamic> j) =>
      CameraCalibration(
        cameraId: '${j['camera_id'] ?? ''}',
        cameraName: j['camera_name'] as String? ?? '',
        points: [
          for (final p in ((j['correspondences'] as List?) ?? const []))
            CalibrationPoint.fromJson((p as Map).cast<String, dynamic>())
        ],
        homography: j['homography'] == null
            ? null
            : [
                for (final row in (j['homography'] as List))
                  [
                    for (final v in (row as List)) (v as num).toDouble()
                  ]
              ],
        reprojection: j['reprojection'] == null
            ? null
            : ReprojectionStats.fromJson(
                (j['reprojection'] as Map).cast<String, dynamic>()),
        frameEndpoint: j['frame_endpoint'] as String?,
      );

  @override
  List<Object?> get props =>
      [cameraId, cameraName, points, homography, reprojection, frameEndpoint];
}

/// The per-camera calibration summary shown on the floor-map page.
class CameraCalibrationStatus extends Equatable {
  final String cameraId;
  final String cameraName;
  final int pointCount;
  final bool hasHomography;
  final ReprojectionStats? reprojection;

  const CameraCalibrationStatus({
    required this.cameraId,
    required this.cameraName,
    this.pointCount = 0,
    this.hasHomography = false,
    this.reprojection,
  });

  factory CameraCalibrationStatus.fromJson(Map<String, dynamic> j) =>
      CameraCalibrationStatus(
        cameraId: '${j['camera_id'] ?? ''}',
        cameraName: j['camera_name'] as String? ?? '',
        pointCount: (j['points'] as num?)?.toInt() ?? 0,
        hasHomography: j['has_homography'] as bool? ?? false,
        reprojection: j['reprojection'] == null
            ? null
            : ReprojectionStats.fromJson(
                (j['reprojection'] as Map).cast<String, dynamic>()),
      );

  @override
  List<Object?> get props =>
      [cameraId, cameraName, pointCount, hasHomography, reprojection];
}
