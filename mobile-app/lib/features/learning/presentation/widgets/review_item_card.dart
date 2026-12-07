import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_dialog.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/review_item.dart';
import 'learning_snapshot.dart';

/// One queued detection with its evidence and the three operator decisions:
/// confirm (it was correct), reject (it was wrong) or correct the class.
class ReviewItemCard extends StatelessWidget {
  final ReviewItem item;

  /// A decision for this item is being recorded right now.
  final bool acting;

  /// Another item's decision is in flight, so this card's actions wait.
  final bool busy;
  final void Function(ReviewVerdict verdict, {String? correctedClass})
      onDecision;

  const ReviewItemCard({
    super.key,
    required this.item,
    this.acting = false,
    this.busy = false,
    required this.onDecision,
  });

  String get _classLabel => item.predictedClass.replaceAll('_', ' ');

  String? get _timeLabel {
    final at = item.detectedAt;
    if (at == null) return null;
    final parsed = DateTime.tryParse(at);
    if (parsed == null) return null;
    return DateFormat('MMM d, HH:mm').format(parsed.toLocal());
  }

  Widget _chip(IconData icon, String label) => Container(
        padding: AppSpacing.badgePadding,
        decoration: BoxDecoration(
          color: AppColors.pillInactiveBg,
          borderRadius: AppRadius.pillAll,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 13, color: AppColors.pillInactiveFg),
          AppSpacing.hGap4,
          Text(label,
              style: AppTypography.labelSmall
                  .copyWith(color: AppColors.pillInactiveFg)),
        ]),
      );

  Future<void> _correctClass(BuildContext context) async {
    final picked = await showAppDialog<String>(
      context: context,
      builder: (ctx) => _CorrectClassDialog(
        predictedClass: item.predictedClass,
        candidateClasses: item.candidateClasses,
      ),
    );
    if (picked != null) {
      onDecision(ReviewVerdict.corrected, correctedClass: picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final disabled = acting || busy;
    return SoftCard(
      padding: const EdgeInsets.all(AppSpacing.xl),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        if (item.hasSnapshot) ...[
          LearningSnapshot(itemId: item.id),
          AppSpacing.vGap16,
        ],
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Text(_classLabel, style: AppTypography.titleMedium),
          ),
          if (item.confidence != null)
            _chip(Icons.percent_outlined,
                '${(item.confidence! * 100).round()}% confidence'),
        ]),
        AppSpacing.vGap8,
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          if (item.reason == ReviewReason.spotCheck)
            _chip(Icons.fact_check_outlined, 'Spot check')
          else
            _chip(Icons.help_outline, 'Low confidence'),
          if (item.cameraName != null)
            _chip(Icons.videocam_outlined, item.cameraName!),
          if (_timeLabel != null) _chip(Icons.schedule_outlined, _timeLabel!),
        ]),
        AppSpacing.vGap16,
        Wrap(spacing: AppSpacing.sm, runSpacing: AppSpacing.sm, children: [
          FilledButton.icon(
            key: Key('review-confirm-${item.id}'),
            onPressed: disabled
                ? null
                : () => onDecision(ReviewVerdict.correct),
            icon: const Icon(Icons.check, size: 18),
            label: const Text('Confirm'),
          ),
          OutlinedButton.icon(
            key: Key('review-reject-${item.id}'),
            onPressed:
                disabled ? null : () => onDecision(ReviewVerdict.wrong),
            icon: const Icon(Icons.close, size: 18),
            label: const Text('Reject'),
          ),
          OutlinedButton.icon(
            key: Key('review-correct-${item.id}'),
            onPressed: disabled || item.candidateClasses.isEmpty
                ? null
                : () => _correctClass(context),
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Correct class'),
          ),
        ]),
        if (acting) ...[
          AppSpacing.vGap12,
          const LinearProgressIndicator(),
        ],
      ]),
    );
  }
}

/// Class picker for a correction: the model's own class list, minus the class
/// it already predicted.
class _CorrectClassDialog extends StatefulWidget {
  final String predictedClass;
  final List<String> candidateClasses;

  const _CorrectClassDialog({
    required this.predictedClass,
    required this.candidateClasses,
  });

  @override
  State<_CorrectClassDialog> createState() => _CorrectClassDialogState();
}

class _CorrectClassDialogState extends State<_CorrectClassDialog> {
  String? _selected;

  @override
  Widget build(BuildContext context) {
    final options = widget.candidateClasses
        .where((c) => c != widget.predictedClass)
        .toList(growable: false);
    return AlertDialog(
      title: const Text('Correct the class'),
      content: SizedBox(
        width: 360,
        child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                  'The model predicted "${widget.predictedClass.replaceAll('_', ' ')}". Pick what is really in the frame.',
                  style: AppTypography.bodyMedium),
              AppSpacing.vGap12,
              for (final option in options)
                InkWell(
                  onTap: () => setState(() => _selected = option),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                        horizontal: AppSpacing.sm, vertical: AppSpacing.md),
                    child: Row(children: [
                      Icon(
                        _selected == option
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                        size: 20,
                        color: AppColors.ink,
                      ),
                      AppSpacing.hGap12,
                      Expanded(
                        child: Text(option.replaceAll('_', ' '),
                            style: AppTypography.bodyLarge),
                      ),
                    ]),
                  ),
                ),
            ]),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _selected == null
              ? null
              : () => Navigator.pop(context, _selected),
          child: const Text('Save correction'),
        ),
      ],
    );
  }
}
