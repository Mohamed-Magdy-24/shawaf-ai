import time
from typing import List, Optional, Tuple

import numpy as np

from worker.clip_recorder import ClipRecorder
from worker.config import WorkerConfig
from worker.incident_clip import IncidentClips
from worker.rules import generate_relative_snapshot_path, save_evidence_snapshot


class EvidenceRecorder:
    """
    Evidence capture for one camera: the clip recorder, incident-clip
    following, and evidence snapshot persistence.

    Extracted from CameraPipeline (pipeline decomposition): the pipeline
    decides *when* evidence is taken; this collaborator owns *how* — the
    recorder, the clip-until deadlines, and the snapshot paths. Behaviour
    is unchanged from the in-pipeline original.
    """

    def __init__(self, camera_id: str, config: WorkerConfig, incident_clips: Optional[IncidentClips] = None):
        self.camera_id = camera_id
        self.config = config
        self.incident_clips = incident_clips
        self.clips = ClipRecorder(
            base_dir=config.snapshot_base_dir,
            ffmpeg_bin=config.ffmpeg_bin,
            pre_roll_sec=config.clip_pre_roll_sec,
            max_sec=config.clip_max_sec,
            fps=config.clip_fps,
            retention_days=config.clip_retention_days,
        )
        self._incident_open_until = 0.0
        self._ppe_clip_until = 0.0  # keep a helmet/vest clip recording until this monotonic time

    @property
    def recording(self) -> bool:
        return self.clips.recording

    def feed(self, frame: np.ndarray, now_mono: float) -> None:
        self.clips.feed(frame, now_mono)

    def start_clip(self, rel_path: str, now_mono: float) -> None:
        self.clips.start(rel_path, now_mono)

    def start_ppe_clip(self, rel_path: str, now_mono: float) -> None:
        """Starts the helmet/vest evidence clip unless one is already running
        (a running clip already covers this violation), and keeps it
        recording for ten seconds past the violation."""
        if not self.clips.recording:
            self.clips.start(rel_path, now_mono)
            self._ppe_clip_until = now_mono + 10.0

    def tick_intrusion(self, now_mono: float, occupied: bool) -> None:
        """The clip tick that runs on the intrusion cadence: a clip keeps
        recording while the zone is occupied or an incident/PPE clip
        deadline is still open."""
        if self.clips.recording:
            self.clips.tick(now_mono, occupied or now_mono < self._incident_open_until or now_mono < self._ppe_clip_until)

    def housekeep(self, now_mono: float, occupied) -> None:
        """Helmet and vest clips end on their own (the intrusion tick only
        runs while intrusion is sampled). `occupied` is a callable taking
        now_mono, consulted only when a clip is actually recording past its
        PPE deadline — the same short-circuit as the original."""
        if self.clips.recording and now_mono >= self._ppe_clip_until and not occupied(now_mono) and now_mono >= self._incident_open_until:
            self.clips.tick(now_mono, False)

    def follow_incident(self, identity, journey_id: int, now: float) -> None:
        """While the followed person's incident is open, this camera records a segment of it."""
        inc = identity.open_incident(journey_id)
        if inc is None or self.incident_clips is None:
            return
        self._incident_open_until = now + 2.0
        if not self.clips.recording:
            rel = self.incident_clips.segment_rel(self.config.site_id, inc.uid, self.camera_id,
                                                  self.incident_clips.count(inc.uid, self.camera_id))
            self.clips.start(rel, time.monotonic())
            self.incident_clips.add(inc.uid, self.camera_id, rel)

    def register_violation_segment(self, identity, who: dict, dets, clip_rel: str) -> None:
        """Links a violation clip to the open incident of any matched person in it."""
        if identity is None or not identity.active or self.incident_clips is None:
            return
        for d in dets:
            w = who.get(int(getattr(d, "track_id", -1)))
            inc = identity.open_incident(w.journey_id) if w else None
            if inc:
                self.incident_clips.add(inc.uid, self.camera_id, clip_rel)
                self._incident_open_until = time.monotonic() + 2.0

    def relative_path(self, name: str) -> str:
        return generate_relative_snapshot_path(self.config.site_id, name)

    def save_snapshot(self, frame: np.ndarray, rel_path: str, detections, polygon: Optional[List[Tuple[float, float]]] = None) -> None:
        save_evidence_snapshot(
            image_bgr=frame,
            base_dir=self.config.snapshot_base_dir,
            rel_path=rel_path,
            detections=detections,
            polygon=polygon
        )

    def save_review_snapshot(self, item_id: str, detection, frame) -> str:
        """Persist the frame a queued review item refers to, exactly like
        violation evidence: an annotated JPEG at the evidence-root-relative
        path the item's snapshot_path names (the backend snapshot handler
        serves it from inside the site's tenant folder)."""
        rel_path = generate_relative_snapshot_path(self.config.site_id, item_id)
        save_evidence_snapshot(
            image_bgr=frame,
            base_dir=self.config.snapshot_base_dir,
            rel_path=rel_path,
            detections=[detection]
        )
        return rel_path

    def finish(self) -> None:
        self.clips.finish()

    def wait(self, timeout: float) -> None:
        self.clips.wait(timeout)
