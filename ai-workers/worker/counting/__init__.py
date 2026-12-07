"""Production counting core: counting lines + reconciliation (design doc s.4).

Counting lines consume tracked points per frame, the reconciler consumes
count snapshots, and the snapshot poster delivers closed windows to edged.
Wiring to cameras and the live pipeline belongs to the pipeline layer.
"""

from worker.counting.line_counter import (
    COUNTED_CLASSES,
    FORWARD,
    REVERSE,
    CrossingEvent,
    LineCounter,
)
from worker.counting.reconcile import (
    BAGS_PER_CARTON,
    IntegrityAlert,
    ProductionSnapshot,
    Reconciler,
    ReconciliationResult,
    Tolerance,
    normalise_sku,
)
from worker.counting.snapshot_poster import (
    SNAPSHOT_PATH,
    ProductionSnapshotPoster,
    build_payload,
    poster_from_config,
    validate_payload,
)

__all__ = [
    "BAGS_PER_CARTON",
    "COUNTED_CLASSES",
    "FORWARD",
    "REVERSE",
    "SNAPSHOT_PATH",
    "CrossingEvent",
    "IntegrityAlert",
    "LineCounter",
    "ProductionSnapshot",
    "ProductionSnapshotPoster",
    "Reconciler",
    "ReconciliationResult",
    "Tolerance",
    "build_payload",
    "normalise_sku",
    "poster_from_config",
    "validate_payload",
]
