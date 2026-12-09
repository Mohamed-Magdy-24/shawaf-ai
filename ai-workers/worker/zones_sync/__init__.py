"""Floor-plan sync for Zone Engine v2 live adoption.

- `plan` — the site's zones/doors/calibrations parsed from edged's
  Zone Engine v2 payloads into an immutable `FloorPlan`.
- `client` — the `FloorPlanStore` the pipelines read, and the
  `ZonesSyncCache` that keeps it current (content-hash gated,
  fail-stale, atomic swaps).

The runtime evaluation itself lives in `worker.floor_zones`
(a pipeline collaborator, beside `worker.zone_presence`).
"""
from worker.zones_sync.client import FloorPlanStore, ZonesSyncCache, zones_cache_from_config
from worker.zones_sync.plan import (
    CalibrationSpec,
    DoorSpec,
    FloorPlan,
    PlanRefused,
    build_plan,
    parse_calibration_document,
    parse_doors_document,
    parse_zones_document,
    plan_version,
)

__all__ = [
    "CalibrationSpec",
    "DoorSpec",
    "FloorPlan",
    "FloorPlanStore",
    "PlanRefused",
    "ZonesSyncCache",
    "build_plan",
    "parse_calibration_document",
    "parse_doors_document",
    "parse_zones_document",
    "plan_version",
    "zones_cache_from_config",
]
