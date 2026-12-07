"""Zone Engine v2: spatial rules on the factory floor, not the screen.

- `geometry` — per-camera homography calibration (image pixels -> floor
  metres), foot-point extraction, polygon tests on the floor plane.
- `zones` — floor-map zone polygons with types, schedules, and hysteresis +
  dwell membership tracking that cannot flicker at a boundary.
- `doors` — doors as dual-tripwire directed crossing machines: an approach
  is not an entry.

This package is additive: the legacy image-space rules in `worker.rules`
and the timers in `worker.zone_timers` are untouched.
"""
from worker.zones_v2.doors import Door, DoorEvent, LineSegment
from worker.zones_v2.geometry import (
    bbox_floor_point,
    estimate_homography,
    foot_point,
    invert_homography,
    point_in_polygon,
    project_point,
    project_points,
    signed_distance_to_polygon,
)
from worker.zones_v2.zones import (
    ScheduleWindow,
    Zone,
    ZoneEngine,
    ZoneEvent,
    ZoneSchedule,
    ZoneTracker,
    ZoneType,
)

__all__ = [
    "Door",
    "DoorEvent",
    "LineSegment",
    "ScheduleWindow",
    "Zone",
    "ZoneEngine",
    "ZoneEvent",
    "ZoneSchedule",
    "ZoneTracker",
    "ZoneType",
    "bbox_floor_point",
    "estimate_homography",
    "foot_point",
    "invert_homography",
    "point_in_polygon",
    "project_point",
    "project_points",
    "signed_distance_to_polygon",
]
