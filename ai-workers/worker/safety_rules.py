"""Safety rules that watch people and objects as boxes over time. Pure logic, no I/O, no identity.

What is proven and what is not (said here so nobody has to guess):
  * FallDetector: a geometry heuristic on person boxes. Tested on synthetic tracks only. It has NOT been measured on real falls.
  * KeepClearMonitor: somebody (or something) standing too long in a walkway or exit area. Tested on synthetic tracks only.
  * TemporalVote: turns noisy per-frame detections into one alarm (N of the last M frames). The detector that feeds it for
    fire and smoke does not exist in this repository yet, so nothing calls it for fire today.
  * NearMissMonitor: a person and a vehicle closer than a limit. Needs a forklift or vehicle detector, which is not wired.
Every signal that leaves the worker is a lead for a human to confirm, never a final verdict.
"""
from collections import deque
from typing import Deque, Dict, Iterable, List, Optional, Tuple
from worker.tuning import tunable

Box = Tuple[float, float, float, float]   # x1, y1, x2, y2 in 0..1 of the picture


class FallDetector:
    """A person who was upright (taller than wide) and is now lying (wider than tall) and stays down.

    Fires once per fall, after the person has stayed down for `down_sec`. Standing up again re-arms it.
    """

    def __init__(self, down_sec: float = tunable("FALL_DOWN_SEC", 3.0), upright_ratio: float = tunable("FALL_UPRIGHT_RATIO", 1.3), lying_ratio: float = tunable("FALL_LYING_RATIO", 0.9), memory_sec: float = tunable("FALL_MEMORY_SEC", 4.0)):
        self.down_sec = down_sec
        self.upright = upright_ratio    # height / width above this is upright
        self.lying = lying_ratio        # height / width below this is lying
        self.memory = memory_sec        # how long an upright sighting still counts as "was upright before"
        self._upright_at: Dict[int, float] = {}
        self._down_since: Dict[int, float] = {}
        self._fired: set = set()

    @staticmethod
    def _ratio(b: Box) -> float:
        w, h = max(b[2] - b[0], 1e-6), max(b[3] - b[1], 1e-6)
        return h / w

    def update(self, now: float, people: Dict[int, Box]) -> List[int]:
        """people: track id -> box. Returns the track ids that have just been judged to be down."""
        out = []
        for tid, box in people.items():
            r = self._ratio(box)
            if r >= self.upright:
                self._upright_at[tid] = now
                self._down_since.pop(tid, None)
                self._fired.discard(tid)
            elif r <= self.lying and now - self._upright_at.get(tid, -1e9) <= self.memory + self.down_sec + 1.0:
                since = self._down_since.setdefault(tid, now)
                if now - since >= self.down_sec and tid not in self._fired:
                    self._fired.add(tid)
                    out.append(tid)
            else:
                self._down_since.pop(tid, None)
        gone = [t for t in self._upright_at if t not in people and now - self._upright_at[t] > 60]
        for t in gone:
            self._upright_at.pop(t, None)
            self._down_since.pop(t, None)
            self._fired.discard(t)
        return out


def _inside(poly: List[Tuple[float, float]], x: float, y: float) -> bool:
    n, c, j = len(poly), False, len(poly) - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if (yi > y) != (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi + 1e-12) + xi:
            c = not c
        j = i
    return c


class KeepClearMonitor:
    """Something stays in an area that must stay free (a walkway, an exit) for longer than `limit_sec`."""

    def __init__(self, polygon: List[Tuple[float, float]], limit_sec: float = tunable("BLOCKED_EXIT_LIMIT_SEC", 20.0)):
        self.polygon = polygon
        self.limit = limit_sec
        self._since: Dict[int, float] = {}
        self._fired: set = set()

    def update(self, now: float, feet: Dict[int, Tuple[float, float]]) -> List[int]:
        out = []
        if len(self.polygon) < 3:
            return out
        inside = {t for t, (x, y) in feet.items() if _inside(self.polygon, x, y)}
        for t in list(self._since):
            if t not in inside:
                del self._since[t]
                self._fired.discard(t)
        for t in inside:
            since = self._since.setdefault(t, now)
            if now - since >= self.limit and t not in self._fired:
                self._fired.add(t)
                out.append(t)
        return out


class TemporalVote:
    """One alarm from many noisy frames: at least `need` hits in the last `window` frames, then silent for `cooldown_sec`."""

    def __init__(self, need: int = int(tunable("VOTE_NEED", 6)), window: int = int(tunable("VOTE_WINDOW", 10)), cooldown_sec: float = tunable("VOTE_COOLDOWN_SEC", 60.0)):
        self.need, self.window, self.cooldown = need, window, cooldown_sec
        self._hist: Deque[bool] = deque(maxlen=window)
        self._last_alarm = -1e9

    def update(self, now: float, hit: bool) -> bool:
        self._hist.append(bool(hit))
        if len(self._hist) >= self.need and sum(self._hist) >= self.need and now - self._last_alarm >= self.cooldown:
            self._last_alarm = now
            self._hist.clear()
            return True
        return False


