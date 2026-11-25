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
import time
import uuid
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

    def __init__(self, cfg: IdentityConfig, link_cameras: bool = True) -> None:
        self.cfg = cfg
        self.link_cameras = link_cameras  # False: a journey never leaves its camera track
        self._next = 1
        self.journeys: Dict[int, Journey] = {}

    def observe(self, camera: str, track_id: int, emb: np.ndarray, now: float) -> int:
        e = normalise(emb)
        for j in self.journeys.values():  # same camera track continues its journey
            if j.tracks.get(camera) == track_id and now - j.last_seen <= self.cfg.journey_gap_sec:
                self._touch(j, camera, track_id, e, now)
                return j.journey_id
        best, best_s = None, self.cfg.reid_threshold
        for j in (self.journeys.values() if self.link_cameras else ()):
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
    uid: str = field(default_factory=lambda: str(uuid.uuid4()))
    wall_start: float = 0.0
    wall_identified: Optional[float] = None
    wall_end: Optional[float] = None
    match_score: float = 0.0
    sightings: Dict[str, List[float]] = field(default_factory=dict)  # camera -> [first, last] wall seconds
    clip_rel: str = ""
    finalised: bool = False  # the combined clip has been joined (or failed); safe to store

    def to_dict(self) -> dict:
        return {"id": self.uid, "employee_id": self.employee_id, "match_score": round(self.match_score, 3),
                "started_at": self.wall_start, "identified_at": self.wall_identified, "ended_at": self.wall_end,
                "end_reason": self.end_reason, "cameras": list(self.cameras), "clip_rel": self.clip_rel,
                "sightings": [{"camera_id": c, "first_seen": v[0], "last_seen": v[1]} for c, v in self.sightings.items()]}


class IncidentManager:
    """One open incident per journey. Violation opens one; a later violation after close opens a new one."""

    def __init__(self, cfg: IdentityConfig, wall=time.time) -> None:
        self.cfg = cfg
        self._wall = wall
        self._next = 1
        self.open: Dict[int, Incident] = {}
        self.closed: List[Incident] = []

    def violation(self, journey_id: int, camera: str, now: float) -> Tuple[Incident, bool]:
        inc = self.open.get(journey_id)
        created = inc is None
        if created:
            inc = Incident(self._next, journey_id, now, wall_start=self._wall())
            self._next += 1
            self.open[journey_id] = inc
        self._touch(inc, camera)
        return inc, created

    def _touch(self, inc: Incident, camera: str) -> None:
        w = self._wall()
        if camera not in inc.cameras:
            inc.cameras.append(camera)
            inc.sightings[camera] = [w, w]
        else:
            inc.sightings[camera][1] = w

    def identified(self, journey_id: int, employee_id: str, now: float) -> None:
        inc = self.open.get(journey_id)
        if inc and inc.identified_at is None:
            inc.employee_id, inc.identified_at = employee_id, now
            inc.wall_identified = self._wall()

    def seen_on(self, journey_id: int, camera: str) -> None:
        inc = self.open.get(journey_id)
        if inc:
            self._touch(inc, camera)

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
                inc.ended, inc.end_reason, inc.wall_end = now, reason, self._wall()
                del self.open[jid]
                self.closed.append(inc)
                done.append(inc)
        return done


def appearance_embedding(bgr: np.ndarray) -> np.ndarray:
    """Clothing-colour descriptor: hue/saturation histograms of the upper and lower body.
    Cheap, licence-free, and only good enough to link a person between cameras inside a short window
    when clothing differs. It is NOT biometric identification and is never used to name anyone."""
    import cv2
    h, w = bgr.shape[:2]
    if h < 8 or w < 4:
        return np.zeros(64, np.float32)
    hsv = cv2.cvtColor(bgr[:, int(w * 0.15):int(w * 0.85)], cv2.COLOR_BGR2HSV)
    parts = []
    for a, b in ((0.15, 0.5), (0.5, 0.95)):
        roi = hsv[int(h * a):int(h * b)]
        hist = cv2.calcHist([roi], [0, 1], None, [8, 4], [0, 180, 0, 256]).flatten().astype(np.float32)
        parts.append(hist / (hist.sum() + 1e-6))
    return normalise(np.concatenate(parts))


