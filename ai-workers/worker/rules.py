import os
import uuid
import time
from datetime import datetime, timezone
from typing import List, Tuple, Optional, Dict
import numpy as np

from worker.inference import Detection
from worker.path_ids import contained_path, require_path_id

EVIDENCE_INK_BGR = (255, 255, 255)
EVIDENCE_HALO_BGR = (0, 0, 0)

def point_in_polygon(point: Tuple[float, float], polygon: List[Tuple[float, float]]) -> bool:
    """Ray casting algorithm to determine if a 2D point is strictly inside a polygon."""
    x, y = point
    n = len(polygon)
    if n < 3:
        return False
    inside = False

    p1x, p1y = polygon[0]
    for i in range(n + 1):
        p2x, p2y = polygon[i % n]
        if y > min(p1y, p2y):
            if y <= max(p1y, p2y):
                if x <= max(p1x, p2x):
                    if p1y != p2y:
                        xinters = (y - p1y) * (p2x - p1x) / (p2y - p1y) + p1x
                    if p1x == p2x or x <= xinters:
                        inside = not inside
        p1x, p1y = p2x, p2y

    return inside

def check_bbox_intrusion(bbox: Tuple[float, float, float, float], polygon: List[Tuple[float, float]]) -> bool:
    """
    Evaluates if the bottom-center (footpoint) of an object bounding box enters restricted zone polygon.
    bbox: (x1, y1, x2, y2)
    """
    x1, y1, x2, y2 = bbox
    footpoint = ((x1 + x2) / 2.0, y2)
    return point_in_polygon(footpoint, polygon)

def generate_relative_snapshot_path(site_id: str, event_id: str, dt: Optional[datetime] = None) -> str:
    """Generates snapshot relative path strictly matching '<site_id>/<yyyy>/<mm>/<dd>/<event_id>.jpg'.

    Both ids become path segments verbatim, so each must be a single safe
    segment (see worker.path_ids): a site id carrying a separator or '..'
    would otherwise place evidence outside the snapshot base directory.
    """
    require_path_id(site_id, "site_id")
    require_path_id(event_id, "event_id")
    if dt is None:
        dt = datetime.now(timezone.utc)
    return f"{site_id}/{dt.year:04d}/{dt.month:02d}/{dt.day:02d}/{event_id}.jpg"

# The unmarked frame stored next to each snapshot. Operators' wrong/correct verdicts are
# turned into training data from it, because the snapshot itself carries drawn marks.
# The backend names the same file (ports.CleanFrameSuffix).
CLEAN_FRAME_SUFFIX = ".clean.jpg"


def clean_frame_path(snapshot_path: str) -> str:
    """Path of the unmarked frame that belongs to a snapshot path."""
    return os.path.splitext(snapshot_path)[0] + CLEAN_FRAME_SUFFIX


def save_evidence_snapshot(
    image_bgr: np.ndarray,
    base_dir: str,
    rel_path: str,
    detections: Optional[List[Detection]] = None,
    polygon: Optional[List[Tuple[float, float]]] = None
) -> str:
    """
    Annotates and saves evidence JPEG snapshot to disk under base_dir / rel_path, and the
    unmarked frame next to it (see clean_frame_path). Returns the absolute path of saved image.
    """
    import cv2  # Lazy import to ensure portability across environments without opencv
    # Defence in depth for callers that build rel_path themselves: the
    # resolved target (and the .clean.jpg sibling derived from it) must
    # stay inside base_dir.
    full_path = contained_path(base_dir, rel_path)
    os.makedirs(os.path.dirname(full_path), exist_ok=True)

    annotated = image_bgr.copy()

    # Evidence marks are white with a thin black halo: black and white only, readable on any scene.
    ink, halo = EVIDENCE_INK_BGR, EVIDENCE_HALO_BGR

    # Draw restricted zone polygon
    if polygon and len(polygon) >= 3:
        pts = np.array(polygon, np.int32).reshape((-1, 1, 2))
        cv2.polylines(annotated, [pts], isClosed=True, color=halo, thickness=4)
        cv2.polylines(annotated, [pts], isClosed=True, color=ink, thickness=2)

    # Draw bounding boxes
    if detections:
        for d in detections:
            x1, y1, x2, y2 = int(d.x1), int(d.y1), int(d.x2), int(d.y2)
            cv2.rectangle(annotated, (x1, y1), (x2, y2), halo, 4)
            cv2.rectangle(annotated, (x1, y1), (x2, y2), ink, 2)
            label_text = f"{d.label} {d.confidence:.2f}"
            org = (x1, max(15, y1 - 5))
            cv2.putText(annotated, label_text, org, cv2.FONT_HERSHEY_SIMPLEX, 0.5, halo, 3)
            cv2.putText(annotated, label_text, org, cv2.FONT_HERSHEY_SIMPLEX, 0.5, ink, 1)

            # Draw footpoint
            fx, fy = int((d.x1 + d.x2) / 2.0), int(d.y2)
            cv2.circle(annotated, (fx, fy), 5, halo, -1)
            cv2.circle(annotated, (fx, fy), 3, ink, -1)

    # Encode and save JPEG
    quality = [int(cv2.IMWRITE_JPEG_QUALITY), 85]
    cv2.imwrite(full_path, annotated, quality)
    cv2.imwrite(clean_frame_path(full_path), image_bgr, quality)
    return full_path

