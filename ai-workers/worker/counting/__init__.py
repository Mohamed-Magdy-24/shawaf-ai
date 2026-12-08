"""Production counting core: counting lines + reconciliation (design doc s.4).

Counting lines consume tracked points per frame, the reconciler consumes
count snapshots, and the snapshot poster delivers closed windows to edged.
The pipeline layer (worker/counting/production.py) feeds the counters from
the live detector output and closes the windows.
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
from worker.counting.production import (
    ROLES,
    CameraProductionCounter,
    ProductionLineSpec,
    ProductionWindows,
    parse_production_lines,
    parse_window_sec,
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
    "ROLES",
    "CameraProductionCounter",
    "ProductionLineSpec",
    "ProductionWindows",
    "parse_production_lines",
    "parse_window_sec",
]
