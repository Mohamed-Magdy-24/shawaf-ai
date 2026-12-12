import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/exceptions.dart';
import '../../domain/entities/sdp_negotiation.dart';
import '../../domain/repositories/video_repository.dart';
import 'video_state.dart';

export 'video_state.dart';

class VideoCubit extends Cubit<VideoState> {
  final IVideoRepository _repository;

  VideoCubit({required IVideoRepository repository})
      : _repository = repository,
        super(const VideoInitial());

  /// Negotiates one WebRTC offer for one camera and returns the answer.
  ///
  /// This replaces the former stream cubit's negotiateWebRTCSdp, which
  /// the live viewport used as a pure forward to the camera repository. The
  /// two-attempt shape is the viewport's own historical behaviour, kept:
  /// it asked that cubit first and, on any failure but a refusal,
  /// asked the repository once more directly. A ForbiddenException is
  /// never retried — it is the account's answer, not a transient fault.
  /// Every outcome is rethrown with its original type, because the
  /// viewport's session machine branches on it (a refusal is the
  /// access-denied screen; anything else is a retryable interruption).
  ///
  /// There is deliberately no failed-site guard of the overview kind:
  /// the only caller is the viewport, which asks from its own backoff
  /// timer and Reconnect button, never from a build. A guard here would
  /// swallow the retries that machine schedules and strand the stream,
  /// so retry policy stays with the viewport, where it already lives.
  ///
  /// The state mirrors the most recent negotiation; with several
  /// viewports on screen the last one to settle wins it. Callers act on
  /// the returned future, exactly as they did with the former cubit's
  /// forward — the state is observability, not a second control path.
  Future<SdpNegotiation> negotiateSdp(
    String siteId,
    String cameraId,
    String offerSdp, {
    String streamProfile = 'main',
  }) async {
    final current = state;
    emit(VideoLoading(negotiation: current is VideoLoaded ? current.negotiation : null));
    try {
      final negotiation = await _negotiate(siteId, cameraId, offerSdp, streamProfile: streamProfile);
      emit(VideoLoaded(negotiation));
      return negotiation;
    } catch (e) {
      emit(VideoError(e.toString().replaceAll('Exception: ', '')));
      rethrow;
    }
  }

  Future<SdpNegotiation> _negotiate(
    String siteId,
    String cameraId,
    String offerSdp, {
    required String streamProfile,
  }) async {
    try {
      return await _repository.negotiateSdp(siteId, cameraId, offerSdp, streamProfile: streamProfile);
    } on ForbiddenException {
      rethrow;
    } catch (_) {
      return _repository.negotiateSdp(siteId, cameraId, offerSdp, streamProfile: streamProfile);
    }
  }
}
