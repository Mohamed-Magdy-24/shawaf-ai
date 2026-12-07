"""Production counting core: counting lines + reconciliation (design doc s.4).

Pure logic, no I/O: counting lines consume tracked points per frame, the
reconciler consumes count snapshots. Wiring to cameras, storage and the
dashboard belongs to the pipeline layer.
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

__all__ = [
    "BAGS_PER_CARTON",
    "COUNTED_CLASSES",
    "FORWARD",
    "REVERSE",
    "CrossingEvent",
    "IntegrityAlert",
    "LineCounter",
    "ProductionSnapshot",
    "Reconciler",
    "ReconciliationResult",
    "Tolerance",
    "normalise_sku",
]
