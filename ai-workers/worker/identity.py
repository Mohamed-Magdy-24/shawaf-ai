"""Identity and cross-camera journey logic. Pure numpy, no model files needed, so it is unit tested.

Face matching: cosine similarity of L2-normalised face embeddings against an enrolled gallery.
A face is only matched when it passes the quality gate (size, detector score, sharpness).
Journeys: one person followed across cameras. A sighting joins an open journey when its
appearance embedding is close enough and it arrives inside the time window after the journey
was last seen on another camera (or continues the same camera track).
Incidents: one combined recording per violation episode. Identification keeps recording for
a grace period then stops; a violation after the incident closed opens a NEW incident.
All thresholds are constructor arguments sourced from configuration.
"""
import os
from dataclasses import dataclass, field
from typing import Dict, List, Optional, Tuple

import numpy as np


@dataclass
class IdentityFlags:
    """Admin switches pushed by edged. Both default OFF; the worker never turns them on itself."""
    face_matching: bool = False
    cross_camera_linking: bool = False


def _f(name: str, default: float) -> float:
    return float(os.getenv(name, default))


@dataclass
class IdentityConfig:
    face_match_threshold: float = field(default_factory=lambda: _f("FACE_MATCH_THRESHOLD", 0.35))
    face_margin: float = field(default_factory=lambda: _f("FACE_MATCH_MARGIN", 0.05))
    min_face_px: int = field(default_factory=lambda: int(_f("FACE_MIN_PX", 48)))
    min_det_score: float = field(default_factory=lambda: _f("FACE_MIN_DET_SCORE", 0.8))
    min_sharpness: float = field(default_factory=lambda: _f("FACE_MIN_SHARPNESS", 40.0))
    reid_threshold: float = field(default_factory=lambda: _f("REID_THRESHOLD", 0.8))
    journey_gap_sec: float = field(default_factory=lambda: _f("JOURNEY_GAP_SEC", 120.0))
    journey_exit_sec: float = field(default_factory=lambda: _f("JOURNEY_EXIT_SEC", 30.0))
    stop_after_identify_sec: float = field(default_factory=lambda: _f("INCIDENT_STOP_AFTER_ID_SEC", 10.0))
    incident_hard_cap_sec: float = field(default_factory=lambda: _f("INCIDENT_HARD_CAP_SEC", 300.0))


def normalise(v: np.ndarray) -> np.ndarray:
    v = np.asarray(v, dtype=np.float32)
    n = float(np.linalg.norm(v))
    return v / n if n > 0 else v


def face_quality_ok(cfg: IdentityConfig, width_px: float, det_score: float, sharpness: float) -> Tuple[bool, str]:
    if width_px < cfg.min_face_px:
        return False, "face too small"
    if det_score < cfg.min_det_score:
        return False, "low detector confidence"
    if sharpness < cfg.min_sharpness:
        return False, "too blurry"
    return True, ""


class Gallery:
    """Enrolled embeddings per employee id. Held in memory only, rebuilt from the server."""

    def __init__(self) -> None:
        self._emb: Dict[str, List[np.ndarray]] = {}

    def set(self, employee_id: str, embeddings: List[np.ndarray]) -> None:
        if embeddings:
            self._emb[employee_id] = [normalise(e) for e in embeddings]
        else:
            self._emb.pop(employee_id, None)

    def remove(self, employee_id: str) -> None:
        self._emb.pop(employee_id, None)

    def clear(self) -> None:
        self._emb.clear()

    def __len__(self) -> int:
        return len(self._emb)

    def match(self, emb: np.ndarray, cfg: IdentityConfig) -> Optional[Tuple[str, float]]:
        """Best employee, or None when below threshold or too close to the runner-up."""
        q = normalise(emb)
        scores = sorted(((max(float(q @ g) for g in gs), eid) for eid, gs in self._emb.items()), reverse=True)
        if not scores or scores[0][0] < cfg.face_match_threshold:
            return None
        if len(scores) > 1 and scores[0][0] - scores[1][0] < cfg.face_margin:
            return None
        return scores[0][1], scores[0][0]


