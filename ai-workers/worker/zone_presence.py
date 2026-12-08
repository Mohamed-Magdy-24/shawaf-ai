import time
from typing import List, Optional, Set, Tuple

from worker.zone_timers import ZoneActivityReporter, ZoneTimer


class ZonePresence:
    """
    Restricted-zone state for one camera: the normalised polygon drawn by
    the operator, the zone timer, and dwell/interval reporting to edged.

    Extracted from CameraPipeline (pipeline decomposition): the pipeline
    owns orchestration; this collaborator owns everything about the zone
    itself. Behaviour is unchanged from the in-pipeline original.
    """

    def __init__(
        self,
        camera_id: str,
        zone_id: str,
        polygon: List[Tuple[float, float]],
        zone_reporter: Optional[ZoneActivityReporter] = None,
    ):
        self.camera_id = camera_id
        self.zone_id = zone_id
        # Restricted zone in NORMALISED 0..1 coordinates, drawn by the operator and stored per
        # camera in the database. Empty means no zone: no intrusion alerts are raised.
        self.polygon = [tuple(pt) for pt in (polygon or [])]
        self.zone_reporter = zone_reporter
        self.zone_timer = ZoneTimer()

    def set_zone(self, polygon, zone_id: Optional[str] = None) -> None:
        """Replaces the restricted zone while the camera keeps running. Empty clears it."""
        self.finish()  # a changed zone starts new timers; the old interval is saved first
        self.polygon = [tuple(pt) for pt in (polygon or [])]
        if zone_id is not None:
            self.zone_id = zone_id

    def finish(self) -> None:
        """Flushes the open zone interval to the reporter and resets the timer."""
        now = time.monotonic()
        intervals = self.zone_timer.finish(now, time.time())
        if self.zone_reporter is not None:
            self.zone_reporter.submit(self.camera_id, self.zone_id, intervals)
        self.zone_timer.reset()

    def pixel_zone(self, w: int, h: int):
        return [(x * w, y * h) for x, y in self.polygon]

    def update(self, now_mono: float, in_zone_ids: Set[int]) -> Optional[dict]:
        """
        Advances the zone timer for one detection frame and drains finished
        intervals to the reporter. Returns the timer snapshot for the overlay.
        Callers only invoke this when a zone with at least 3 points exists.
        """
        self.zone_timer.update(now_mono, time.time(), in_zone_ids)
        zone_state = self.zone_timer.snapshot(now_mono)
        if self.zone_reporter is not None and self.zone_id:
            intervals = self.zone_timer.drain(now_mono)
            if intervals:
                self.zone_reporter.submit(self.camera_id, self.zone_id, intervals)
        return zone_state

    def dwell_of(self, track_id: int, now: float) -> Optional[float]:
        return self.zone_timer.dwell_of(track_id, now)
