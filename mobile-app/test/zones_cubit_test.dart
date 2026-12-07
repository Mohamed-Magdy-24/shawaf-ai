import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/camera_calibration.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/door.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/floor_point.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/entities/zone.dart';
import 'package:shawaf_ai_mobile/features/zones/domain/repositories/zones_repository.dart';
import 'package:shawaf_ai_mobile/features/zones/presentation/cubit/camera_calibration_cubit.dart';
import 'package:shawaf_ai_mobile/features/zones/presentation/cubit/zones_cubit.dart';

class _FakeZonesRepository implements IZonesRepository {
  bool deny = false;
  final List<Zone> zones = [
    Zone.fromJson(const {
      'zone_id': 'z1',
      'name': 'Smoking corner',
      'zone_type': 'smoking_allowed',
      'polygon': [
        [0, 0],
        [4, 0],
        [4, 3],
        [0, 3]
      ],
      'schedule': {
        'windows': [
          {'days': null, 'start_min': 480, 'end_min': 1020}
        ]
      },
      'hysteresis_m': 0.3,
      'min_dwell_sec': 2.0,
    }),
  ];
  final List<Door> doors = [
    Door.fromJson(const {
      'door_id': 'd1',
      'name': 'Main gate',
      'outer_line': {
        'a': [0, 0],
        'b': [2, 0]
      },
      'inner_line': {
        'a': [0, 0.8],
        'b': [2, 0.8]
      },
      'inside_point': [1, 2.0],
      'loiter_sec': 10.0,
      'tailgate_window_sec': 1.5,
      'badge_controlled': true,
    }),
  ];

  void _guard() {
    if (deny) throw Exception('404');
  }

  @override
  Future<List<Zone>> getZones(String siteId) async {
    _guard();
    return zones;
  }

  @override
  Future<Zone> createZone(String siteId, Zone zone) async {
    _guard();
    final saved = zone.copyWith(id: 'z-new');
    zones.add(saved);
    return saved;
  }

  @override
  Future<Zone> updateZone(String siteId, Zone zone) async {
    _guard();
    return zone;
  }

  @override
  Future<void> deleteZone(String siteId, String zoneId) async {
    _guard();
    zones.removeWhere((z) => z.id == zoneId);
  }

  @override
  Future<List<Door>> getDoors(String siteId) async {
    _guard();
    return doors;
  }

  @override
  Future<Door> createDoor(String siteId, Door door) async {
    _guard();
    final saved = door.copyWith(id: 'd-new');
    doors.add(saved);
    return saved;
  }

  @override
  Future<Door> updateDoor(String siteId, Door door) async {
    _guard();
    return door;
  }

  @override
  Future<void> deleteDoor(String siteId, String doorId) async {
    _guard();
    doors.removeWhere((d) => d.id == doorId);
  }

  @override
  Future<List<CameraCalibrationStatus>> getCalibrationStatuses(
      String siteId) async {
    _guard();
    return [
      CameraCalibrationStatus.fromJson(const {
        'camera_id': 'cam1',
        'camera_name': 'Line 3',
        'points': 6,
        'has_homography': true,
        'reprojection': {'rms_m': 0.04, 'max_m': 0.09, 'points': 6},
      }),
    ];
  }

  @override
  Future<CameraCalibration> getCalibration(
      String siteId, String cameraId) async {
    _guard();
    return CameraCalibration.fromJson(const {
      'camera_id': 'cam1',
      'camera_name': 'Line 3',
      'correspondences': [
        {
          'image': [320, 240],
          'floor': [1.5, 2.0]
        }
      ],
      'homography': null,
      'reprojection': null,
      'frame_endpoint': null,
    });
  }

  @override
  Future<CameraCalibration> saveCalibration(String siteId, String cameraId,
      List<CalibrationPoint> points) async {
    _guard();
    return CameraCalibration(
      cameraId: cameraId,
      cameraName: 'Line 3',
      points: points,
      homography: const [
        [1, 0, 0],
        [0, 1, 0],
        [0, 0, 1]
      ],
      reprojection:
          ReprojectionStats(rmsM: 0.03, maxM: 0.07, points: points.length),
    );
  }
}

