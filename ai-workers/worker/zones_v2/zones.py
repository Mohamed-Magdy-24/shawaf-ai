"""Floor-map zones: polygons in floor coordinates, with schedules and
hysteresis membership tracking.

Zones live on one shared factory floor map (FEATURES_AND_ARCHITECTURE §2).
Every camera that can see a zone enforces the *same* polygon, because the
polygon is in floor metres and each camera only contributes foot points
projected through its own homography. Nothing here knows about pixels.

Membership is deliberately hard to change: a foot point must push at least
`hysteresis_m` past the boundary and stay on that side for `min_dwell_sec`
before a track is believed to have entered or left. A person pacing along a
zone edge therefore produces no events at all, instead of the flickering
alerts the old 2D image-space polygons produced.

Pure logic with an explicit clock, in the style of `worker.zone_timers`:
callers pass monotonic seconds to `update`, so tests can use a fake clock.
Schedules are the one wall-clock input and are evaluated against a
`datetime` the caller supplies.
"""
from dataclasses import dataclass, field
from datetime import datetime
from enum import Enum
from typing import Dict, FrozenSet, List, Optional, Sequence

from worker.zones_v2.geometry import Point, point_in_polygon, signed_distance_to_polygon

DEFAULT_HYSTERESIS_M = 0.3
DEFAULT_MIN_DWELL_SEC = 2.0


class ZoneType(str, Enum):
    SMOKING_ALLOWED = "smoking_allowed"
    SMOKING_FORBIDDEN = "smoking_forbidden"
    RESTRICTED_ENTRY = "restricted_entry"
    PPE_REQUIRED = "ppe_required"
    VEHICLE_ONLY = "vehicle_only"
    PEDESTRIAN_WALKWAY = "pedestrian_walkway"
    LOITERING_WATCH = "loitering_watch"


@dataclass(frozen=True)
class ScheduleWindow:
    """One recurring active window for a zone, in local wall-clock time.

    `days` holds weekday numbers (Monday=0 .. Sunday=6); None means every
    day. Times are minutes since midnight, start inclusive, end exclusive.
    If `end_min <= start_min` the window wraps past midnight, and its
    early-morning part belongs to the day the window *started*.
    """
    days: Optional[FrozenSet[int]]
    start_min: int
    end_min: int

    def is_active(self, when: datetime) -> bool:
        minute = when.hour * 60 + when.minute
        today = when.weekday()
        yesterday = (today - 1) % 7
        if self.end_min > self.start_min:
            return (self.days is None or today in self.days) \
                and self.start_min <= minute < self.end_min
        # Wrapping window: the evening part starts today, the rest tomorrow.
        if (self.days is None or today in self.days) and minute >= self.start_min:
            return True
        return (self.days is None or yesterday in self.days) and minute < self.end_min


@dataclass(frozen=True)
class ZoneSchedule:
    """When a zone's rules apply. No windows means always active."""
    windows: Sequence[ScheduleWindow] = ()

    def is_active(self, when: datetime) -> bool:
        if not self.windows:
            return True
        return any(window.is_active(when) for window in self.windows)


@dataclass(frozen=True)
class Zone:
    """A polygon on the shared floor map, in metres."""
    zone_id: str
    zone_type: ZoneType
    polygon: Sequence[Point]
    name: str = ""
    schedule: ZoneSchedule = field(default_factory=ZoneSchedule)
    hysteresis_m: float = DEFAULT_HYSTERESIS_M
    min_dwell_sec: float = DEFAULT_MIN_DWELL_SEC

    def __post_init__(self) -> None:
        if len(self.polygon) < 3:
            raise ValueError(f"zone {self.zone_id}: polygon needs at least 3 points")
        if self.hysteresis_m < 0:
            raise ValueError(f"zone {self.zone_id}: hysteresis_m must be >= 0")
        if self.min_dwell_sec < 0:
            raise ValueError(f"zone {self.zone_id}: min_dwell_sec must be >= 0")

    def contains(self, floor_point: Point) -> bool:
        """Raw geometric test, no hysteresis: is the foot point inside?"""
        return point_in_polygon(floor_point, self.polygon)

    def signed_distance(self, floor_point: Point) -> float:
        """Metres inside the boundary (positive) or outside it (negative)."""
        return signed_distance_to_polygon(floor_point, self.polygon)

    def is_active(self, when: Optional[datetime]) -> bool:
        """Schedule check. With no `when`, a scheduled zone counts as active:
        the caller that cares about schedules must supply the wall clock."""
        if when is None or not self.schedule.windows:
            return True
        return self.schedule.is_active(when)


