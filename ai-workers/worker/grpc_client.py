import collections
import sys
import threading
import uuid
import time
import logging
from pathlib import Path
from typing import List, Optional, Tuple

import grpc

# Ensure worker/pb is in python path
_pb_dir = str(Path(__file__).resolve().parent / "pb")
if _pb_dir not in sys.path:
    sys.path.insert(0, _pb_dir)

from surveillance.v1 import events_pb2, events_pb2_grpc
from worker.inference import Detection
from worker.ppe_detector import PPEViolation
from worker.decoder import CameraStreamHealthData

logger = logging.getLogger(__name__)

class EdgeIngestionClient:
    """
    gRPC Client for EdgeIngestionService per ADR-012.
    Dispatches lightweight event metadata and telemetry to Go edged daemon.
    Zero raw frames sent across gRPC boundary.
    """

    def __init__(self, target: str, shared_secret_token: str = ""):
        self.target = target
        self.shared_secret_token = shared_secret_token
        self._pending = collections.deque()
        self._pending_cv = threading.Condition()
        self._sender = None
        self._closing = False
        self.channel: Optional[grpc.Channel] = None
        self.stub: Optional[events_pb2_grpc.EdgeIngestionServiceStub] = None
        self._connect()

    def _connect(self):
        """Establishes gRPC insecure channel with keepalive options."""
        options = [
            ('grpc.max_receive_message_length', 16 * 1024 * 1024),
            ('grpc.max_send_message_length', 16 * 1024 * 1024),
            ('grpc.keepalive_time_ms', 10000),
            ('grpc.keepalive_timeout_ms', 5000),
            ('grpc.keepalive_permit_without_calls', True),
        ]
        self.channel = grpc.insecure_channel(self.target, options=options)
        self.stub = events_pb2_grpc.EdgeIngestionServiceStub(self.channel)
        logger.info("Connected gRPC EdgeIngestionClient to %s", self.target)

    def _get_metadata(self) -> List[Tuple[str, str]]:
        metadata = []
        if self.shared_secret_token:
            metadata.append(('authorization', f"Bearer {self.shared_secret_token}"))
            metadata.append(('x-shared-secret', self.shared_secret_token))
        return metadata

    def submit_event(self, request: events_pb2.SubmitEventRequest, timeout: float = 5.0) -> events_pb2.SubmitEventResponse:
        """Transmits an AI detection event to Go edged daemon."""
        if not self.stub:
            raise RuntimeError("gRPC client is not initialized.")
        try:
            response = self.stub.SubmitEvent(
                request,
                metadata=self._get_metadata(),
                timeout=timeout
            )
            return response
        except grpc.RpcError as e:
            logger.error("gRPC SubmitEvent RPC failed [%s]: %s", e.code(), e.details())
            raise

    def send_heartbeat(
        self,
        worker_id: str,
        site_id: str,
        streams: List[CameraStreamHealthData],
        timeout: float = 3.0
    ) -> bool:
        """Sends periodic heartbeat with camera stream health telemetry."""
        if not self.stub:
            return False

        camera_stream_msgs = []
        for s in streams:
            camera_stream_msgs.append(
                events_pb2.CameraStreamHealth(
                    camera_id=s.camera_id,
                    online=s.online,
                    fps_decoded=s.fps_decoded,
                    dropped_frames=s.dropped_frames,
                    last_frame_utc_ms=s.last_frame_utc_ms
                )
            )

        req = events_pb2.HeartbeatRequest(
            worker_id=worker_id,
            site_id=site_id,
            timestamp_utc_ms=int(time.time() * 1000),
            camera_streams=camera_stream_msgs
        )

        try:
            resp = self.stub.SendHeartbeat(
                req,
                metadata=self._get_metadata(),
                timeout=timeout
            )
            return resp.ok
        except grpc.RpcError as e:
            logger.warning("Heartbeat transmission failed [%s]: %s", e.code(), e.details())
            return False

    # ---- reliable delivery -------------------------------------------------------------
    # An alert must survive a short edged restart or network blip. Events are queued and sent
    # from one background thread with backoff. Event ids are deterministic, so a retry after a
    # lost response is deduplicated by the server.
    _RETRYABLE = (grpc.StatusCode.UNAVAILABLE, grpc.StatusCode.DEADLINE_EXCEEDED, grpc.StatusCode.INTERNAL,
                  grpc.StatusCode.RESOURCE_EXHAUSTED)
    MAX_PENDING_EVENTS = 1000
    # How many times the head event may make edged answer INTERNAL before it
    # is dropped as poisoned (see _send_loop). Only INTERNAL counts: the other
    # retryable codes blame the server or the network, not the event.
    MAX_HEAD_ATTEMPTS = 10

    def submit_event_reliable(self, request) -> None:
        """Queues the event for delivery and returns at once (never blocks the frame loop)."""
        with self._pending_cv:
            if len(self._pending) >= self.MAX_PENDING_EVENTS:
                dropped = self._pending.popleft()
                logger.error("Event queue full (%d): dropping oldest event %s", self.MAX_PENDING_EVENTS, dropped.event_id)
            self._pending.append(request)
            if self._sender is None or not self._sender.is_alive():
                self._sender = threading.Thread(target=self._send_loop, name="event-sender", daemon=True)
                self._sender.start()
            self._pending_cv.notify()

    def pending_event_count(self) -> int:
        with self._pending_cv:
            return len(self._pending)

    def _send_loop(self):
        failures = 0
        head_id = None
        head_attempts = 0
        while True:
            with self._pending_cv:
                while not self._pending and not self._closing:
                    self._pending_cv.wait(timeout=1.0)
                if self._closing:
                    return
                request = self._pending.popleft()
            if request.event_id != head_id:
                head_id, head_attempts = request.event_id, 0
            try:
                resp = self.submit_event(request)
                failures = 0
                head_id, head_attempts = None, 0
                if not resp.accepted and not resp.duplicate:
                    logger.error("Event %s rejected by edged: %s", request.event_id, resp.status_message)
                else:
                    logger.info("Event %s delivered to edged: accepted=%s duplicate=%s (queue=%d)",
                                request.event_id, resp.accepted, resp.duplicate, self.pending_event_count())
            except grpc.RpcError as e:
                if e.code() in self._RETRYABLE:
                    failures += 1
                    if failures % 3 == 0:
                        self._reconnect()
                    if e.code() == grpc.StatusCode.INTERNAL:
                        # INTERNAL is edged choking on this event, not an
                        # outage: the same payload will fail forever, and
                        # retrying it would starve every event queued
                        # behind it. After MAX_HEAD_ATTEMPTS it is dropped
                        # like a permanent refusal. The other retryable
                        # codes never count towards the drop — a good event
                        # must survive a long outage in the queue.
                        head_attempts += 1
                        if head_attempts >= self.MAX_HEAD_ATTEMPTS:
                            logger.error("Event %s dropped after %d attempts: edged answered INTERNAL every time "
                                         "(last: %s); a permanently failing event must not starve the queue",
                                         request.event_id, head_attempts, e.details())
                            head_id, head_attempts = None, 0
                            continue
                    with self._pending_cv:
                        if len(self._pending) >= self.MAX_PENDING_EVENTS:
                            logger.error("Event queue full (%d): dropping oldest event %s", self.MAX_PENDING_EVENTS, request.event_id)
                        else:
                            self._pending.appendleft(request)
                        self._pending_cv.wait(timeout=min(30.0, 0.5 * (2 ** min(failures, 6))))
                else:
                    logger.error("Event %s dropped, edged refused it permanently [%s]", request.event_id, e.code())
                    head_id, head_attempts = None, 0
            except Exception:
                logger.exception("Event %s dropped after unexpected sender error", request.event_id)
                head_id, head_attempts = None, 0

    def _reconnect(self):
        """Rebuilds the channel so a DNS change after an edged restart is picked up at once."""
        old = self.channel
        try:
            self._connect()
            logger.warning("Re-created gRPC channel to %s after repeated delivery failures", self.target)
        finally:
            if old:
                try:
                    old.close()
                except Exception:
                    pass

    def close(self):
        with self._pending_cv:
            self._closing = True
            self._pending_cv.notify_all()
        if self.channel:
            self.channel.close()
            self.channel = None
            self.stub = None

