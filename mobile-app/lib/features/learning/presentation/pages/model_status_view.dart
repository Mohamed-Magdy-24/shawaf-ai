import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/soft_card.dart';
import '../../domain/entities/model_status.dart';

/// Read-only status of the governed learning loop: production model,
/// candidate, gold-set gate, retrain and rollback watch, drift flags.
/// Promotion and rollback are automatic and gated — there is deliberately no
/// deploy or rollback button here.
class ModelStatusView extends StatelessWidget {
  final ModelStatus status;

  const ModelStatusView({super.key, required this.status});

  String? _time(String? iso) {
    if (iso == null) return null;
    final parsed = DateTime.tryParse(iso);
    if (parsed == null) return null;
    return DateFormat('MMM d, HH:mm').format(parsed.toLocal());
  }

  Widget _pill(IconData icon, String label, {bool active = false}) =>
      Container(
        padding: AppSpacing.badgePadding,
        decoration: BoxDecoration(
          color: active ? AppColors.pillActiveBg : AppColors.pillInactiveBg,
          borderRadius: AppRadius.pillAll,
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon,
              size: 13,
              color: active ? AppColors.pillActiveFg : AppColors.pillInactiveFg),
          AppSpacing.hGap4,
          Text(label,
              style: AppTypography.labelSmall.copyWith(
                  color: active
                      ? AppColors.pillActiveFg
                      : AppColors.pillInactiveFg)),
        ]),
      );

  Widget _card(String title, IconData icon, List<Widget> children) => SoftCard(
        padding: const EdgeInsets.all(AppSpacing.xl),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(icon, size: 20, color: AppColors.ink),
            AppSpacing.hGap8,
            Text(title, style: AppTypography.titleLarge),
          ]),
          AppSpacing.vGap12,
          ...children,
        ]),
      );

  (IconData, String) get _candidateStatus {
    switch (status.candidateStatus) {
      case 'training':
        return (Icons.hourglass_top_outlined, 'Training');
      case 'evaluating':
        return (Icons.fact_check_outlined, 'Evaluating on the gold set');
      case 'gate_passed':
        return (Icons.check_circle_outline, 'Passed the gold gate');
      case 'gate_failed':
        return (Icons.cancel_outlined, 'Failed the gold gate');
      case 'promoted':
        return (Icons.verified_outlined, 'Promoted to production');
      case 'rejected':
        return (Icons.block_outlined, 'Rejected');
      default:
        return (Icons.help_outline, status.candidateStatus ?? 'Unknown');
    }
  }

  (IconData, String) get _rollbackStatus {
    switch (status.rollbackState) {
      case 'monitoring':
        return (
          Icons.visibility_outlined,
          'Monitoring the first 24 hours after promotion'
        );
      case 'rolled_back':
        return (Icons.undo_outlined, 'Rolled back automatically');
      default:
        return (Icons.shield_outlined, 'No rollback');
    }
  }

  Widget _gateRow(ClassGateMetric metric) {
    final pct = (double? v) => v == null ? '—' : '${(v * 100).round()}%';
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
      child: Row(children: [
        Icon(
          metric.passed == true
              ? Icons.check_circle_outline
              : metric.passed == false
                  ? Icons.cancel_outlined
                  : Icons.help_outline,
          size: 18,
          color: AppColors.ink,
        ),
        AppSpacing.hGap8,
        Expanded(
          child: Text(metric.className.replaceAll('_', ' '),
              style: AppTypography.bodyLarge),
        ),
        if (metric.safety) ...[
          _pill(Icons.health_and_safety_outlined, 'Safety class'),
          AppSpacing.hGap8,
        ],
        Text('P ${pct(metric.precision)} · R ${pct(metric.recall)}',
            style: AppTypography.tabularMonoSmall),
        AppSpacing.hGap8,
        Text(
          metric.passed == true
              ? 'Pass'
              : metric.passed == false
                  ? 'Fail'
                  : 'Not evaluated',
          style: AppTypography.labelSmall,
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final gate = status.goldGate;
    final candidate = _candidateStatus;
    final rollback = _rollbackStatus;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _card('Production model', Icons.verified_outlined, [
          Row(children: [
            Text(status.productionVersion ?? 'No model reported',
                style: AppTypography.displayLarge.copyWith(fontSize: 28)),
            AppSpacing.hGap12,
            _pill(Icons.check_circle_outline, 'In production', active: true),
          ]),
          if (_time(status.productionDeployedAt) != null) ...[
            AppSpacing.vGap8,
            Text('Deployed ${_time(status.productionDeployedAt)}',
                style: AppTypography.bodyMedium),
          ],
        ]),
        AppSpacing.vGap16,
        _card('Candidate model', Icons.science_outlined, [
          if (status.candidateVersion == null)
            Text(
                'No candidate yet. The next scheduled retrain produces one, and it is evaluated before anything changes in production.',
                style: AppTypography.bodyMedium)
          else ...[
            Row(children: [
              Text(status.candidateVersion!,
                  style: AppTypography.titleLarge),
              AppSpacing.hGap12,
              _pill(candidate.$1, candidate.$2),
            ]),
            if (_time(status.candidateTrainedAt) != null) ...[
              AppSpacing.vGap8,
              Text('Trained ${_time(status.candidateTrainedAt)}',
                  style: AppTypography.bodyMedium),
            ],
          ],
        ]),
        AppSpacing.vGap16,
        _card('Gold-set gate', Icons.fact_check_outlined, [
          Row(children: [
            Icon(
              gate.passed == true
                  ? Icons.check_circle_outline
                  : gate.passed == false
                      ? Icons.cancel_outlined
                      : Icons.hourglass_top_outlined,
              size: 18,
              color: AppColors.ink,
            ),
            AppSpacing.hGap8,
            Text(
              gate.passed == true
                  ? 'Gate passed'
                  : gate.passed == false
                      ? 'Gate failed'
                      : 'Not evaluated yet',
              style: AppTypography.titleMedium,
            ),
            if (_time(gate.evaluatedAt) != null) ...[
              AppSpacing.hGap12,
              Text('Evaluated ${_time(gate.evaluatedAt)}',
                  style: AppTypography.bodySmall),
            ],
          ]),
          if (gate.classes.isNotEmpty) ...[
            AppSpacing.vGap8,
            for (final metric in gate.classes) _gateRow(metric),
          ],
          AppSpacing.vGap8,
          Text(
            'Promotion is automatic and gated: a candidate replaces the production model only when it beats it on both precision and recall for every safety class on the frozen gold set. There is no manual deploy.',
            style: AppTypography.bodySmall,
          ),
        ]),
        AppSpacing.vGap16,
        _card('Retraining and rollback', Icons.autorenew_outlined, [
          Text(
            status.lastRetrainAt == null
                ? 'No retrain recorded yet.'
                : 'Last retrain ${_time(status.lastRetrainAt)}',
            style: AppTypography.bodyMedium,
          ),
          AppSpacing.vGap8,
          Text(
            'Feedback pool: ${status.confirmedFeedback ?? '—'} confirmed · ${status.rejectedFeedback ?? '—'} rejected',
            style: AppTypography.bodyMedium,
          ),
          AppSpacing.vGap12,
          Row(children: [
            _pill(rollback.$1, rollback.$2),
          ]),
          if (status.rollbackDetail != null) ...[
            AppSpacing.vGap8,
            Text(status.rollbackDetail!, style: AppTypography.bodySmall),
          ],
        ]),
        AppSpacing.vGap16,
        _card('Drift watch', Icons.insights_outlined, [
          if (status.driftFlags.isEmpty)
            Text(
                'No camera drift flagged. Confidence distributions match their baselines.',
                style: AppTypography.bodyMedium)
          else
            for (final flag in status.driftFlags)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: AppSpacing.xs),
                child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(Icons.videocam_outlined,
                          size: 18, color: AppColors.ink),
                      AppSpacing.hGap8,
                      Expanded(
                        child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(flag.cameraName ?? flag.cameraId ?? 'Camera',
                                  style: AppTypography.bodyLarge),
                              if (flag.reason != null)
                                Text(flag.reason!,
                                    style: AppTypography.bodySmall),
                            ]),
                      ),
                      _pill(Icons.insights_outlined, 'Drift suspected'),
                    ]),
              ),
        ]),
      ],
    );
  }
}
