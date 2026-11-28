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
import base64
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
    journey_gap_sec: float = field(default_factory=lambda: _f("JOURNEY_GAP_SEC", 600.0))
    journey_exit_sec: float = field(default_factory=lambda: _f("JOURNEY_EXIT_SEC", 30.0))
    stop_after_identify_sec: float = field(default_factory=lambda: _f("INCIDENT_STOP_AFTER_ID_SEC", 10.0))
    incident_hard_cap_sec: float = field(default_factory=lambda: _f("INCIDENT_HARD_CAP_SEC", 3600.0))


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
        gone = [j for j in self.journeys.values() if now - j.last_seen > self.cfg.journey_gap_sec]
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
    identity_photo: bytes = b""  # JPEG of the head crop that matched. Sent to edged, which keeps it only as ciphertext.
    late: bool = False  # identified after the safety stop; reported again so edged can update the stored incident

    def to_dict(self) -> dict:
        return {"id": self.uid, "employee_id": self.employee_id, "match_score": round(self.match_score, 3),
                "started_at": self.wall_start, "identified_at": self.wall_identified, "ended_at": self.wall_end,
                "end_reason": self.end_reason, "cameras": list(self.cameras), "clip_rel": self.clip_rel,
                "sightings": [{"camera_id": c, "first_seen": v[0], "last_seen": v[1]} for c, v in self.sightings.items()],
                "late_identification": self.late,
                "identity_photo": base64.b64encode(self.identity_photo).decode() if self.identity_photo else ""}


class IncidentManager:
    """One open incident per journey. Violation opens one; a later violation after close opens a new one."""

    def __init__(self, cfg: IdentityConfig, wall=time.time) -> None:
        self.cfg = cfg
        self._wall = wall
        self._next = 1
        self.open: Dict[int, Incident] = {}
        self.closed: List[Incident] = []
        self.watching: Dict[int, Incident] = {}  # stopped by the safety cap while unidentified; still watched for a match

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

    def identified(self, journey_id: int, employee_id: str, now: float) -> Optional[Incident]:
        """Marks the open incident identified. Returns the incident when it was a capped one that is
        now identified late (the caller reports it again); None otherwise."""
        inc = self.open.get(journey_id)
        if inc and inc.identified_at is None:
            inc.employee_id, inc.identified_at = employee_id, now
            inc.wall_identified = self._wall()
            return None
        late = self.watching.pop(journey_id, None)
        if late is not None and late.employee_id is None:
            late.employee_id, late.identified_at, late.wall_identified = employee_id, now, self._wall()
            late.late, late.finalised = True, True
            return late
        return None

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
            elif now - last_seen.get(jid, inc.started) >= self.cfg.journey_gap_sec:
                # Unseen on every camera for the whole match window: they are gone. Until then the
                # incident stays open so the person can be picked up again on the next camera.
                reason = "left"
            elif now - inc.started >= self.cfg.incident_hard_cap_sec:
                reason = "hard_cap"
            if reason:
                inc.ended, inc.end_reason, inc.wall_end = now, reason, self._wall()
                del self.open[jid]
                if reason == "hard_cap" and inc.employee_id is None:
                    self.watching[jid] = inc  # keep watching: the match window may still end in an identification
                self.closed.append(inc)
                done.append(inc)
        for jid in [j for j in self.watching if j not in last_seen]:
            del self.watching[jid]  # the person left the match window: a later sighting is a new identity
        return done


def appearance_embedding(bgr: np.ndarray) -> np.ndarray:
    """Clothing-colour descriptor (kept for callers that want the colour adapter directly)."""
    from worker.appearance import ColourEmbedder
    return ColourEmbedder().embed(bgr)


@dataclass
class Identity:
    journey_id: int
    employee_id: Optional[str] = None
    score: float = 0.0
    photo: bytes = b""


class IdentityCoordinator:
    """Shared by all camera pipelines of one site. Does nothing while both switches are off."""

    def __init__(self, flags: "IdentityFlags", gallery: Gallery, engine, cfg: Optional[IdentityConfig] = None,
                 embedder=None) -> None:
        from worker.appearance import ColourEmbedder
        self.embedder = embedder or ColourEmbedder()
        self.cfg = cfg or IdentityConfig()
        if cfg is None and "REID_THRESHOLD" not in os.environ:
            self.cfg.reid_threshold = self.embedder.default_threshold  # each adapter has its own calibrated score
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
        jid = lk.observe(camera, track_id, self.embedder.embed(crop_bgr), now)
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
                        who.photo = self._encode_photo(head)
                        late = self.incidents.identified(jid, m[0], now)
                        inc = self.incidents.open.get(jid)
                        if inc:
                            inc.match_score = m[1]
                            inc.identity_photo = who.photo
                        if late is not None:
                            late.match_score, late.identity_photo = m[1], who.photo
                            self.pending.append(late)
                        break
        return who

    @staticmethod
    def _encode_photo(head_bgr: np.ndarray) -> bytes:
        import cv2
        ok, buf = cv2.imencode(".jpg", head_bgr, [int(cv2.IMWRITE_JPEG_QUALITY), 90])
        return bytes(buf) if ok else b""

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
                        inc.identity_photo = inc.identity_photo or who.photo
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

    def set_match_window(self, seconds: float) -> None:
        """How long after leaving a camera a person can still be matched on another (a Settings value)."""
        self.cfg.journey_gap_sec = float(seconds)

    def reset(self) -> None:
        """Called when a switch changes: forget journeys and identities (no biometric state lingers)."""
        self._linkers = {True: JourneyLinker(self.cfg, True), False: JourneyLinker(self.cfg, False)}
        self._who.clear()
        self._last_face_try.clear()
