import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/error_message.dart';

import '../../domain/entities/camera_calibration.dart';
import '../../domain/repositories/zones_repository.dart';
import 'camera_calibration_state.dart';

export 'camera_calibration_state.dart';

/// One camera's calibration flow: load its correspondences, then save the
/// edited set and show the homography + reprojection numbers the server
/// computed from them.
class CameraCalibrationCubit extends Cubit<CameraCalibrationState> {
  final IZonesRepository _repository;
  String? _siteId;
  String? _cameraId;

  CameraCalibrationCubit({required IZonesRepository repository})
      : _repository = repository,
        super(const CameraCalibrationInitial());

  CameraCalibration? get _current {
    final s = state;
    if (s is CameraCalibrationLoaded) return s.calibration;
    if (s is CameraCalibrationLoading) return s.calibration;
    return null;
  }

  Future<void> load(String siteId, String cameraId) async {
    _siteId = siteId;
    _cameraId = cameraId;
    emit(CameraCalibrationLoading(calibration: _current));
    try {
      final calibration = await _repository.getCalibration(siteId, cameraId);
      emit(CameraCalibrationLoaded(calibration));
    } catch (_) {
      emit(const CameraCalibrationError(
          'تعذّرت تحميل معايرة هذه الكاميرا من الخادم. قد تكون خدمة المناطق v2 غير مفعّلة على الخادم بعد — تحقّق من الاتصال وحاول مرة أخرى.'));
    }
  }

  /// Saves the correspondences. Returns null on success (the state then
  /// holds the server's calibration, homography included), or the message
  /// to show the operator.
  Future<String?> save(List<CalibrationPoint> points) async {
    final siteId = _siteId;
    final cameraId = _cameraId;
    if (siteId == null || cameraId == null) {
      return 'لم تُحمّل معايرة أي كاميرا بعد.';
    }
    try {
      final saved =
          await _repository.saveCalibration(siteId, cameraId, points);
      emit(CameraCalibrationLoaded(saved));
      return null;
    } catch (e) {
      return errorMessage(e);
    }
  }
}
