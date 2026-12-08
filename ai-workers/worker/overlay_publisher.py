import threading
import time
from typing import List, Optional

from worker.gate_counter import GateCounter, GateLineSource
from worker.heatmap import HeatmapAccumulator
from worker.inference import Detection
from worker.person_identity import PersonIdentity
from worker.rules import IntrusionRuleEvaluator, check_bbox_intrusion
from worker.safety_monitors import SafetyMonitors
from worker.zone_presence import ZonePresence
from worker.zone_timers import ZoneActivityReporter


class OverlayPublisher:
    """
    Builds and publishes the live overlay for one camera from each
    detection frame, and drives the per-frame presence reporters that hang
    off it: zone dwell, heatmap, gate crossings and the safety monitors.

    Extracted from CameraPipeline (pipeline decomposition); the overlay
    payload, reporter payloads and their order are unchanged.
    """

    def __init__(
        self,
        camera_id: str,
        zone_presence: ZonePresence,
        person_identity: PersonIdentity,
        safety_monitors: SafetyMonitors,
        intrusion_evaluator: IntrusionRuleEvaluator,
        heat_reporter: Optional[ZoneActivityReporter] = None,
        gate_reporter: Optional[ZoneActivityReporter] = None,
        gate_source: Optional[GateLineSource] = None,
    ):
        self.camera_id = camera_id
        self.zone_presence = zone_presence
        self.person_identity = person_identity
        self.safety_monitors = safety_monitors
        self.intrusion_evaluator = intrusion_evaluator
        self.heat_reporter = heat_reporter
        self.gate_reporter = gate_reporter
        self.gate_source = gate_source
        self.heatmap = HeatmapAccumulator()
        self.gate = GateCounter()
        self._overlay: Optional[dict] = None
        self._overlay_lock = threading.Lock()

    def publish(self, people: List[Detection], vehicles: List[Detection], w: int, h: int) -> None:
        zone = self.zone_presence
        poly = [[min(max(x, 0.0), 1.0), min(max(y, 0.0), 1.0)] for x, y in zone.polygon]
        px_poly = zone.pixel_zone(w, h)
        now = time.monotonic()
        has_zone = len(px_poly) >= 3
        in_zone_ids = set()
        for d in people:
            tid = int(d.track_id)
            if has_zone and check_bbox_intrusion((d.x1, d.y1, d.x2, d.y2), px_poly):
                in_zone_ids.add(tid)
        self.person_identity.note_seen(people, in_zone_ids, now)
        zone_state = None
        if has_zone:
            zone_state = zone.update(now, in_zone_ids)
        if self.heat_reporter is not None:
            self.heatmap.add(now, [((d.x1 + d.x2) / 2 / w, d.y2 / h) for d in people])
            batch = self.heatmap.take(now)
            if batch:
                self.heat_reporter.submit_payload({"camera_id": self.camera_id, **batch})
        if self.gate_reporter is not None and self.gate_source is not None:
            self.gate_source.poll(now)
            self.gate.set_line(self.gate_source.line)
            self.gate.update(now, {int(d.track_id): ((d.x1 + d.x2) / 2 / w, d.y2 / h) for d in people})
            gb = self.gate.take(now)
            if gb:
                self.gate_reporter.submit_payload({"camera_id": self.camera_id, **gb})
        self.safety_monitors.report_from_overlay(now, people, vehicles, w, h)
        alerted = self.intrusion_evaluator.alerted_tracks()
        items = []
        for d in people:
            tid = int(d.track_id)
            items.append({
                "role": self.person_identity.role_of(tid, now),
                "dwell_sec": zone.dwell_of(tid, now) if tid in in_zone_ids else None,
                "x1": min(max(d.x1 / w, 0.0), 1.0), "y1": min(max(d.y1 / h, 0.0), 1.0),
                "x2": min(max(d.x2 / w, 0.0), 1.0), "y2": min(max(d.y2 / h, 0.0), 1.0),
                "label": "person", "confidence": round(float(d.confidence), 3),
                "track_id": int(d.track_id),
                "violating": self.person_identity.is_violating(int(d.track_id), alerted),
                **self.person_identity.identity_fields(int(d.track_id)),
                "in_zone": check_bbox_intrusion((d.x1, d.y1, d.x2, d.y2), px_poly) if len(px_poly) >= 3 else False,
            })
        with self._overlay_lock:
            self._overlay = {"captured_at_ms": int(time.time() * 1000), "frame_width": w, "frame_height": h,
                             "zone_id": zone.zone_id, "polygon": poly, "detections": items, "zone_timer": zone_state}

    def get_overlay(self) -> Optional[dict]:
        """Latest real detections for this camera, or None before the first inferred frame."""
        with self._overlay_lock:
            if self._overlay is None:
                return None
            out = dict(self._overlay)
        out["age_ms"] = max(0, int(time.time() * 1000) - out["captured_at_ms"])
        return out

    def flush(self) -> None:
        """Final heatmap and gate batches for shutdown."""
        if self.heat_reporter is not None:
            batch = self.heatmap.take(time.monotonic(), force=True)
            if batch:
                self.heat_reporter.submit_payload({"camera_id": self.camera_id, **batch})
        if self.gate_reporter is not None:
            gb = self.gate.take(time.monotonic(), force=True)
            if gb:
                self.gate_reporter.submit_payload({"camera_id": self.camera_id, **gb})
