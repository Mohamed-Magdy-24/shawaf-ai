import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../core/ui/app_toast.dart';
import '../../../../core/ui/segmented.dart';
import '../../../../core/ui/soft_card.dart';
import '../cubit/learning_cubit.dart';
import 'model_status_view.dart';
import 'review_queue_view.dart';

/// The operator face of the governed self-learning loop: the review tray for
/// uncertain detections, and the read-only status of the model pipeline.
/// Nothing here deploys anything; decisions here become training evidence.
class LearningPage extends StatefulWidget {
  const LearningPage({super.key});

  @override
  State<LearningPage> createState() => _LearningPageState();
}

class _LearningPageState extends State<LearningPage> {
  int _tab = 0;

  /// The pending-count badge, styled like the shell's nav badges: the inverse
  /// ink pill, never a colour.
  Widget _countBadge(int count) => Container(
        key: const Key('learning-queue-badge'),
        padding: AppSpacing.badgePadding,
        decoration: BoxDecoration(
          color: AppColors.ink,
          borderRadius: AppRadius.pillAll,
        ),
        child: Text(
          count > 99 ? '99+' : '$count',
          style: TextStyle(
            fontSize: 11,
            fontWeight: FontWeight.w700,
            color: AppColors.onInk,
            fontFamily: AppTypography.fontFamily,
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    return BlocListener<LearningCubit, LearningState>(
      listenWhen: (a, b) =>
          b is LearningLoaded &&
          b.notice != null &&
          (a is! LearningLoaded || a.noticeSerial != b.noticeSerial),
      listener: (context, state) {
        if (state is LearningLoaded && state.notice != null) {
          AppToast.show(context, state.notice!,
              icon: state.notice!.startsWith('Decision recorded')
                  ? Icons.check_circle_outline
                  : Icons.error_outline);
        }
      },
      child: Builder(builder: (context) {
        final state = context.watch<LearningCubit>().state;
        if (state is LearningInitial) {
          context.read<LearningCubit>().load();
        }
        final loading = state is LearningInitial || state is LearningLoading;
        LearningLoaded? loaded;
        if (state is LearningLoaded) loaded = state;
        if (state is LearningLoading && state.queue != null) {
          loaded = LearningLoaded(
              queue: state.queue!, modelStatus: state.modelStatus!);
        }
        final error = state is LearningError ? state.message : null;
        return ListView(
          padding: const EdgeInsets.fromLTRB(24, 8, 24, 40),
          children: [
            Row(children: [
              Expanded(
                  child: Text('Model learning',
                      style:
                          AppTypography.displayLarge.copyWith(fontSize: 34))),
              if (loaded != null && loaded.queue.pendingCount > 0) ...[
                _countBadge(loaded.queue.pendingCount),
                AppSpacing.hGap8,
              ],
              IconButton(
                key: const Key('learning-refresh'),
                tooltip: 'Refresh',
                onPressed: loading
                    ? null
                    : () => context.read<LearningCubit>().load(),
                icon: const Icon(Icons.refresh),
              ),
            ]),
            const SizedBox(height: 6),
            Text(
              'Detections the model was unsure about, plus a random sample of the ones it was sure about, wait here for a quick decision. Every decision becomes training evidence: confirmations are verified positives, rejections are hard negatives.',
              style: AppTypography.bodyMedium
                  .copyWith(color: AppColors.textSecondary),
            ),
            AppSpacing.vGap16,
            Align(
              alignment: Alignment.centerLeft,
              child: Segmented<int>(
                options: const [0, 1],
                selected: _tab,
                label: (i) => i == 0 ? 'Review queue' : 'Model status',
                icon: (i) => i == 0
                    ? Icons.rate_review_outlined
                    : Icons.fact_check_outlined,
                onChanged: (i) => setState(() => _tab = i),
              ),
            ),
            AppSpacing.vGap16,
            if (error != null)
              SoftCard(
                padding: const EdgeInsets.all(AppSpacing.xl),
                child: Text(error,
                    key: const Key('learning-error'),
                    style: AppTypography.bodyMedium
                        .copyWith(color: AppColors.textSecondary)),
              )
            else if (loaded == null)
              const LinearProgressIndicator()
            else if (_tab == 0)
              ReviewQueueView(
                queue: loaded.queue,
                actingOnItemId: loaded.actingOnItemId,
                onDecision: (item, verdict, {correctedClass}) => context
                    .read<LearningCubit>()
                    .decide(item, verdict, correctedClass: correctedClass),
              )
            else
              ModelStatusView(status: loaded.modelStatus),
            if (loading && loaded != null)
              const Padding(
                padding: EdgeInsets.all(12),
                child: LinearProgressIndicator(),
              ),
          ],
        );
      }),
    );
  }
}
