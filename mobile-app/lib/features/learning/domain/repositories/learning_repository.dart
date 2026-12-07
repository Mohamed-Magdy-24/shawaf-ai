import 'dart:typed_data';

import '../entities/model_status.dart';
import '../entities/review_item.dart';

abstract class ILearningRepository {
  /// Detections waiting for an operator decision: the uncertain band plus the
  /// random spot-check sample of confident inferences.
  Future<ReviewQueue> getReviewQueue();

  /// Records the operator's verdict on one queued detection. A correction
  /// carries the class the operator picked instead.
  Future<void> submitReviewDecision(
    String itemId, {
    required ReviewVerdict verdict,
    String? correctedClass,
  });

  /// Production and candidate model state, the gold-set gate outcome, the
  /// rollback watch and the drift flags.
  Future<ModelStatus> getModelStatus();

  /// The evidence frame for one queued detection.
  Future<Uint8List> getReviewSnapshot(String itemId);
}
