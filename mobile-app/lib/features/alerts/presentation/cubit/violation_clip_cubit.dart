import 'dart:typed_data';
import 'package:flutter_bloc/flutter_bloc.dart';
import '../../../../core/errors/error_message.dart';
import '../../domain/repositories/alert_repository.dart';
import 'violation_clip_state.dart';

export 'violation_clip_state.dart';

/// Playback source for one violation's clip: a ticketed stream when the
/// server issues one, the authenticated byte download otherwise.
class ViolationClipCubit extends Cubit<ViolationClipState> {
  final IAlertRepository _repository;
  final String eventId;

  /// The ticket behind the current stream already died once and was
  /// replaced; a second failure goes to the byte download instead of
  /// minting forever.
  bool _reminted = false;
  bool _recovering = false;

  ViolationClipCubit({required IAlertRepository repository, required this.eventId})
      : _repository = repository,
        super(const ViolationClipLoading());

  Future<void> load() async {
    _reminted = false;
    emit(const ViolationClipLoading());
    String? url;
    try {
      url = await _repository.getViolationClipStreamUrl(eventId);
    } catch (_) {
      url = null;
    }
    if (isClosed) return;
    if (url != null) {
      emit(ViolationClipStreaming(url));
    } else {
      await _loadBytes();
    }
  }

  /// The player reports the ticketed URL failed — the ticket expired
  /// (120 s window) or the connection dropped. Re-mint once and resume
  /// streaming; after that, fall back to the byte download.
  Future<void> onStreamFailed() async {
    if (_recovering || isClosed || state is! ViolationClipStreaming) return;
    _recovering = true;
    try {
      if (!_reminted) {
        _reminted = true;
        String? url;
        try {
          url = await _repository.getViolationClipStreamUrl(eventId);
        } catch (_) {
          url = null;
        }
        if (isClosed) return;
        if (url != null) {
          emit(ViolationClipStreaming(url));
          return;
        }
      }
      await _loadBytes();
    } finally {
      _recovering = false;
    }
  }

  Future<void> _loadBytes() async {
    try {
      final data = await _repository.getViolationClip(eventId);
      if (isClosed) return;
      if (data == null) {
        emit(const ViolationClipUnavailable());
      } else {
        emit(ViolationClipBytes(Uint8List.fromList(data)));
      }
    } catch (e) {
      if (isClosed) return;
      emit(ViolationClipError(errorMessage(e)));
    }
  }
}
