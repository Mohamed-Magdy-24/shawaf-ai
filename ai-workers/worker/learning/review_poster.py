"""Deliver queued review items to edged: the learning producer's outbox.

The governed self-learning loop (design doc s.6) queues detections the
model was unsure about, plus a random spot-check sample of the ones it was
sure about, for operator review. Those items belong in
``learning_review_items`` (migration 00034). The backend's other learning
routes are the operator-facing read/decision pair
(``GET /api/v1/learning/review-queue``, ``POST .../{id}/decision``,
``GET .../{id}/snapshot``, ``GET /api/v1/learning/model-status``); review
items travel their own edge route behind ``workerAuthMiddleware`` (PR #30)
— a review item is not a violation event, so it is not stuffed into
``/api/v1/edge/events`` either.

This module is the transport boundary, built exactly like the counting
core's delivery arm (:mod:`worker.counting.snapshot_poster`) and aimed at
that endpoint's contract:

    POST /api/v1/edge/learning-review-items
    Authorization: Bearer <worker shared secret>   (workerAuthMiddleware)
    Body: one review item, exactly the fields of build_payload().
    Store: INSERT into learning_review_items ON CONFLICT (id) DO NOTHING
           — the worker supplies the item id, so a retry is a no-op.
    Answer: 200 {"stored": true}.

Delivery can still fail (edged down, worker restarting), so custody
matters as much as transport. Every accepted item is first written to a durable
spool (one JSON file per item under ``spool_dir``); the in-memory queue is
only a view over the spool. A worker restart reloads whatever is still
spooled, a failed send keeps its file, and only an acknowledged item's
file is deleted. The spool is capped (oldest dropped, logged) so an
unreachable edged can never fill the disk. Delivery itself runs on the
shared spool transport (worker/spool_poster.py): submit() never posts
inline — it originally flushed synchronously on the detection path,
with retries and backoff sleeps, one of the frame-loop stalls the
security pass (PR #33) documented — a background flusher delivers
instead, and explicit flush() calls remain for shutdown. When the poster is not
configured at all (no edged address / token / site) it still spools when
a spool dir is set: custody is taken by the spool and a later, configured
process sharing the directory delivers. With neither transport nor
spool, submit() returns False and the item is dropped — logged, never
fatal: nothing here raises into the detection loop.

Payload validation mirrors migration 00034's columns and CHECKs plus the
snapshot handler's containment rule (the stored path must resolve inside
the item's tenant folder, i.e. start with ``<site_id>/``), so an item the
backend would refuse is dropped at the source instead of poisoning the
spool.
"""

import logging
import math
import os
import time
import uuid
from datetime import datetime, timezone
from typing import Callable, Optional, Union

from worker.spool_poster import SpoolPoster

log = logging.getLogger(__name__)

#: The ingestion path, registered in the backend behind
#: ``workerAuthMiddleware`` (PR #30).
REVIEW_PATH = "/api/v1/edge/learning-review-items"

#: The two reasons migration 00034 allows in learning_review_items.reason.
REASONS = ("low_confidence", "spot_check")

# Column widths and CHECK bounds from migration 00034.
MAX_CAMERA_ID_LEN = 100
MAX_CAMERA_NAME_LEN = 200
MAX_CLASS_LEN = 100
MAX_CANDIDATES = 128


def format_rfc3339(moment: datetime) -> str:
    """Format an aware datetime as a UTC RFC3339 string (``...Z``).

    Same format as the counting poster's, so every edge payload the
    worker sends timestamps identically. Naive datetimes are refused.
    """
    if moment.tzinfo is None or moment.tzinfo.utcoffset(moment) is None:
        raise ValueError("timestamps must be timezone-aware datetimes")
    return moment.astimezone(timezone.utc).isoformat().replace("+00:00", "Z")


def build_payload(item, site_id: str) -> dict:
    """The exact JSON body of the ingestion contract.

    ``item`` is a :class:`worker.learning.review_producer.ReviewItem`
    (duck-typed: anything with the same attributes). No extra fields —
    the backend's strict decoders reject unknown keys.
    """
    return {
        "id": item.id,
        "site_id": site_id,
        "camera_id": item.camera_id,
        "camera_name": item.camera_name,
        "predicted_class": item.predicted_class,
        "confidence": round(float(item.confidence), 4),
        "reason": item.reason,
        "snapshot_path": item.snapshot_path,
        "candidate_classes": list(item.candidate_classes),
        "detected_at": format_rfc3339(item.detected_at),
    }


def _is_uuid(value: object) -> bool:
    try:
        uuid.UUID(str(value))
        return True
    except (ValueError, AttributeError, TypeError):
        return False


def _clean_text(value: object, max_len: int) -> bool:
    return (
        isinstance(value, str)
        and 0 < len(value) <= max_len
        and all(ord(ch) >= 0x20 and ord(ch) != 0x7F for ch in value)
    )


