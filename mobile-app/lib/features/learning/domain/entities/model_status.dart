import 'package:equatable/equatable.dart';

/// Gold-set gate numbers for one class. Promotion requires the candidate to
/// beat the production model on BOTH precision and recall for every safety
/// class; the per-class pass flag is the server's verdict on exactly that.
class ClassGateMetric extends Equatable {
  final String className;

  /// Safety classes are the ones the promotion gate is strict about.
  final bool safety;
  final double? precision;
  final double? recall;
  final bool? passed;

  const ClassGateMetric({
    required this.className,
    this.safety = false,
    this.precision,
    this.recall,
    this.passed,
  });

  factory ClassGateMetric.fromJson(Map<String, dynamic> j) => ClassGateMetric(
        className: j['class'] as String? ?? '',
        safety: j['safety'] == true,
        precision: (j['precision'] as num?)?.toDouble(),
        recall: (j['recall'] as num?)?.toDouble(),
        passed: j['passed'] as bool?,
      );

  @override
  List<Object?> get props => [className, safety, precision, recall, passed];
}

/// The candidate model's evaluation against the frozen gold set.
class GoldGate extends Equatable {
  final bool? passed;
  final String? evaluatedAt;
  final List<ClassGateMetric> classes;

  const GoldGate({this.passed, this.evaluatedAt, this.classes = const []});

  factory GoldGate.fromJson(Map<String, dynamic> j) {
    final raw = j['classes'];
    return GoldGate(
      passed: j['passed'] as bool?,
      evaluatedAt: j['evaluated_at'] as String?,
      classes: raw is List
          ? raw
              .whereType<Map>()
              .map((m) => ClassGateMetric.fromJson(m.cast<String, dynamic>()))
              .toList(growable: false)
          : const [],
    );
  }

  @override
  List<Object?> get props => [passed, evaluatedAt, classes];
}

/// A camera whose confidence distribution shifted (new lighting, moved camera,
/// new SKU). It is flagged for recalibration before its inferences poison the
/// feedback pool.
class DriftFlag extends Equatable {
  final String? cameraId;
  final String? cameraName;
  final String? reason;
  final String? detectedAt;

  const DriftFlag({this.cameraId, this.cameraName, this.reason, this.detectedAt});

  factory DriftFlag.fromJson(Map<String, dynamic> j) => DriftFlag(
        cameraId: j['camera_id']?.toString(),
        cameraName: j['camera_name'] as String?,
        reason: j['reason'] as String?,
        detectedAt: j['detected_at'] as String?,
      );

  @override
  List<Object?> get props => [cameraId, cameraName, reason, detectedAt];
}

/// Where the governed self-learning loop stands: the production model, the
/// candidate being evaluated, the gold-set gate, the last retrain, the
/// rollback watch and the drift flags. Read-only by design — promotion and
/// rollback are automatic and gated, never operator-clicked.
class ModelStatus extends Equatable {
  final String? productionVersion;
  final String? productionDeployedAt;

  /// Candidate lifecycle as reported by the server: training, evaluating,
  /// gate_passed, gate_failed, promoted or rejected. Null when no candidate
  /// exists yet.
  final String? candidateVersion;
  final String? candidateStatus;
  final String? candidateTrainedAt;

  final GoldGate goldGate;
  final String? lastRetrainAt;

  /// none, monitoring (first 24 h after a promotion) or rolled_back.
  final String? rollbackState;
  final String? rollbackDetail;

  /// The feedback pool the next retrain learns from.
  final int? confirmedFeedback;
  final int? rejectedFeedback;

  final List<DriftFlag> driftFlags;

  const ModelStatus({
    this.productionVersion,
    this.productionDeployedAt,
    this.candidateVersion,
    this.candidateStatus,
    this.candidateTrainedAt,
    this.goldGate = const GoldGate(),
    this.lastRetrainAt,
    this.rollbackState,
    this.rollbackDetail,
    this.confirmedFeedback,
    this.rejectedFeedback,
    this.driftFlags = const [],
  });

  factory ModelStatus.fromJson(Map<String, dynamic> j) {
    final production =
        j['production'] is Map ? (j['production'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final candidate =
        j['candidate'] is Map ? (j['candidate'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final gate =
        j['gold_gate'] is Map ? (j['gold_gate'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final rollback =
        j['rollback'] is Map ? (j['rollback'] as Map).cast<String, dynamic>() : const <String, dynamic>{};
    final pool = j['feedback_pool'] is Map
        ? (j['feedback_pool'] as Map).cast<String, dynamic>()
        : const <String, dynamic>{};
    final drift = j['drift_flags'];
    return ModelStatus(
      productionVersion: production['version'] as String?,
      productionDeployedAt: production['deployed_at'] as String?,
      candidateVersion: candidate['version'] as String?,
      candidateStatus: candidate['status'] as String?,
      candidateTrainedAt: candidate['trained_at'] as String?,
      goldGate: GoldGate.fromJson(gate),
      lastRetrainAt: j['last_retrain_at'] as String?,
      rollbackState: rollback['state'] as String?,
      rollbackDetail: rollback['detail'] as String?,
      confirmedFeedback: (pool['confirmed'] as num?)?.toInt(),
      rejectedFeedback: (pool['rejected'] as num?)?.toInt(),
      driftFlags: drift is List
          ? drift
              .whereType<Map>()
              .map((m) => DriftFlag.fromJson(m.cast<String, dynamic>()))
              .toList(growable: false)
          : const [],
    );
  }

  @override
  List<Object?> get props => [
        productionVersion,
        productionDeployedAt,
        candidateVersion,
        candidateStatus,
        candidateTrainedAt,
        goldGate,
        lastRetrainAt,
        rollbackState,
        rollbackDetail,
        confirmedFeedback,
        rejectedFeedback,
        driftFlags,
      ];
}
