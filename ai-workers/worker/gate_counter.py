"""Gate counting: how many people walk through a line drawn across the picture, in each direction.

Only counts leave this module: no track id, no identity, no image.
A person is counted when the foot point of their box crosses the line between two frames.
"In" is a crossing towards the left-hand side of the line, as seen on screen when walking along it from point 1 to point 2
(so for a line drawn left to right, walking from the bottom of the picture to the top is "in").
"""
import json
import threading
import time
from worker.tuning import tunable
from typing import Dict, List, Optional, Tuple

Point = Tuple[float, float]


def _side(a: Point, b: Point, p: Point) -> float:
    return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0])


def _segments_cross(p1: Point, p2: Point, a: Point, b: Point) -> bool:
    d1, d2 = _side(a, b, p1), _side(a, b, p2)
    d3, d4 = _side(p1, p2, a), _side(p1, p2, b)
    return d1 * d2 < 0 and d3 * d4 < 0


class GateCounter:
    def __init__(self, flush_every_sec: float = tunable("GATE_FLUSH_SEC", 30.0), cooldown_sec: float = tunable("GATE_COOLDOWN_SEC", 3.0), max_jump: float = tunable("GATE_MAX_JUMP", 0.35)):
        self.flush_every = flush_every_sec
        self.cooldown = cooldown_sec     # the same track is not counted twice within this time (jitter on the line)
        self.max_jump = max_jump         # a foot point that jumps further than this between frames is an id switch, not a walk
        self.line: Optional[Tuple[Point, Point]] = None
        self._last: Dict[int, Point] = {}
        self._counted_at: Dict[int, float] = {}
        self._in = 0
        self._out = 0
        self._since: Optional[float] = None

    def set_line(self, line) -> None:
        new = None
        if line and len(line) == 4 and all(isinstance(v, (int, float)) and 0 <= v <= 1 for v in line):
            new = ((float(line[0]), float(line[1])), (float(line[2]), float(line[3])))
        if new != self.line:
            self.line = new
            self._last.clear()

    def update(self, now: float, feet: Dict[int, Point]) -> Tuple[int, int]:
        """feet: track id -> (x, y) in 0..1. Returns the (in, out) counted by this frame."""
        n_in = n_out = 0
        if self.line is not None:
            a, b = self.line
            for tid, p in feet.items():
                prev = self._last.get(tid)
                if prev is not None and abs(p[0] - prev[0]) + abs(p[1] - prev[1]) <= self.max_jump \
                        and _segments_cross(prev, p, a, b) and now - self._counted_at.get(tid, -1e9) >= self.cooldown:
                    self._counted_at[tid] = now
                    if _side(a, b, prev) > 0:   # image y grows downwards, so "left of the line" is the positive side
                        n_in += 1
                    else:
                        n_out += 1
        self._last = {t: p for t, p in feet.items()}   # tracks that vanished are forgotten at once
        if len(self._counted_at) > 500:
            self._counted_at = {t: v for t, v in self._counted_at.items() if now - v < 60}
        if n_in or n_out:
            self._in += n_in
            self._out += n_out
            if self._since is None:
                self._since = now
        return n_in, n_out

    def take(self, now: float, force: bool = False) -> Optional[dict]:
        if not (self._in or self._out):
            return None
        if not force and self._since is not None and now - self._since < self.flush_every:
            return None
        out = {"in": self._in, "out": self._out}
        self._in = self._out = 0
        self._since = None
        return out


class GateLineSource:
    """Asks the server for the camera's counting line now and then, so a line drawn in the app is applied within a minute."""

    def __init__(self, base_url: str, token: str, site_id, camera_id: str, refresh_sec: float = 30.0, get=None):
        base = (base_url or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        self.base, self.token, self._site, self.camera_id = base, token, site_id, camera_id
        self.refresh = refresh_sec
        self._get = get or self._http_get
        self._next = 0.0
        self._busy = False
        self.line: Optional[List[float]] = None
        self.known = False   # True once the server has answered at least once

    def _site_id(self) -> str:
        return (self._site() if callable(self._site) else self._site) or ""

    def poll(self, now: float) -> None:
        """Starts a refresh in the background when it is due. Never blocks the video loop."""
        if now < self._next or self._busy or not self.base or not self.token or not self._site_id():
            return
        self._next = now + self.refresh
        self._busy = True
        threading.Thread(target=self._fetch, daemon=True).start()

    def _fetch(self) -> None:
        try:
            from urllib.parse import quote
            url = f"{self.base}/api/v1/edge/gate-line?site_id={quote(self._site_id())}&camera_id={quote(self.camera_id)}"
            data = self._get(url, self.token)
            self.line = data.get("line")
            self.known = True
        except Exception:
            pass   # keep the line we have; try again next time
        finally:
            self._busy = False

    @staticmethod
    def _http_get(url: str, token: str) -> dict:
        import urllib.request
        req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}"})
        with urllib.request.urlopen(req, timeout=5) as r:
            return json.loads(r.read().decode())
