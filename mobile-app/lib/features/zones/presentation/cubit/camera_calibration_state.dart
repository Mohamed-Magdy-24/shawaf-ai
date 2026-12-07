import 'package:equatable/equatable.dart';

import '../../domain/entities/camera_calibration.dart';

abstract class CameraCalibrationState extends Equatable {
  const CameraCalibrationState();

  @override
  List<Object?> get props => [];
}

class CameraCalibrationInitial extends CameraCalibrationState {
  const CameraCalibrationInitial();
}

class CameraCalibrationLoading extends CameraCalibrationState {
  /// The calibration already on screen, kept while a reload runs.
  final CameraCalibration? calibration;

  const CameraCalibrationLoading({this.calibration});

  @override
  List<Object?> get props => [calibration];
}

class CameraCalibrationLoaded extends CameraCalibrationState {
  final CameraCalibration calibration;

  const CameraCalibrationLoaded(this.calibration);

  @override
  List<Object?> get props => [calibration];
}

class CameraCalibrationError extends CameraCalibrationState {
  final String message;

  const CameraCalibrationError(this.message);

  @override
  List<Object?> get props => [message];
}
