import 'package:equatable/equatable.dart';

import '../../domain/entities/model_status.dart';
import '../../domain/entities/review_item.dart';

abstract class LearningState extends Equatable {
  const LearningState();

  @override
  List<Object?> get props => [];
}

class LearningInitial extends LearningState {
  const LearningInitial();
}

class LearningLoading extends LearningState {
  /// The last loaded data, kept so a refresh does not blank what the page
  /// already showed.
  final ReviewQueue? queue;
  final ModelStatus? modelStatus;

  const LearningLoading({this.queue, this.modelStatus});

  @override
  List<Object?> get props => [queue, modelStatus];
}

class LearningLoaded extends LearningState {
  final ReviewQueue queue;
  final ModelStatus modelStatus;

  /// The queue item a decision is currently being recorded for, if any.
  final String? actingOnItemId;

  /// A one-shot message about the last decision, shown as a toast. The serial
  /// changes on every notice so repeated identical messages still surface.
  final String? notice;
  final int noticeSerial;

  const LearningLoaded({
    required this.queue,
    required this.modelStatus,
    this.actingOnItemId,
    this.notice,
    this.noticeSerial = 0,
  });

  @override
  List<Object?> get props =>
      [queue, modelStatus, actingOnItemId, notice, noticeSerial];
}

class LearningError extends LearningState {
  final String message;

  const LearningError(this.message);

  @override
  List<Object?> get props => [message];
}
