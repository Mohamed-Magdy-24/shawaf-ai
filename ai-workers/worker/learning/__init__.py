"""Governed self-learning, worker side: the review-queue producer.

The producer selects the detections worth an operator's thirty seconds
(the uncertain band, plus a 1% spot-check of confident inferences —
design doc s.6) and hands them to the delivery boundary, which spools
them durably and posts them to edged's ingestion endpoint
(``POST /api/v1/edge/learning-review-items``, PR #30). Selection and delivery
are separate modules, like the counting core's logic and its poster.
"""

from worker.learning.review_poster import (
    REVIEW_PATH,
    LearningReviewPoster,
    build_payload,
    poster_from_config,
    validate_payload,
)
from worker.learning.drift import (
    DRIFT_PATH,
    CameraDriftTracker,
    DriftFlag,
    DriftMonitor,
    DriftPoster,
    monitor_from_config,
    poster_from_config as drift_poster_from_config,
)
from worker.learning.gold_gate import (
    GATE_PATH,
    SAFETY_CLASSES,
    evaluate as evaluate_gold,
    gate_classes,
    gate_verdict,
    submit_gate_evaluation,
)
from worker.learning.review_producer import (
    DEFAULT_BAND,
    DEFAULT_DEDUPE_WINDOW_SEC,
    DEFAULT_SPOT_CHECK_RATE,
    REASON_LOW_CONFIDENCE,
    REASON_SPOT_CHECK,
    LearningReviewProducer,
    ReviewItem,
    parse_class_bands,
    producer_from_config,
)

__all__ = [
    "DRIFT_PATH",
    "GATE_PATH",
    "SAFETY_CLASSES",
    "CameraDriftTracker",
    "DriftFlag",
    "DriftMonitor",
    "DriftPoster",
    "drift_poster_from_config",
    "evaluate_gold",
    "gate_classes",
    "gate_verdict",
    "monitor_from_config",
    "submit_gate_evaluation",
    "DEFAULT_BAND",
    "DEFAULT_DEDUPE_WINDOW_SEC",
    "DEFAULT_SPOT_CHECK_RATE",
    "REASON_LOW_CONFIDENCE",
    "REASON_SPOT_CHECK",
    "REVIEW_PATH",
    "LearningReviewPoster",
    "LearningReviewProducer",
    "ReviewItem",
    "build_payload",
    "parse_class_bands",
    "poster_from_config",
    "producer_from_config",
    "validate_payload",
]