def build_bounding_boxes(detections: List[Detection]) -> List[events_pb2.BoundingBox]:
    """Converts internal Detection list to protobuf BoundingBox list."""
    bboxes = []
    for d in detections:
        bboxes.append(
            events_pb2.BoundingBox(
                x1=float(d.x1),
                y1=float(d.y1),
                x2=float(d.x2),
                y2=float(d.y2),
                label=d.label,
                confidence=float(d.confidence),
                track_id=int(d.track_id)
            )
        )
    return bboxes

def create_intrusion_event_request(
    site_id: str,
    camera_id: str,
    zone_id: str,
    intruders: List[Detection],
    snapshot_rel_path: str,
    occurred_at_ms: Optional[int] = None,
    event_id: Optional[str] = None,
    advisory: bool = False,
    model_id: str = "",
    model_version: str = ""
) -> events_pb2.SubmitEventRequest:
    """Builds a validated SubmitEventRequest for restricted zone breach (FR-AI-001)."""
    now_ms = occurred_at_ms or int(time.time() * 1000)
    # Generate deterministic UUIDv5 idempotency key if not provided
    if not event_id:
        key_name = f"{site_id}:{camera_id}:{zone_id}:{now_ms}"
        event_id = str(uuid.uuid5(uuid.NAMESPACE_DNS, key_name))

    max_conf = max((d.confidence for d in intruders), default=0.90)

    return events_pb2.SubmitEventRequest(
        schema_version="1.0.0",
        event_id=event_id,
        site_id=site_id,
        camera_id=camera_id,
        zone_id=zone_id,
        event_type="restricted_zone.entry.detected",
        severity="CRITICAL",
        occurred_at_utc_ms=now_ms,
        received_at_utc_ms=now_ms,
        model_id=model_id,
        model_version=model_version,
        rule_id="FR-AI-001",
        rule_version="1.0.0",
        confidence=float(max_conf),
        bboxes=build_bounding_boxes(intruders),
        snapshot_rel_path=snapshot_rel_path,
        subject_status="ADVISORY_PENDING_REVIEW" if advisory else "UNKNOWN_PERSON"
    )

