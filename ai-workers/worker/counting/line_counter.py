"""Production counting lines: count tracked items once when they cross.

A count point is a directed virtual line (a conveyor tripwire). Detections are
tracked upstream (ByteTrack-class); this module only sees, per frame, a map of
track id -> (class name, reference point). An item is counted exactly once per
genuine crossing, in the direction it crossed — never per frame, and never for
approaching the line and turning back.

Crossing discipline (same rules as the gate counter and the door machines):
- A count fires only when the track's movement segment between two frames
  intersects the line *segment* (crossing the line's infinite extension past
  its ends does not count) and the track's side of the line actually changes.
- The new point must land beyond a small deadband on the far side before the
  crossing is believed, so a track jittering on the line is not counted
  repeatedly; after a forward count the track must cross back beyond the
  deadband before a reverse count can fire.
- A reference point that jumps further than ``max_jump`` between frames is an
  id switch or a teleport, not a walk: the track's state is reset to the new
  side without counting.
- Tracks that vanish are forgotten at once, so a reappearing id starts clean.

Coordinates are whatever the caller projects into — floor-plane metres from
the zone engine's homography, or normalised image coordinates. Distances
(``deadband``, ``max_jump``) are in those same units.

Only counts and crossing events leave this module: no identity, no image.
"""

from dataclasses import dataclass
from typing import Dict, Hashable, List, Optional, Tuple

Point = Tuple[float, float]

#: Classes the production lines count (design doc, section 4).
COUNTED_CLASSES = ("carton", "bag", "raw_cake")

FORWARD = "forward"
REVERSE = "reverse"


def _side(a: Point, b: Point, p: Point) -> float:
    """Signed side of point ``p`` relative to the directed line a -> b."""
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def _segments_cross(p1: Point, p2: Point, a: Point, b: Point) -> bool:
    """True when segment p1-p2 properly intersects segment a-b."""
    d1, d2 = _side(a, b, p1), _side(a, b, p2)
    d3, d4 = _side(p1, p2, a), _side(p1, p2, b)
    return d1 * d2 < 0 and d3 * d4 < 0


def _line_length(a: Point, b: Point) -> float:
    return ((b[0] - a[0]) ** 2 + (b[1] - a[1]) ** 2) ** 0.5


@dataclass(frozen=True)
class CrossingEvent:
    """One counted crossing of one track over the line."""

    track_id: Hashable
    class_name: str
    direction: str  # FORWARD or REVERSE
    timestamp: float


class _TrackState:
    __slots__ = ("point", "side")

    def __init__(self, point: Point, side: int) -> None:
        self.point = point
        # Committed side of the line: -1, +1, or 0 while inside the deadband
        # before the first committed side is known.
        self.side = side


class LineCounter:
    """Counts directed crossings of one virtual counting line, per class.

    ``forward`` is a crossing from the negative side of the directed line
    (a -> b) to its positive side; ``reverse`` is the opposite. Which physical
    direction is "forward" is the caller's choice of a and b — set a -> b so
    that the production flow crosses negative -> positive.

    Parameters:
        line: ((ax, ay), (bx, by)) endpoints of the counting line.
        deadband: perpendicular distance (coordinate units) a point must be
            past the line before a side change is believed. Kills recounts
            from tracks jittering on the line.
        max_jump: a reference point moving further than this (Manhattan
            distance) between two frames is treated as an id switch: state
            resets, nothing is counted.
    """

    def __init__(
        self,
        line: Tuple[Point, Point],
        deadband: float = 0.02,
        max_jump: float = 0.35,
    ) -> None:
        a, b = line
        if a == b:
            raise ValueError("counting line endpoints must differ")
        if deadband < 0:
            raise ValueError("deadband must be >= 0")
        if max_jump <= 0:
            raise ValueError("max_jump must be > 0")
        self.line = (tuple(map(float, a)), tuple(map(float, b)))
        self.deadband = float(deadband)
        self.max_jump = float(max_jump)
        self._length = _line_length(*self.line)
        self._tracks: Dict[Hashable, _TrackState] = {}
        self._counts: Dict[Tuple[str, str], int] = {}

    # -- geometry helpers ---------------------------------------------------

    def _signed_distance(self, p: Point) -> float:
        """Perpendicular distance from the line, signed by side."""
        a, b = self.line
        return _side(a, b, p) / self._length

    def _committed_side(self, p: Point, previous: int) -> int:
        """The side we believe ``p`` is on, honouring the deadband.

        Inside the deadband the previous committed side is kept, so jitter
        around the line cannot flip the state back and forth.
        """
        d = self._signed_distance(p)
        if d > self.deadband:
            return 1
        if d < -self.deadband:
            return -1
        return previous

    # -- main entry point ---------------------------------------------------

    def update(
        self, now: float, tracks: Dict[Hashable, Tuple[str, Point]]
    ) -> List[CrossingEvent]:
        """Advance one frame. ``tracks``: track id -> (class name, point).

        Returns the crossings counted by this frame (usually empty).
        """
        events: List[CrossingEvent] = []
        a, b = self.line
        new_states: Dict[Hashable, _TrackState] = {}
        for tid, (class_name, point) in tracks.items():
            point = (float(point[0]), float(point[1]))
            prev = self._tracks.get(tid)
            if prev is None:
                new_states[tid] = _TrackState(point, self._committed_side(point, 0))
                continue
            jump = abs(point[0] - prev.point[0]) + abs(point[1] - prev.point[1])
            if jump > self.max_jump:
                # Id switch / teleport: adopt the new position silently.
                new_states[tid] = _TrackState(point, self._committed_side(point, 0))
                continue
            side = self._committed_side(point, prev.side)
            if (
                prev.side != 0
                and side != 0
                and side != prev.side
                and _segments_cross(prev.point, point, a, b)
            ):
                direction = FORWARD if side > prev.side else REVERSE
                key = (class_name, direction)
                self._counts[key] = self._counts.get(key, 0) + 1
                events.append(CrossingEvent(tid, class_name, direction, now))
            new_states[tid] = _TrackState(point, side)
        # Tracks absent from this frame are forgotten at once (as in the
        # gate counter), so a recycled id never inherits a stale side.
        self._tracks = new_states
        return events

    # -- reporting ----------------------------------------------------------

    def count(self, class_name: str, direction: str = FORWARD) -> int:
        return self._counts.get((class_name, direction), 0)

    def net(self, class_name: str) -> int:
        """Forward minus reverse crossings for a class."""
        return self.count(class_name, FORWARD) - self.count(class_name, REVERSE)

    def totals(self) -> Dict[str, Dict[str, int]]:
        """All counts as {class name: {"forward": n, "reverse": n, "net": n}}."""
        out: Dict[str, Dict[str, int]] = {}
        for (class_name, direction), n in sorted(self._counts.items()):
            entry = out.setdefault(class_name, {FORWARD: 0, REVERSE: 0, "net": 0})
            entry[direction] = n
            entry["net"] = entry[FORWARD] - entry[REVERSE]
        return out

    def reset(self) -> None:
        self._tracks.clear()
        self._counts.clear()
