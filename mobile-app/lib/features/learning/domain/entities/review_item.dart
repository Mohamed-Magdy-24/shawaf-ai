import 'package:equatable/equatable.dart';

/// Why a detection is waiting in the self-learning review queue.
enum ReviewReason {
  /// The model's confidence fell in the uncertain band, so the inference was
  /// clipped and queued instead of being trusted either way.
  lowConfidence,

  /// A high-confidence inference sampled by the random success spot-check
  /// (1% of confident inferences are reviewed so correct behaviour is
  /// reinforced, not only failures corrected).
  spotCheck,
}

/// The operator's verdict on one queued detection. The first two values match
/// the verdict vocabulary the server already uses for violation feedback.
enum ReviewVerdict {
  /// The prediction was right; the detection becomes a verified positive.
  correct,

  /// The prediction was wrong; the detection becomes a hard negative.
  wrong,

  /// Something is really there, but the predicted class was wrong.
  corrected,
}

/// One detection waiting for an operator decision in the review queue.
class ReviewItem extends Equatable {
  final String id;
  final String? detectedAt;
  final String? cameraId;
  final String? cameraName;
  final String predictedClass;
  final double? confidence;
  final ReviewReason reason;
  final bool hasSnapshot;

  /// The model's class list, offered when the operator corrects the class.
  final List<String> candidateClasses;

  const ReviewItem({
    required this.id,
    this.detectedAt,
    this.cameraId,
    this.cameraName,
    required this.predictedClass,
    this.confidence,
    this.reason = ReviewReason.lowConfidence,
    this.hasSnapshot = false,
    this.candidateClasses = const [],
  });

  factory ReviewItem.fromJson(Map<String, dynamic> j) => ReviewItem(
        id: j['id']?.toString() ?? '',
        detectedAt: j['detected_at'] as String?,
        cameraId: j['camera_id']?.toString(),
        cameraName: j['camera_name'] as String?,
        predictedClass: j['predicted_class'] as String? ?? '',
        confidence: (j['confidence'] as num?)?.toDouble(),
        reason: j['reason'] == 'spot_check'
            ? ReviewReason.spotCheck
            : ReviewReason.lowConfidence,
        hasSnapshot: j['has_snapshot'] == true,
        candidateClasses: j['candidate_classes'] is List
            ? (j['candidate_classes'] as List)
                .map((e) => e.toString())
                .toList(growable: false)
            : const [],
      );

  @override
  List<Object?> get props => [
        id,
        detectedAt,
        cameraId,
        cameraName,
        predictedClass,
        confidence,
        reason,
        hasSnapshot,
        candidateClasses,
      ];
}

/// The review queue as the server returns it: the items plus the authoritative
/// pending count (the queue is paged, so the count can exceed the item list).
class ReviewQueue extends Equatable {
  final List<ReviewItem> items;
  final int pendingCount;

  const ReviewQueue({this.items = const [], this.pendingCount = 0});

  factory ReviewQueue.fromJson(Map<String, dynamic> j) {
    final raw = j['items'];
    final items = raw is List
        ? raw
            .whereType<Map>()
            .map((m) => ReviewItem.fromJson(m.cast<String, dynamic>()))
            .toList(growable: false)
        : const <ReviewItem>[];
    return ReviewQueue(
      items: items,
      pendingCount: (j['pending_count'] as num?)?.toInt() ?? items.length,
    );
  }

  /// This queue after one item has been decided and leaves the tray.
  ReviewQueue without(String itemId) => ReviewQueue(
        items: items.where((i) => i.id != itemId).toList(growable: false),
        pendingCount: pendingCount > 0 ? pendingCount - 1 : 0,
      );

  @override
  List<Object?> get props => [items, pendingCount];
}
