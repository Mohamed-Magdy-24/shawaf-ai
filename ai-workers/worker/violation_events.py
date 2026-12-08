import logging
import os
from pathlib import Path
from typing import Optional

import numpy as np

from worker.config import WorkerConfig
from worker.evidence_recorder import EvidenceRecorder
from worker.grpc_client import (
    EdgeIngestionClient,
    create_intrusion_event_request,
    create_ppe_violation_event_request,
)
from worker.inference import ONNXDetector
from worker.person_identity import PersonIdentity
from worker.ppe_detector import PPEViolation
from worker.zone_presence import ZonePresence

logger = logging.getLogger(__name__)


class ViolationEvents:
    """
    Builds and emits intrusion and PPE violation events for one camera:
    the two-phase event request (a first request mints the event id the
    evidence path is named after), the evidence snapshot, the identity
    lead, the reliable gRPC submission, and the evidence clip.

    Extracted from CameraPipeline (pipeline decomposition); request
    fields, logging and submission behaviour are unchanged.
    """

    def __init__(
        self,
        camera_id: str,
        config: WorkerConfig,
        detector: ONNXDetector,
        grpc_client: Optional[EdgeIngestionClient],
        evidence: EvidenceRecorder,
        person_identity: PersonIdentity,
        zone_presence: ZonePresence,
    ):
        self.camera_id = camera_id
        self.config = config
        self.detector = detector
        self.grpc_client = grpc_client
        self.evidence = evidence
        self.person_identity = person_identity
        self.zone_presence = zone_presence

    def _model(self):
        active_model_id = Path(self.config.model_path).stem if self.config.model_path else ""
        active_model_version = getattr(self.detector, "model_version", "") or ""
        return active_model_id, active_model_version

    def emit_intrusion(self, frame: np.ndarray, intruders, timestamp_ms: int, now_mono: float) -> str:
        """Emits one intrusion event for the evaluated intruders and returns its event id."""
        fh, fw = frame.shape[:2]
        active_model_id, active_model_version = self._model()
        temp_req = create_intrusion_event_request(
            site_id=self.config.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_presence.zone_id,
            intruders=intruders,
            snapshot_rel_path="",
            occurred_at_ms=timestamp_ms,
            model_id=active_model_id,
            model_version=active_model_version
        )
        event_id = temp_req.event_id
        rel_path = self.evidence.relative_path(event_id)

        # Persist evidence snapshot
        self.evidence.save_snapshot(frame, rel_path, intruders, polygon=self.zone_presence.pixel_zone(fw, fh))

        req = create_intrusion_event_request(
            site_id=self.config.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_presence.zone_id,
            intruders=intruders,
            snapshot_rel_path=rel_path,
            occurred_at_ms=timestamp_ms,
            event_id=event_id,
            advisory=self.config.shadow_mode,
            model_id=active_model_id,
            model_version=active_model_version
        )

        lead_id, lead_score = self.person_identity.lead_for(intruders)
        if lead_id:
            req.employee_id = lead_id
            req.identity_score = lead_score
        if self.grpc_client:
            try:
                self.grpc_client.submit_event_reliable(req)
                logger.info("Submitted intrusion alert [%s] for zone %s", event_id, self.zone_presence.zone_id)
            except Exception as e:
                logger.error("Failed to transmit intrusion event: %s", e)

        if event_id:
            clip_rel = os.path.splitext(rel_path)[0] + ".mp4"
            self.evidence.start_clip(clip_rel, now_mono)
            self.evidence.register_violation_segment(
                self.person_identity.book.coordinator, self.person_identity.book.who, intruders, clip_rel)
        return event_id

    def emit_ppe(self, frame: np.ndarray, violation: PPEViolation, timestamp_ms: int, now_mono: float) -> str:
        """Emits one PPE violation event and returns its event id."""
        v = violation
        active_model_id, active_model_version = self._model()
        temp_req = create_ppe_violation_event_request(
            site_id=self.config.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_presence.zone_id,
            violation=v,
            snapshot_rel_path="",
            occurred_at_ms=timestamp_ms,
            model_id=active_model_id,
            model_version=active_model_version
        )
        event_id = temp_req.event_id
        rel_path = self.evidence.relative_path(event_id)

        # Persist evidence snapshot
        all_dets = [v.person] + v.associated_equipment
        self.evidence.save_snapshot(frame, rel_path, all_dets)

        req = create_ppe_violation_event_request(
            site_id=self.config.site_id,
            camera_id=self.camera_id,
            zone_id=self.zone_presence.zone_id,
            violation=v,
            snapshot_rel_path=rel_path,
            occurred_at_ms=timestamp_ms,
            event_id=event_id,
            advisory=self.config.shadow_mode,
            model_id=active_model_id,
            model_version=active_model_version
        )

        lead_id, lead_score = self.person_identity.lead_for([v.person])
        if lead_id:
            req.employee_id = lead_id
            req.identity_score = lead_score
        if self.grpc_client:
            try:
                self.grpc_client.submit_event_reliable(req)
                logger.info("Submitted PPE alert [%s] type=%s", event_id, v.violation_type)
            except Exception as e:
                logger.error("Failed to transmit PPE event: %s", e)

        # A short video clip next to the snapshot (same path, .mp4), like intrusion evidence.
        # One recorder: when a clip is already running this violation is covered by it.
        if event_id:
            self.evidence.start_ppe_clip(os.path.splitext(rel_path)[0] + ".mp4", now_mono)
        return event_id