@dataclass(frozen=True)
class ZoneEvent:
    """A confirmed membership change. `kind` is "entered" or "exited"."""
    kind: str
    zone_id: str
    track_id: int
    at: float


@dataclass
class _TrackMembership:
    confirmed_inside: bool = False
    pending_inside: Optional[bool] = None
    pending_since: Optional[float] = None


class ZoneTracker:
    """Confirmed in/out state of every track for one zone.

    A track changes state only after its foot point has been at least
    `zone.hysteresis_m` beyond the boundary, continuously, for
    `zone.min_dwell_sec`. Points inside the hysteresis band around the
    boundary reset any pending change, so boundary noise can never
    accumulate into a flickering event.
    """

    def __init__(self, zone: Zone):
        self.zone = zone
        self._tracks: Dict[int, _TrackMembership] = {}

    def update(self, track_id: int, floor_point: Point, now: float) -> Optional[ZoneEvent]:
        state = self._tracks.setdefault(track_id, _TrackMembership())
        depth = self.zone.signed_distance(floor_point)
        if depth >= self.zone.hysteresis_m:
            desired: Optional[bool] = True
        elif depth <= -self.zone.hysteresis_m:
            desired = False
        else:
            desired = None  # in the band around the boundary: hold state

        if desired is None or desired == state.confirmed_inside:
            state.pending_inside = None
            state.pending_since = None
            return None

        if state.pending_inside != desired:
            state.pending_inside = desired
            state.pending_since = now
            return None
        if state.pending_since is not None and now - state.pending_since >= self.zone.min_dwell_sec:
            state.confirmed_inside = desired
            state.pending_inside = None
            state.pending_since = None
            return ZoneEvent(
                kind="entered" if desired else "exited",
                zone_id=self.zone.zone_id,
                track_id=track_id,
                at=now,
            )
        return None

    def is_inside(self, track_id: int) -> bool:
        state = self._tracks.get(track_id)
        return bool(state and state.confirmed_inside)

    def forget(self, track_id: int) -> None:
        self._tracks.pop(track_id, None)


class ZoneEngine:
    """Evaluates one floor map (a set of zones) for all cameras at once.

    Feed it floor points (from `worker.zones_v2.geometry.bbox_floor_point`)
    with a monotonic clock; `when` is the wall clock used only for zone
    schedules. Inactive (out-of-schedule) zones are skipped and their
    per-track state is dropped, so a zone that reopens starts clean.
    """

    def __init__(self, zones: Sequence[Zone]):
        self._trackers: Dict[str, ZoneTracker] = {z.zone_id: ZoneTracker(z) for z in zones}

    def update(self, track_id: int, floor_point: Point, now: float,
               when: Optional[datetime] = None) -> List[ZoneEvent]:
        events: List[ZoneEvent] = []
        for zone_id, tracker in self._trackers.items():
            if not tracker.zone.is_active(when):
                tracker.forget(track_id)
                continue
            event = tracker.update(track_id, floor_point, now)
            if event is not None:
                events.append(event)
        return events

    def is_inside(self, track_id: int, zone_id: str) -> bool:
        tracker = self._trackers.get(zone_id)
        return bool(tracker and tracker.is_inside(track_id))

    def forget(self, track_id: int) -> None:
        for tracker in self._trackers.values():
            tracker.forget(track_id)
