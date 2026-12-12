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

/// The cameras feature's single store: the shared camera list every page
/// reads (Cameras, Camera Wall, Live Control, Timeline, deep links, the
/// command palette) plus the management operations (add, probe, ONVIF
/// discovery). It replaces the former stream cubit, which held a second
/// copy of the same list; there is now one list, loaded once per site
/// switch and refreshed in place after an add, edit or delete.
///
/// An empty site is [CameraManagementLoaded] with an empty list, not a
/// separate state: readers already branch on the list itself.
class CameraManagementCubit extends Cubit<CameraManagementState> {
  final ICameraRepository _repository;

  /// The site [_nvrs] and [_lastProbeResult] belong to. A load for a
  /// different site drops both, so one site's NVRs or probe result can
  /// never surface under another site's camera list.
  String? _siteId;
  List<NVR> _nvrs = const [];
  Map<String, dynamic>? _lastProbeResult;

  CameraManagementCubit({required ICameraRepository repository})
      : _repository = repository,
        super(const CameraManagementInitial());

  void _beginSite(String siteId) {
    if (_siteId == siteId) return;
    _siteId = siteId;
    _nvrs = const [];
    _lastProbeResult = null;
  }

  /// Full load: cameras and NVRs. Used after a registration, where both
  /// lists must be coherent. An NVR failure fails the whole load, so
  /// the pages that only need the camera list use [loadCameras] instead
  /// and never inherit that coupling.
  Future<void> load(String siteId) async {
    _beginSite(siteId);
    emit(const CameraManagementLoading());
    try {
      final cameras = await _repository.getCameras(siteId);
      _nvrs = await _repository.getNVRs(siteId);
      emit(CameraManagementLoaded(
        cameras: cameras,
        nvrs: _nvrs,
        lastProbeResult: _lastProbeResult,
      ));
    } catch (e) {
      emit(CameraManagementError(errorMessage(e)));
    }
  }

  /// Camera-list-only refresh: the site-switch load and the refresh
  /// after an edit or delete. Fetches no NVRs; the same site's NVRs and
  /// last probe result are carried over into the new loaded state.
  Future<void> loadCameras(String siteId) async {
    _beginSite(siteId);
    emit(const CameraManagementLoading());
    try {
      final cameras = await _repository.getCameras(siteId);
      emit(CameraManagementLoaded(
        cameras: cameras,
        nvrs: _nvrs,
        lastProbeResult: _lastProbeResult,
      ));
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
        _lastProbeResult = res;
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
        _lastProbeResult = errMap;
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
    // flipping the cameras page to its error state would throw away
    // the loaded camera list over a form error. load() below carries
    // its own error state for the reload, and that reload is also what
    // refreshes the shared list the wall and cameras pages read.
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