void main() {
  group('ZonesCubit', () {
    test('load emits ZonesLoaded with zones, doors and calibrations',
        () async {
      final cubit = ZonesCubit(repository: _FakeZonesRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<ZonesInitial>());
      await cubit.load('S1');
      final state = cubit.state;
      expect(state, isA<ZonesLoaded>());
      final data = (state as ZonesLoaded).data;
      expect(data.siteId, 'S1');
      expect(data.zones.single.type, ZoneType.smokingAllowed);
      expect(data.zones.single.polygon.length, 4);
      expect(data.zones.single.schedule.windows.single.startMin, 480);
      expect(data.doors.single.badgeControlled, isTrue);
      expect(data.doors.single.outerLine.a.x, 0);
      expect(data.calibrations.single.hasHomography, isTrue);
      expect(data.calibrations.single.reprojection?.rmsM, 0.04);
    });

    test('load failure emits ZonesError, not empty data', () async {
      final cubit =
          ZonesCubit(repository: _FakeZonesRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('S1');
      final state = cubit.state;
      expect(state, isA<ZonesError>());
      expect((state as ZonesError).message, contains('تعذّر تحميل'));
    });

    test('refresh keeps the loaded floor map visible while loading',
        () async {
      final cubit = ZonesCubit(repository: _FakeZonesRepository());
      addTearDown(cubit.close);
      await cubit.load('S1');
      final pending = cubit.load('S1');
      final loading = cubit.state;
      expect(loading, isA<ZonesLoading>());
      expect((loading as ZonesLoading).data?.zones.single.id, 'z1');
      await pending;
      expect(cubit.state, isA<ZonesLoaded>());
    });

    test('saveZone create appends the saved zone; deleteZone removes it',
        () async {
      final repo = _FakeZonesRepository();
      final cubit = ZonesCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load('S1');
      const draft = Zone(
        id: '',
        name: 'No smoking hall',
        type: ZoneType.smokingForbidden,
        polygon: [
          FloorPoint(0, 0),
          FloorPoint(3, 0),
          FloorPoint(3, 3),
        ],
      );
      final message = await cubit.saveZone(draft, isNew: true);
      expect(message, isNull);
      var data = (cubit.state as ZonesLoaded).data;
      expect(data.zones.length, 2);
      expect(data.zones.last.id, 'z-new');
      final deleteMessage = await cubit.deleteZone('z-new');
      expect(deleteMessage, isNull);
      data = (cubit.state as ZonesLoaded).data;
      expect(data.zones.length, 1);
    });
  });

  group('CameraCalibrationCubit', () {
    test('save returns the server calibration with reprojection numbers',
        () async {
      final cubit =
          CameraCalibrationCubit(repository: _FakeZonesRepository());
      addTearDown(cubit.close);
      await cubit.load('S1', 'cam1');
      expect(cubit.state, isA<CameraCalibrationLoaded>());
      final points = [
        for (var i = 0; i < 4; i++)
          CalibrationPoint(
              imageX: i * 10.0,
              imageY: i * 20.0,
              floor: FloorPoint(i.toDouble(), i.toDouble()))
      ];
      final message = await cubit.save(points);
      expect(message, isNull);
      final loaded = cubit.state as CameraCalibrationLoaded;
      expect(loaded.calibration.isCalibrated, isTrue);
      expect(loaded.calibration.reprojection?.rmsM, 0.03);
      expect(loaded.calibration.reprojection?.points, 4);
    });

    test('load failure emits CameraCalibrationError', () async {
      final cubit = CameraCalibrationCubit(
          repository: _FakeZonesRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load('S1', 'cam1');
      expect(cubit.state, isA<CameraCalibrationError>());
    });
  });
}
