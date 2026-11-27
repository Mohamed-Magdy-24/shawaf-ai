"""Where people stand in the picture: a coarse grid of foot-point counts per camera, sent to the server every minute.

Counts places, never people: no track id, no identity, no image leaves this module.
"""
from typing import Dict, Optional, Tuple

GRID_W, GRID_H = 32, 18


class HeatmapAccumulator:
    def __init__(self, flush_every_sec: float = 60.0):
        self.flush_every = flush_every_sec
        self._cells: Dict[Tuple[int, int], int] = {}
        self._frames = 0
        self._since: Optional[float] = None

    def add(self, now: float, foot_points) -> None:
        """foot_points: iterable of (x, y) in 0..1 (bottom centre of each person box)."""
        if self._since is None:
            self._since = now
        self._frames += 1
        for x, y in foot_points:
            gx = min(max(int(x * GRID_W), 0), GRID_W - 1)
            gy = min(max(int(y * GRID_H), 0), GRID_H - 1)
            self._cells[(gx, gy)] = self._cells.get((gx, gy), 0) + 1

    def take(self, now: float, force: bool = False) -> Optional[dict]:
        """The counts gathered since the last take, when it is time (or forced) and there is something to send."""
        if not self._cells or self._since is None:
            return None
        if not force and now - self._since < self.flush_every:
            return None
        out = {"grid_w": GRID_W, "grid_h": GRID_H, "frames": self._frames,
               "cells": [{"x": x, "y": y, "hits": n} for (x, y), n in sorted(self._cells.items())]}
        self._cells, self._frames, self._since = {}, 0, now
        return out
