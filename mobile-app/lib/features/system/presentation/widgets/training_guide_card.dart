import 'package:material_ui/material_ui.dart';
import '../../../../core/ui/soft_card.dart';

/// One part of the guide: a title and numbered steps.
class GuidePart {
  final String title;
  final List<String> steps;
  const GuidePart(this.title, this.steps);
}

/// How to retrain the detector with the factory's own cases. The same text, in more detail, is in docs/operations/FEEDBACK_LOOP.md.
const trainingGuideParts = <GuidePart>[
  GuidePart('1. Collect answers', [
    'Operators open each alarm and press Correct alarm or Wrong alarm. A dismissed alarm counts as wrong.',
    'Only alarms raised after version 0.9.0 can be used: they keep an unmarked frame.',
  ]),
  GuidePart('2. Download the cases', [
    'On the training computer run: python -m shawaf_train.feedback --config configs/factory_v1.yaml --base-url <server> --site <site id>',
    'Every case waits for a person to check its boxes (CVAT or Label Studio). Nothing is labelled automatically. Then run: python -m shawaf_train.feedback --config configs/factory_v1.yaml --approve <frame ids>',
  ]),
  GuidePart('3. Train and compare', [
    'Run: python -m shawaf_train.retrain --config configs/factory_v1.yaml --base-url <server> --site <site id>',
    'It prepares the data, trains and scores a candidate. It does not change the live model. Read the report, then add --promote yourself: it swaps only if the candidate is better on the fixed test set and passes the recall and false-alarm check on the site holdout. Do not schedule it.',
  ]),
  GuidePart('4. Restart the worker', [
    'After a swap, restart the worker so it loads the new model.',
    'The report says what changed per class. Check the alarm accuracy card in Analytics over the following days.',
  ]),
  GuidePart('5. Go back if needed', [
    'Run: python -m shawaf_train.registry rollback --config configs/factory_v1.yaml. Running it again undoes the rollback.',
  ]),
  GuidePart('6. Teach something new', [
    'For cartons, hair nets or anything with no public data: cut frames with shawaf_train.footage, label them, add the class name to the config, then run step 3.',
  ]),
];

/// Settings card with the retraining guide, split into numbered parts.
class TrainingGuideCard extends StatelessWidget {
  const TrainingGuideCard({super.key});

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    return SoftCard(
      key: const ValueKey('training-guide-card'),
      padding: const EdgeInsets.fromLTRB(22, 20, 22, 18),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('How to retrain the model', style: text.titleMedium),
        const SizedBox(height: 4),
        Text('A better score on the fixed test set is not a promise of fewer false alarms in the factory. Nothing here reaches 100 percent.', style: text.bodySmall),
        const SizedBox(height: 8),
        for (final part in trainingGuideParts)
          Padding(
            key: ValueKey('guide-${part.title}'),
            padding: const EdgeInsets.only(top: 14),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(part.title, style: text.titleSmall),
              const SizedBox(height: 6),
              for (final s in part.steps)
                Padding(padding: const EdgeInsets.only(bottom: 6), child: SelectableText(s, style: text.bodyMedium)),
            ]),
          ),
      ]),
    );
  }
}