def create_ppe_violation_event_request(
    site_id: str,
    camera_id: str,
    zone_id: str,
    violation: PPEViolation,
    snapshot_rel_path: str,
    occurred_at_ms: Optional[int] = None,
    event_id: Optional[str] = None,
    advisory: bool = False,
    model_id: str = "",
    model_version: str = ""
) -> events_pb2.SubmitEventRequest:
    """Builds a validated SubmitEventRequest for PPE violation (FR-AI-002)."""
    now_ms = occurred_at_ms or int(time.time() * 1000)
    if not event_id:
        key_name = f"{site_id}:{camera_id}:{zone_id}:{violation.violation_type}:{now_ms}"
        event_id = str(uuid.uuid5(uuid.NAMESPACE_DNS, key_name))

    all_dets = [violation.person] + violation.associated_equipment

    return events_pb2.SubmitEventRequest(
        schema_version="1.0.0",
        event_id=event_id,
        site_id=site_id,
        camera_id=camera_id,
        zone_id=zone_id,
        event_type=f"safety.{violation.violation_type}",
        severity="WARNING",
        occurred_at_utc_ms=now_ms,
        received_at_utc_ms=now_ms,
        model_id=model_id,
        model_version=model_version,
        rule_id="FR-AI-002",
        rule_version="1.0.0",
        confidence=float(violation.person.confidence),
        bboxes=build_bounding_boxes(all_dets),
        snapshot_rel_path=snapshot_rel_path,
        subject_status="ADVISORY_PENDING_REVIEW" if advisory else "UNKNOWN_PERSON"
    )