class NearMissMonitor:
    """A person and a vehicle closer than `min_gap` (in picture widths) for `hold_sec`. Needs a vehicle detector to feed it."""

    def __init__(self, min_gap: float = tunable("NEAR_MISS_MIN_GAP", 0.08), hold_sec: float = tunable("NEAR_MISS_HOLD_SEC", 1.0), cooldown_sec: float = tunable("NEAR_MISS_COOLDOWN_SEC", 30.0)):
        self.gap, self.hold, self.cooldown = min_gap, hold_sec, cooldown_sec
        self._since: Optional[float] = None
        self._last = -1e9

    @staticmethod
    def _distance(a: Box, b: Box) -> float:
        dx = max(a[0] - b[2], b[0] - a[2], 0.0)
        dy = max(a[1] - b[3], b[1] - a[3], 0.0)
        return (dx * dx + dy * dy) ** 0.5

    def update(self, now: float, people: Iterable[Box], vehicles: Iterable[Box]) -> bool:
        vs = list(vehicles)
        close = any(self._distance(p, v) <= self.gap for p in people for v in vs)
        if not close:
            self._since = None
            return False
        if self._since is None:
            self._since = now
        if now - self._since >= self.hold and now - self._last >= self.cooldown:
            self._last = now
            return True
        return False


class FightMonitor:
    """Two or more people very close together and both moving fast for `hold_sec`.

    A rule of thumb on box movement only. It cannot tell a fight from a hug, a handshake, sport or two people carrying
    a load together, so it is a lead for a person to look at, never a verdict. Never measured on real footage.
    Speed is in body heights per second, so it does not depend on how far from the camera the people stand.
    """

    def __init__(self, max_gap: float = tunable("FIGHT_MAX_GAP", 0.6), min_speed: float = tunable("FIGHT_MIN_SPEED", 1.5),
                 hold_sec: float = tunable("FIGHT_HOLD_SEC", 2.0), cooldown_sec: float = tunable("FIGHT_COOLDOWN_SEC", 60.0)):
        self.max_gap, self.min_speed, self.hold, self.cooldown = max_gap, min_speed, hold_sec, cooldown_sec
        self._prev: Dict[int, Tuple[float, float, float, float]] = {}   # id -> (t, cx, cy, height)
        self._since: Optional[float] = None
        self._last = -1e9

    def update(self, now: float, boxes: Dict[int, Box]) -> bool:
        speeds: Dict[int, float] = {}
        cur: Dict[int, Tuple[float, float, float, float]] = {}
        for t, (x1, y1, x2, y2) in boxes.items():
            h = max(y2 - y1, 1e-6)
            cx, cy = (x1 + x2) / 2, (y1 + y2) / 2
            cur[t] = (now, cx, cy, h)
            p = self._prev.get(t)
            if p is not None and now > p[0]:
                speeds[t] = (((cx - p[1]) ** 2 + (cy - p[2]) ** 2) ** 0.5) / h / (now - p[0])
        self._prev = cur
        fast = [t for t, v in speeds.items() if v >= self.min_speed]
        hit = False
        for i, a in enumerate(fast):
            for b in fast[i + 1:]:
                ca, cb = cur[a], cur[b]
                gap = (((ca[1] - cb[1]) ** 2 + (ca[2] - cb[2]) ** 2) ** 0.5) / max(ca[3], cb[3])
                if gap <= self.max_gap:
                    hit = True
        if not hit:
            self._since = None
            return False
        if self._since is None:
            self._since = now
        if now - self._since >= self.hold and now - self._last >= self.cooldown:
            self._last = now
            self._since = None
            return True
        return False


# What each rule is and how far it can be trusted today. The server shows this next to the switch, so the screen never overstates it.
RULES = {
    "fall": {"title": "Fall", "status": "heuristic",
             "note": "Watches for a person who goes from standing to lying and stays down. A geometry rule, tested on made-up tracks only, not on real falls."},
    "blocked_exit": {"title": "Blocked walkway or exit", "status": "needs_setup",
                     "note": "Raises a signal when a person stands in a drawn keep-clear area for too long. It only watches cameras that have an area drawn in Reports. Tested on made-up tracks only."},
    "fight": {"title": "Rough fight guess", "status": "heuristic",
              "note": "Two or more people very close together and moving fast for a couple of seconds. It cannot tell a fight from a hug, sport or carrying a load, so expect false alarms. Never measured on real footage."},
    "fire_smoke": {"title": "Fire and smoke", "status": "needs_model",
                   "note": "The vote that turns noisy frames into one alarm is ready. No fire or smoke model is installed, so nothing can trigger it."},
    "head_cover": {"title": "Head cover (hair net or cap)", "status": "needs_model",
                   "note": "Needs a detector trained on hair net images. None is installed, so nothing can trigger it."},
    "face_mask": {"title": "Face mask", "status": "needs_model",
                  "note": "Needs a detector trained on face mask images. None is installed, so nothing can trigger it."},
    "smoking": {"title": "Cigarette in hand", "status": "needs_model",
                "note": "Needs a cigarette detector. None is installed, so nothing can trigger it."},
    "near_miss": {"title": "Vehicle near a person", "status": "needs_model",
                  "note": "The distance rule is ready. No forklift or vehicle detector is installed, so nothing can trigger it."},
    "ppe_zone": {"title": "Protective gear by zone", "status": "needs_model",
                 "note": "Zone rules are stored. A trained helmet and vest model on real factory images is still needed."},
}