@dataclass
class Journey:
    journey_id: int
    embedding: np.ndarray
    last_seen: float
    last_camera: str
    cameras: List[str]
    employee_id: Optional[str] = None
    tracks: Dict[str, int] = field(default_factory=dict)  # camera -> track id


class JourneyLinker:
    """Assigns a journey to each (camera, track) sighting, linking across cameras by appearance."""

    def __init__(self, cfg: IdentityConfig) -> None:
        self.cfg = cfg
        self._next = 1
        self.journeys: Dict[int, Journey] = {}

    def observe(self, camera: str, track_id: int, emb: np.ndarray, now: float) -> int:
        e = normalise(emb)
        for j in self.journeys.values():  # same camera track continues its journey
            if j.tracks.get(camera) == track_id and now - j.last_seen <= self.cfg.journey_gap_sec:
                self._touch(j, camera, track_id, e, now)
                return j.journey_id
        best, best_s = None, self.cfg.reid_threshold
        for j in self.journeys.values():
            if now - j.last_seen > self.cfg.journey_gap_sec or camera in j.tracks and j.tracks[camera] != track_id and j.last_camera == camera and now - j.last_seen < 1.0:
                continue
            s = float(e @ j.embedding)
            if s >= best_s:
                best, best_s = j, s
        if best is None:
            best = Journey(self._next, e, now, camera, [camera])
            self._next += 1
            self.journeys[best.journey_id] = best
        self._touch(best, camera, track_id, e, now)
        return best.journey_id

    def _touch(self, j: Journey, camera: str, track_id: int, e: np.ndarray, now: float) -> None:
        j.embedding = normalise(0.8 * j.embedding + 0.2 * e)
        j.last_seen, j.last_camera = now, camera
        j.tracks[camera] = track_id
        if camera not in j.cameras:
            j.cameras.append(camera)

    def expire(self, now: float) -> List[Journey]:
        gone = [j for j in self.journeys.values() if now - j.last_seen > self.cfg.journey_exit_sec]
        for j in gone:
            del self.journeys[j.journey_id]
        return gone


@dataclass
class Incident:
    incident_id: int
    journey_id: int
    started: float
    employee_id: Optional[str] = None
    identified_at: Optional[float] = None
    ended: Optional[float] = None
    end_reason: str = ""
    cameras: List[str] = field(default_factory=list)


class IncidentManager:
    """One open incident per journey. Violation opens one; a later violation after close opens a new one."""

    def __init__(self, cfg: IdentityConfig) -> None:
        self.cfg = cfg
        self._next = 1
        self.open: Dict[int, Incident] = {}
        self.closed: List[Incident] = []

    def violation(self, journey_id: int, camera: str, now: float) -> Tuple[Incident, bool]:
        inc = self.open.get(journey_id)
        created = inc is None
        if created:
            inc = Incident(self._next, journey_id, now)
            self._next += 1
            self.open[journey_id] = inc
        if camera not in inc.cameras:
            inc.cameras.append(camera)
        return inc, created

    def identified(self, journey_id: int, employee_id: str, now: float) -> None:
        inc = self.open.get(journey_id)
        if inc and inc.identified_at is None:
            inc.employee_id, inc.identified_at = employee_id, now

    def seen_on(self, journey_id: int, camera: str) -> None:
        inc = self.open.get(journey_id)
        if inc and camera not in inc.cameras:
            inc.cameras.append(camera)

    def tick(self, now: float, last_seen: Dict[int, float]) -> List[Incident]:
        done = []
        for jid, inc in list(self.open.items()):
            reason = ""
            if inc.identified_at is not None and now - inc.identified_at >= self.cfg.stop_after_identify_sec:
                reason = "identified"
            elif now - last_seen.get(jid, inc.started) >= self.cfg.journey_exit_sec:
                reason = "left"
            elif now - inc.started >= self.cfg.incident_hard_cap_sec:
                reason = "hard_cap"
            if reason:
                inc.ended, inc.end_reason = now, reason
                del self.open[jid]
                self.closed.append(inc)
                done.append(inc)
        return done
