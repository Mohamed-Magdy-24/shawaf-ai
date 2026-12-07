import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/review_item.dart';
import '../widgets/review_item_card.dart';

/// The review tray: low-confidence detections and spot-check samples waiting
/// for one quick operator decision each.
class ReviewQueueView extends StatelessWidget {
  final ReviewQueue queue;
  final String? actingOnItemId;
  final void Function(ReviewItem item, ReviewVerdict verdict,
      {String? correctedClass}) onDecision;

  const ReviewQueueView({
    super.key,
    required this.queue,
    this.actingOnItemId,
    required this.onDecision,
  });

  @override
  Widget build(BuildContext context) {
    if (queue.items.isEmpty) {
      return SoftCard(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Row(children: [
          Icon(Icons.check_circle_outline, color: AppColors.textMuted),
          AppSpacing.hGap12,
          Expanded(
            child: Text(
              queue.pendingCount > 0
                  ? 'This page of the queue is clear. ${queue.pendingCount} detections are still waiting.'
                  : 'The queue is clear. New low-confidence detections and spot checks will appear here.',
              style: AppTypography.bodyMedium,
            ),
          ),
        ]),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final item in queue.items) ...[
          ReviewItemCard(
            item: item,
            acting: actingOnItemId == item.id,
            busy: actingOnItemId != null,
            onDecision: (verdict, {correctedClass}) => onDecision(
              item,
              verdict,
              correctedClass: correctedClass,
            ),
          ),
          AppSpacing.vGap16,
        ],
      ],
    );
  }
}
