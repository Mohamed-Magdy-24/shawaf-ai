import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shawaf_ai_mobile/features/learning/domain/entities/model_status.dart';
import 'package:shawaf_ai_mobile/features/learning/domain/entities/review_item.dart';
import 'package:shawaf_ai_mobile/features/learning/domain/repositories/learning_repository.dart';
import 'package:shawaf_ai_mobile/features/learning/presentation/cubit/learning_cubit.dart';

class _FakeLearningRepository implements ILearningRepository {
  bool deny = false;
  bool denyDecisions = false;
  final List<String> decisions = [];

  @override
  Future<ReviewQueue> getReviewQueue() async {
    if (deny) throw Exception('503');
    return ReviewQueue.fromJson(const {
      'pending_count': 2,
      'items': [
        {
          'id': 'q1',
          'detected_at': '2026-12-07T08:15:00Z',
          'camera_id': 'cam-1',
          'camera_name': 'Packing line 2',
          'predicted_class': 'carton_damaged',
          'confidence': 0.41,
          'reason': 'low_confidence',
          'has_snapshot': true,
          'candidate_classes': ['carton_damaged', 'carton_intact', 'bag'],
        },
        {
          'id': 'q2',
          'detected_at': '2026-12-07T08:20:00Z',
          'camera_id': 'cam-2',
          'camera_name': 'Fryer exit',
          'predicted_class': 'raw_cake',
          'confidence': 0.97,
          'reason': 'spot_check',
          'has_snapshot': false,
          'candidate_classes': ['raw_cake', 'raw_cake_defect'],
        },
      ],
    });
  }

  @override
  Future<ModelStatus> getModelStatus() async {
    if (deny) throw Exception('503');
    return ModelStatus.fromJson(const {
      'production': {'version': 'v11', 'deployed_at': '2026-12-01T06:00:00Z'},
      'candidate': {
        'version': 'v12',
        'status': 'gate_failed',
        'trained_at': '2026-12-06T22:00:00Z',
      },
      'gold_gate': {
        'passed': false,
        'evaluated_at': '2026-12-06T23:00:00Z',
        'classes': [
          {
            'class': 'person_no_mask',
            'safety': true,
            'precision': 0.93,
            'recall': 0.87,
            'passed': false,
          },
        ],
      },
      'last_retrain_at': '2026-12-06T22:00:00Z',
      'rollback': {'state': 'none'},
      'feedback_pool': {'confirmed': 132, 'rejected': 41},
      'drift_flags': [],
    });
  }

  @override
  Future<void> submitReviewDecision(
    String itemId, {
    required ReviewVerdict verdict,
    String? correctedClass,
  }) async {
    if (denyDecisions) throw Exception('500');
    decisions.add('$itemId:${verdict.name}:${correctedClass ?? ''}');
  }

  @override
  Future<Uint8List> getReviewSnapshot(String itemId) async =>
      Uint8List.fromList(const [1, 2, 3]);
}

void main() {
  group('LearningCubit', () {
    test('load emits LearningLoaded with the queue and the model status',
        () async {
      final cubit = LearningCubit(repository: _FakeLearningRepository());
      addTearDown(cubit.close);
      expect(cubit.state, isA<LearningInitial>());
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<LearningLoaded>());
      final loaded = state as LearningLoaded;
      expect(loaded.queue.pendingCount, 2);
      expect(loaded.queue.items, hasLength(2));
      expect(loaded.queue.items.first.predictedClass, 'carton_damaged');
      expect(loaded.queue.items.first.reason, ReviewReason.lowConfidence);
      expect(loaded.queue.items.last.reason, ReviewReason.spotCheck);
      expect(loaded.modelStatus.productionVersion, 'v11');
      expect(loaded.modelStatus.candidateStatus, 'gate_failed');
      expect(loaded.modelStatus.goldGate.passed, isFalse);
      expect(loaded.modelStatus.goldGate.classes.single.className,
          'person_no_mask');
      expect(loaded.modelStatus.goldGate.classes.single.safety, isTrue);
      expect(loaded.modelStatus.confirmedFeedback, 132);
    });

    test('load failure emits LearningError, not an empty queue', () async {
      final cubit = LearningCubit(
          repository: _FakeLearningRepository()..deny = true);
      addTearDown(cubit.close);
      await cubit.load();
      final state = cubit.state;
      expect(state, isA<LearningError>());
      expect((state as LearningError).message,
          contains('Learning data could not be loaded'));
    });

    test('refresh keeps the loaded data visible while loading', () async {
      final cubit = LearningCubit(repository: _FakeLearningRepository());
      addTearDown(cubit.close);
      await cubit.load();
      final pending = cubit.load();
      final loading = cubit.state;
      expect(loading, isA<LearningLoading>());
      expect((loading as LearningLoading).queue?.pendingCount, 2);
      await pending;
      expect(cubit.state, isA<LearningLoaded>());
    });

    test('a recorded decision removes the item and decrements the count',
        () async {
      final repo = _FakeLearningRepository();
      final cubit = LearningCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load();
      final loaded = cubit.state as LearningLoaded;
      await cubit.decide(loaded.queue.items.first, ReviewVerdict.correct);
      final after = cubit.state as LearningLoaded;
      expect(repo.decisions, ['q1:correct:']);
      expect(after.queue.pendingCount, 1);
      expect(after.queue.items.map((i) => i.id), ['q2']);
      expect(after.notice, contains('Decision recorded'));
    });

    test('a correction carries the class the operator picked', () async {
      final repo = _FakeLearningRepository();
      final cubit = LearningCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load();
      final loaded = cubit.state as LearningLoaded;
      await cubit.decide(loaded.queue.items.first, ReviewVerdict.corrected,
          correctedClass: 'carton_intact');
      expect(repo.decisions, ['q1:corrected:carton_intact']);
    });

    test('a failed decision keeps the item in the tray', () async {
      final repo = _FakeLearningRepository()..denyDecisions = true;
      final cubit = LearningCubit(repository: repo);
      addTearDown(cubit.close);
      await cubit.load();
      final loaded = cubit.state as LearningLoaded;
      await cubit.decide(loaded.queue.items.first, ReviewVerdict.wrong);
      final after = cubit.state as LearningLoaded;
      expect(after.queue.pendingCount, 2);
      expect(after.queue.items.map((i) => i.id), contains('q1'));
      expect(after.notice, contains('could not be recorded'));
    });
  });
}