def validate_payload(payload: dict) -> Optional[str]:
    """Mirror of migration 00034's constraints on learning_review_items.

    Returns None when the item would be storable, else the reason it
    would be refused — the caller drops and logs instead of spooling an
    item that can only ever earn a 400.
    """
    if not _is_uuid(payload.get("id")):
        return "id is not a UUID"
    if not _is_uuid(payload.get("site_id")):
        return "site_id is not a UUID"
    camera_id = payload.get("camera_id")
    if not isinstance(camera_id, str) or len(camera_id) > MAX_CAMERA_ID_LEN:
        return f"camera_id must be a string of at most {MAX_CAMERA_ID_LEN} chars"
    camera_name = payload.get("camera_name")
    if not isinstance(camera_name, str) or len(camera_name) > MAX_CAMERA_NAME_LEN:
        return f"camera_name must be a string of at most {MAX_CAMERA_NAME_LEN} chars"
    if not _clean_text(payload.get("predicted_class"), MAX_CLASS_LEN):
        return "predicted_class is empty, too long, or has control characters"
    confidence = payload.get("confidence")
    if isinstance(confidence, bool) or not isinstance(confidence, (int, float)):
        return "confidence must be a number"
    if not math.isfinite(float(confidence)) or not 0.0 <= float(confidence) <= 1.0:
        return "confidence must be within [0, 1] (migration 00034 CHECK)"
    if payload.get("reason") not in REASONS:
        return f"reason must be one of {REASONS}"
    snapshot_path = payload.get("snapshot_path")
    if not isinstance(snapshot_path, str):
        return "snapshot_path must be a string"
    if snapshot_path:
        # The backend snapshot handler serves the path from inside the
        # item's tenant folder only; anything else is a 404 there, so it
        # is refused here instead.
        if snapshot_path.startswith("/") or "\\" in snapshot_path:
            return "snapshot_path must be a relative evidence path"
        if ".." in snapshot_path.split("/"):
            return "snapshot_path must not contain '..'"
        if not snapshot_path.startswith(str(payload.get("site_id")) + "/"):
            return "snapshot_path must live under the item's site folder"
    candidates = payload.get("candidate_classes")
    if not isinstance(candidates, list):
        return "candidate_classes must be a list"
    if len(candidates) > MAX_CANDIDATES:
        return f"candidate_classes has more than {MAX_CANDIDATES} entries"
    for name in candidates:
        if not _clean_text(name, MAX_CLASS_LEN):
            return f"candidate class is invalid: {name!r}"
    try:
        stamp = datetime.fromisoformat(str(payload["detected_at"]).replace("Z", "+00:00"))
        if stamp.tzinfo is None:
            return "detected_at must carry a timezone"
    except (KeyError, ValueError):
        return "detected_at is not an RFC3339 timestamp"
    return None


class LearningReviewPoster(SpoolPoster):
    """Spools review items durably and posts them to edged when it can.

    ``site_id`` may be a string or a zero-arg callable returning one —
    the site is only known once edged starts the first camera, the same
    reason ``ZoneActivityReporter`` and ``ProductionSnapshotPoster``
    accept a callable. ``post`` is injectable for tests; in production it
    is ``worker.edge_http.http_post`` (imported lazily by the base, so
    importing this module never requires the worker's HTTP arm).

    Custody is the shared spool discipline (worker/spool_poster.py) with
    one local policy: while the poster is not configured (no edged
    address / token / site) custody is spool-only — items are not also
    held in the memory queue (``queue_while_disabled = False``), so a
    disabled poster reports ``pending == 0`` and the spool is the whole
    backlog, exactly as this poster behaved before it was re-based.
    """

    path = REVIEW_PATH
    kind = "learning review item"
    queue_while_disabled = False

    def __init__(
        self,
        base_url: str,
        token: str,
        site_id: Union[str, Callable[[], str]],
        spool_dir: str = "",
        post=None,
        max_queue: int = 256,
        max_spool: int = 2000,
        attempts: int = 3,
        backoff_base_sec: float = 0.25,
        backoff_cap_sec: float = 30.0,
        sleep: Callable[[float], None] = time.sleep,
        flush_interval_sec: float = 5.0,
        autostart: bool = True,
    ) -> None:
        super().__init__(
            base_url,
            token,
            site_id,
            spool_dir=spool_dir,
            post=post,
            max_queue=max_queue,
            max_spool=max_spool,
            attempts=attempts,
            backoff_base_sec=backoff_base_sec,
            backoff_cap_sec=backoff_cap_sec,
            flush_interval_sec=flush_interval_sec,
            sleep=sleep,
            autostart=autostart,
        )

    # -- spool hooks ------------------------------------------------------

    def _build_payload(self, item, site_id: str) -> dict:
        return build_payload(item, site_id)

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return validate_payload(payload)

    def _payload_key(self, payload: dict) -> str:
        return str(payload.get("id") or "")

    def _spool_stamp(self, payload: dict) -> str:
        # detected_at leads the spool filename, so files sort oldest-first.
        return str(payload.get("detected_at", "")).replace(":", "").replace("-", "")


def poster_from_config(config, base_url: Optional[str] = None, **kwargs) -> LearningReviewPoster:
    """Build a poster from a WorkerConfig — the pipeline's one-line wiring.

    The HTTP base comes from ``EDGED_HTTP_ADDR`` (or ``base_url`` when a
    caller already resolved it), the token and site id from the config,
    and the spool directory from ``learning_spool_dir`` — defaulting to a
    ``learning-spool`` directory beside the evidence snapshots, so the
    outbox lives with the worker's other durable state.
    """
    base = base_url if base_url is not None else os.getenv("EDGED_HTTP_ADDR", "")
    spool_dir = kwargs.pop("spool_dir", None)
    if spool_dir is None:
        spool_dir = getattr(config, "learning_spool_dir", "") or ""
        if not spool_dir:
            snapshots = getattr(config, "snapshot_base_dir", "")
            if snapshots:
                spool_dir = os.path.join(os.path.dirname(os.path.abspath(snapshots)), "learning-spool")
    max_spool = kwargs.pop("max_spool", None)
    if max_spool is None:
        max_spool = int(getattr(config, "learning_spool_max_items", 2000))
    return LearningReviewPoster(
        base,
        config.shared_secret_token,
        lambda: config.site_id,
        spool_dir=spool_dir,
        max_spool=max_spool,
        **kwargs,
    )
