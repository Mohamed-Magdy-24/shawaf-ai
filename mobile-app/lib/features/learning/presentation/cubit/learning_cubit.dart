import 'package:flutter_bloc/flutter_bloc.dart';

import '../../domain/entities/model_status.dart';
import '../../domain/entities/review_item.dart';
import '../../domain/repositories/learning_repository.dart';
import 'learning_state.dart';

export 'learning_state.dart';

class LearningCubit extends Cubit<LearningState> {
  final ILearningRepository _repository;
  int _noticeSerial = 0;

  LearningCubit({required ILearningRepository repository})
      : _repository = repository,
        super(const LearningInitial());

  Future<void> load() async {
    final current = state;
    emit(LearningLoading(
      queue: current is LearningLoaded ? current.queue : null,
      modelStatus: current is LearningLoaded ? current.modelStatus : null,
    ));
    try {
      final results = await Future.wait([
        _repository.getReviewQueue(),
        _repository.getModelStatus(),
      ]);
      emit(LearningLoaded(
        queue: results[0] as ReviewQueue,
        modelStatus: results[1] as ModelStatus,
      ));
    } catch (_) {
      emit(const LearningError(
          'Learning data could not be loaded. Check the connection and try again.'));
    }
  }

  /// Records one operator decision. The item leaves the tray only after the
  /// server has accepted the verdict; on failure it stays, with a notice.
  Future<void> decide(
    ReviewItem item,
    ReviewVerdict verdict, {
    String? correctedClass,
  }) async {
    final current = state;
    if (current is! LearningLoaded || current.actingOnItemId != null) return;
    emit(LearningLoaded(
      queue: current.queue,
      modelStatus: current.modelStatus,
      actingOnItemId: item.id,
      noticeSerial: _noticeSerial,
    ));
    try {
      await _repository.submitReviewDecision(
        item.id,
        verdict: verdict,
        correctedClass: correctedClass,
      );
      emit(LearningLoaded(
        queue: current.queue.without(item.id),
        modelStatus: current.modelStatus,
        notice: 'Decision recorded. The detection joins the training pool.',
        noticeSerial: ++_noticeSerial,
      ));
    } catch (_) {
      emit(LearningLoaded(
        queue: current.queue,
        modelStatus: current.modelStatus,
        notice: 'The decision could not be recorded. Try again.',
        noticeSerial: ++_noticeSerial,
      ));
    }
  }
}