class IntrusionRuleEvaluator:
    """
    Evaluator for Restricted Area Intrusion Rule (FR-AI-001).

    One alert per track per episode. An episode starts when a tracked person is first seen
    inside the zone and ends when that track has been outside for `episode_gap_sec`.
    A track that re-enters needs `cooldown_sec` since its last alert. Because trackers can
    swap ids, `min_gap_sec` also spaces alerts for the whole zone.
    """

    def __init__(self, site_id: str, camera_id: str, zone_id: str, polygon: List[Tuple[float, float]],
                 cooldown_sec: float = 60.0, episode_gap_sec: float = 8.0, min_gap_sec: float = 10.0):
        self.site_id = site_id
        self.camera_id = camera_id
        self.zone_id = zone_id
        self.polygon = polygon
        self.cooldown_sec = cooldown_sec
        self.episode_gap_sec = episode_gap_sec
        self.min_gap_sec = min_gap_sec
        self.last_alert_time: Optional[float] = None
        self._last_inside: dict = {}      # track id -> last time seen inside the zone
        self._last_alerted: dict = {}     # track id -> time of last alert
        self.last_occupied_time: Optional[float] = None  # last time anyone was inside

    def evaluate(self, detections: List[Detection], now_mono: Optional[float] = None) -> List[Detection]:
        """Returns the intruding detections that start a new alert episode now, else an empty list."""
        if now_mono is None:
            now_mono = time.monotonic()

        inside = []
        for d in detections:
            if "person" in d.label.lower() and check_bbox_intrusion((d.x1, d.y1, d.x2, d.y2), self.polygon):
                inside.append(d)
        if not inside:
            return []
        self.last_occupied_time = now_mono

        starting = []
        previous_seen = {}
        for d in inside:
            tid = d.track_id
            seen = self._last_inside.get(tid)
            in_episode = seen is not None and (now_mono - seen) < self.episode_gap_sec
            previous_seen[tid] = seen
            self._last_inside[tid] = now_mono
            if in_episode:
                continue
            last = self._last_alerted.get(tid)
            if last is not None and (now_mono - last) < self.cooldown_sec:
                continue
            starting.append(d)

        if not starting:
            return []
        if self.last_alert_time is not None and (now_mono - self.last_alert_time) < self.min_gap_sec:
            # Held back by the zone-wide spacing, not dismissed: forget that these people were seen so the
            # next sample, once the spacing is over, still counts them as new if they are still inside.
            for d in starting:
                before = previous_seen.get(d.track_id)
                if before is None:
                    self._last_inside.pop(d.track_id, None)
                else:
                    self._last_inside[d.track_id] = before
            return []
        self.last_alert_time = now_mono
        for d in starting:
            self._last_alerted[d.track_id] = now_mono
        # Forget tracks that left long ago so the dictionaries stay small.
        for tid in [t for t, ts in self._last_inside.items() if now_mono - ts > max(self.cooldown_sec, 300.0)]:
            self._last_inside.pop(tid, None)
            self._last_alerted.pop(tid, None)
        return starting

    def alerted_tracks(self) -> set:
        """Track ids that raised an alert and are still remembered (they have not been gone for long)."""
        return set(self._last_alerted)

    def occupied(self, now_mono: float) -> bool:
        """True while someone was inside the zone within the last `episode_gap_sec`."""
        return self.last_occupied_time is not None and (now_mono - self.last_occupied_time) < self.episode_gap_sec
