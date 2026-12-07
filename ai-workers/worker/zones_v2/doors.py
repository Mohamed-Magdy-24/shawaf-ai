"""Doors as directed crossing machines, not points on a screen.

Marking a door with screen points flags everyone who walks near it. A door
in Zone Engine v2 is two parallel tripwires on the floor plane
(FEATURES_AND_ARCHITECTURE §3): an OUTER line on the approach side and an
INNER line inside, typically 0.6-1.0 m apart. A tracked person's foot point
is classified against both lines:

    outside  ->  between the lines  ->  inside

- outside -> between -> inside, in that order, is an ENTRY.
- inside -> between -> outside is an EXIT.
- outside -> between -> outside is an APPROACH: the person came to the door
  and turned back. It is logged, and it is never a violation.
- Staying between the lines longer than `loiter_sec` is LOITERING, reported
  once per stay, at a lower severity than an entry.

Tailgating is handled per track, not per blob: two tracks crossing in
sequence are two entries. When a second entry follows another within
`tailgate_window_sec` it is flagged `tailgate`; on a badge-controlled door
it is also flagged `tailgate_alert` (two entries, presumably one badge).

Pure logic with an explicit monotonic clock, like `worker.zone_timers`.
The caller supplies floor points (metres), e.g. from
`worker.zones_v2.geometry.bbox_floor_point`.
"""
from dataclasses import dataclass
from typing import Dict, List, Optional

from worker.zones_v2.geometry import Point

DEFAULT_LOITER_SEC = 10.0
DEFAULT_TAILGATE_WINDOW_SEC = 1.5

_OUTSIDE = "outside"
_BETWEEN = "between"
_INSIDE = "inside"


@dataclass(frozen=True)
class LineSegment:
    """A tripwire on the floor plane, from point `a` to point `b` (metres)."""
    a: Point
    b: Point


@dataclass(frozen=True)
class DoorEvent:
    """`kind` is "approach", "entry", "exit" or "loitering".

    `tailgate` marks an entry that followed another track's entry within
    the door's tailgate window; `tailgate_alert` is the same on a
    badge-controlled door, where it means more entries than badges.
    """
    kind: str
    door_id: str
    track_id: int
    at: float
    tailgate: bool = False
    tailgate_alert: bool = False


def _line_signed_distance(line: LineSegment, point: Point) -> float:
    """Signed distance from the point to the line through the segment.

    The sign says which side of the line the point is on; the door fixes
    the orientation so that the inside of the building is positive.
    """
    ax, ay = line.a
    bx, by = line.b
    px, py = point
    dx, dy = bx - ax, by - ay
    length = (dx * dx + dy * dy) ** 0.5
    if length == 0.0:
        raise ValueError("tripwire line segment has zero length")
    return ((px - ax) * dy - (py - ay) * dx) / length


@dataclass
class _TrackDoorState:
    region: str
    came_from: Optional[str] = None  # region a BETWEEN track arrived from
    between_since: Optional[float] = None
    loiter_reported: bool = False


class Door:
    """Directed crossing state machine for one door.

    `inside_point` is any floor position known to be inside (past the inner
    tripwire); it orients both lines so the geometry does not depend on the
    order the tripwire endpoints were drawn in.
    """

    def __init__(self, door_id: str, outer_line: LineSegment, inner_line: LineSegment,
                 inside_point: Point,
                 loiter_sec: float = DEFAULT_LOITER_SEC,
                 tailgate_window_sec: float = DEFAULT_TAILGATE_WINDOW_SEC,
                 badge_controlled: bool = False):
        self.door_id = door_id
        self.outer_line = outer_line
        self.inner_line = inner_line
        self.loiter_sec = loiter_sec
        self.tailgate_window_sec = tailgate_window_sec
        self.badge_controlled = badge_controlled
        self._outer_sign = 1.0 if _line_signed_distance(outer_line, inside_point) >= 0 else -1.0
        self._inner_sign = 1.0 if _line_signed_distance(inner_line, inside_point) >= 0 else -1.0
        self._tracks: Dict[int, _TrackDoorState] = {}
        self._recent_entries: List = []  # (track_id, time) of confirmed entries

    # -- geometry ----------------------------------------------------------------------------
    def region_of(self, floor_point: Point) -> str:
        """Which of the door's three regions a floor point is in."""
        if self._inner_sign * _line_signed_distance(self.inner_line, floor_point) >= 0:
            return _INSIDE
        if self._outer_sign * _line_signed_distance(self.outer_line, floor_point) >= 0:
            return _BETWEEN
        return _OUTSIDE

    # -- feeding -----------------------------------------------------------------------------
    def update(self, track_id: int, floor_point: Point, now: float) -> List[DoorEvent]:
        region = self.region_of(floor_point)
        state = self._tracks.get(track_id)
        if state is None:
            # First sighting only establishes where the track is; a track
            # first seen between the lines has no known approach direction.
            self._tracks[track_id] = _TrackDoorState(region=region)
            return []

        events: List[DoorEvent] = []
        previous = state.region
        if region != previous:
            if previous == _OUTSIDE and region == _BETWEEN:
                state.came_from = _OUTSIDE
                state.between_since = now
                state.loiter_reported = False
            elif previous == _INSIDE and region == _BETWEEN:
                state.came_from = _INSIDE
                state.between_since = now
                state.loiter_reported = False
            elif previous == _BETWEEN and region == _INSIDE:
                if state.came_from != _INSIDE:
                    events.append(self._entry_event(track_id, now))
                state.came_from = None
                state.between_since = None
            elif previous == _BETWEEN and region == _OUTSIDE:
                if state.came_from == _OUTSIDE:
                    events.append(DoorEvent("approach", self.door_id, track_id, now))
                elif state.came_from == _INSIDE:
                    events.append(DoorEvent("exit", self.door_id, track_id, now))
                state.came_from = None
                state.between_since = None
            elif previous == _OUTSIDE and region == _INSIDE:
                # Both lines crossed between two samples (fast mover, low FPS).
                events.append(self._entry_event(track_id, now))
            elif previous == _INSIDE and region == _OUTSIDE:
                events.append(DoorEvent("exit", self.door_id, track_id, now))
            state.region = region

        if region == _BETWEEN and state.between_since is not None \
                and not state.loiter_reported \
                and now - state.between_since >= self.loiter_sec:
            state.loiter_reported = True
            events.append(DoorEvent("loitering", self.door_id, track_id, now))
        return events

    def forget(self, track_id: int) -> None:
        self._tracks.pop(track_id, None)

    # -- helpers -----------------------------------------------------------------------------
    def _entry_event(self, track_id: int, now: float) -> DoorEvent:
        tailgate = any(
            other != track_id and now - at <= self.tailgate_window_sec
            for other, at in self._recent_entries
        )
        self._recent_entries.append((track_id, now))
        self._recent_entries = [
            (tid, at) for tid, at in self._recent_entries
            if now - at <= self.tailgate_window_sec
        ]
        return DoorEvent(
            kind="entry",
            door_id=self.door_id,
            track_id=track_id,
            at=now,
            tailgate=tailgate,
            tailgate_alert=tailgate and self.badge_controlled,
        )
