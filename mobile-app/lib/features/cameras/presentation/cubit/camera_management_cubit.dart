import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:equatable/equatable.dart';
import '../../../../core/errors/error_message.dart';
import '../../../../models/models.dart';
import '../../domain/onvif_discovery.dart';
import '../../domain/repositories/camera_repository.dart';

abstract class CameraManagementState extends Equatable {
  const CameraManagementState();
  @override
  List<Object?> get props => [];
}

class CameraManagementInitial extends CameraManagementState {
  const CameraManagementInitial();
}

class CameraManagementLoading extends CameraManagementState {
  const CameraManagementLoading();
}

class CameraManagementLoaded extends CameraManagementState {
  final List<Camera> cameras;
  final List<NVR> nvrs;
  final Map<String, dynamic>? lastProbeResult;

  const CameraManagementLoaded({
    required this.cameras,
    required this.nvrs,
    this.lastProbeResult,
  });

  @override
  List<Object?> get props => [cameras, nvrs, lastProbeResult];
}

class CameraManagementError extends CameraManagementState {
  final String message;
  const CameraManagementError(this.message);
  @override
  List<Object?> get props => [message];
}

class CameraManagementCubit extends Cubit<CameraManagementState> {
  final ICameraRepository _repository;

  CameraManagementCubit({required ICameraRepository repository})
      : _repository = repository,
        super(const CameraManagementInitial());

  Future<void> load(String siteId) async {
    emit(const CameraManagementLoading());
    try {
      final cameras = await _repository.getCameras(siteId);
      final nvrs = await _repository.getNVRs(siteId);
      emit(CameraManagementLoaded(cameras: cameras, nvrs: nvrs));
    } catch (e) {
      emit(CameraManagementError(errorMessage(e)));
    }
  }

  /// Reads the streams a camera offers. Throws a message the form can show as it is.
  Future<OnvifDiscovery> discoverOnvif(String siteId, Map<String, dynamic> payload) async {
    final res = await _repository.discoverOnvif(siteId, payload);
    return OnvifDiscovery.fromJson(res);
  }

  Future<Map<String, dynamic>> testConnection(String siteId, Map<String, dynamic> payload) async {
    try {
      final res = await _repository.testCameraConnection(siteId, payload);
      if (state is CameraManagementLoaded) {
        final current = state as CameraManagementLoaded;
        emit(CameraManagementLoaded(
          cameras: current.cameras,
          nvrs: current.nvrs,
          lastProbeResult: res,
        ));
      }
      return res;
    } catch (e) {
      final errMap = {'reachable': false, 'error': errorMessage(e)};
      if (state is CameraManagementLoaded) {
        final current = state as CameraManagementLoaded;
        emit(CameraManagementLoaded(
          cameras: current.cameras,
          nvrs: current.nvrs,
          lastProbeResult: errMap,
        ));
      }
      return errMap;
    }
  }

  Future<Camera> addCamera(
    String siteId, {
    required String name,
    required String rtspUrl,
    required int fpsTarget,
    String? nvrId,
    String? onvifHost,
    List<Map<String, dynamic>>? zones,
  }) async {
    // No error state is emitted here on purpose: the add-camera form
    // catches what registration throws and shows its own message, and
    // flipping the management page to its error state would throw away
    // the loaded camera list over a form error. load() below carries
    // its own error state for the reload.
    final cam = await _repository.registerCamera(
      siteId,
      name: name,
      rtspUrl: rtspUrl,
      fpsTarget: fpsTarget,
      nvrId: nvrId,
      onvifHost: onvifHost,
      zones: zones,
    );
    await load(siteId);
    return cam;
  }
}