@dataclass
class Identity:
    journey_id: int
    employee_id: Optional[str] = None
    score: float = 0.0


class IdentityCoordinator:
    """Shared by all camera pipelines of one site. Does nothing while both switches are off."""

    def __init__(self, flags: "IdentityFlags", gallery: Gallery, engine, cfg: Optional[IdentityConfig] = None) -> None:
        self.cfg = cfg or IdentityConfig()
        self.flags, self.gallery, self.engine = flags, gallery, engine
        self._linkers = {True: JourneyLinker(self.cfg, True), False: JourneyLinker(self.cfg, False)}
        self.incidents = IncidentManager(self.cfg)
        self._who: Dict[int, Identity] = {}
        self._last_face_try: Dict[Tuple[str, int], float] = {}
        self.on_close: List = []     # callbacks(incident) run when an incident ends
        self.pending: List[Incident] = []  # closed incidents waiting for edged to store them

    @property
    def active(self) -> bool:
        return self.flags.face_matching or self.flags.cross_camera_linking

    def _linker(self) -> JourneyLinker:
        return self._linkers[self.flags.cross_camera_linking]

    def observe(self, camera: str, track_id: int, crop_bgr: np.ndarray, now: float,
                face_every_sec: float = 1.0) -> Optional[Identity]:
        if not self.active or crop_bgr is None or crop_bgr.size == 0:
            return None
        lk = self._linker()
        jid = lk.observe(camera, track_id, appearance_embedding(crop_bgr), now)
        who = self._who.setdefault(jid, Identity(jid))
        self.incidents.seen_on(jid, camera)
        if (self.flags.face_matching and who.employee_id is None and self.engine is not None
                and self.engine.available and len(self.gallery)
                and now - self._last_face_try.get((camera, track_id), -1e9) >= face_every_sec):
            self._last_face_try[(camera, track_id)] = now
            head = crop_bgr[: max(int(crop_bgr.shape[0] * 0.45), 1)]
            for f in self.engine.analyse(head):
                if f.ok and f.embedding is not None:
                    m = self.gallery.match(f.embedding, self.cfg)
                    if m:
                        who.employee_id, who.score = m
                        self.incidents.identified(jid, m[0], now)
                        inc = self.incidents.open.get(jid)
                        if inc:
                            inc.match_score = m[1]
                        break
        return who

    def violation(self, camera: str, track_id: int, now: float):
        """Opens (or extends) the incident of this person's journey. None while the switches are off."""
        if not self.active:
            return None
        for lk in (self._linker(),):
            for j in lk.journeys.values():
                if j.tracks.get(camera) == track_id:
                    inc, created = self.incidents.violation(j.journey_id, camera, now)
                    who = self._who.get(j.journey_id)
                    if who and who.employee_id:
                        inc.match_score = who.score
                    if who and who.employee_id:  # already known before the violation: the 10 s clock starts now
                        self.incidents.identified(j.journey_id, who.employee_id, now)
                    return inc, created
        return None

    def tick(self, now: float) -> List[Incident]:
        if not self.active:
            return []
        lk = self._linker()
        last = {j.journey_id: j.last_seen for j in lk.journeys.values()}
        done = self.incidents.tick(now, last)
        lk.expire(now)
        for inc in done:
            for cb in self.on_close:
                try:
                    cb(inc)
                except Exception:
                    pass
            self.pending.append(inc)
        del self.pending[:-200]  # never grow without bound if edged is away
        return done

    def take_finalised(self) -> List[Incident]:
        return [i for i in self.pending if i.finalised]

    def ack(self, uids) -> None:
        keep = set(uids)
        self.pending = [i for i in self.pending if i.uid not in keep]

    def open_incident(self, journey_id: int) -> Optional[Incident]:
        return self.incidents.open.get(journey_id)

    def reset(self) -> None:
        """Called when a switch changes: forget journeys and identities (no biometric state lingers)."""
        self._linkers = {True: JourneyLinker(self.cfg, True), False: JourneyLinker(self.cfg, False)}
        self._who.clear()
        self._last_face_try.clear()
