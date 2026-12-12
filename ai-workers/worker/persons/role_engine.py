"""Role-rule runtime: identify on candidate, shadow, then enforce (slices 2-3).

ROLE_BASED_RULES spec s.3.2 inverts today's order — detect candidate
-> identify -> evaluate role x zone -> emit / suppress / alert. This
module is that runtime; ``worker.persons.roles`` is the pure decision
half it calls. The relayed mode decides what an outcome does
(spec s.3.5): **off** is inert, **shadow** counts would-be outcomes
as aggregates and emits nothing, **enforce** emits role-rule
violations (with the s.3.4 snapshot) and posts unknown-person
alerts to the resolution queue. Mode transitions are honoured on
the next candidate after a relay sync — enforce only ever runs
while the held document literally says "enforce" and
``ROLE_RULES_ENABLED`` is on; dropping back to shadow/off stops
emission immediately, with no retroactive anything (spec s.3.3).

Discipline, inherited from attribution:

- **Episode-scoped identification.** Face matching runs once per
  candidate episode (zone entry / PPE candidate), on the frame that
  produced the candidate, quality-gated, with bystander exclusion —
  a face counts only inside the candidate person's box. Identity is
  cached per (camera, track) for the episode; a person crossing
  three zones costs one identification. Never per frame.
- **Unknown is an alert, never a violation** (Magdy's decision,
  spec s.1.4). ``not_enrolled`` (usable face, no match) always
  counts as a would-be alert; ``not_identifiable`` (no usable face,
  or an ambiguous match) retries on later frames within the episode
  (bounded), is counter-only in routine zones, alerts in
  elevated/critical zones, and merges repeats from the same camera
  + zone inside a rolling window. Critical (restricted zone) alerts
  are never merged away.
- **Never raises into the frame loop.** Every public method is
  fail-soft; a role-engine failure must not stop detection or the
  legacy violation path, which keeps running untouched beside it.
- **Off means off.** With ``ROLE_RULES_ENABLED`` unset, or the
  relayed mode "off", or no face models installed, every observe
  call returns before touching the image — zero cost, legacy
  behaviour byte-for-byte.
"""

import hashlib
import json
import logging
import os
import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from typing import Callable, Dict, Iterable, List, Optional, Tuple

import numpy as np

from worker.persons.face_embedder import FaceEmbedder, best_face_embedding
from worker.persons.poster import format_rfc3339
from worker.persons.quality import FaceQuality
from worker.persons.registry import IdentityMatch
from worker.persons.dwell import DwellRoleVerdict
from worker.persons.dwell_engine import DwellRoleMixin
from worker.persons.roles import (
    Evaluation,
    PpeObservation,
    evaluate,
    evaluate_dwell,
)
from worker.spool_poster import SpoolPoster

log = logging.getLogger(__name__)

UNKNOWN_ALERT_PATH = "/api/v1/edge/unknown-alerts"
SHADOW_COUNTER_PATH = "/api/v1/edge/role-rule-shadow"
# Role-rule violations post to the HTTP event ingestion, not gRPC:
# the merged slice-1 backend accepts the s.3.4 snapshot fields
# (person_business_id, role_id, role_name, rule_code,
# identity_status, visit_id, rules_version) on this JSON shape,
# while the gRPC proto carries none of them. Legacy intrusion/PPE
# emission keeps its gRPC path untouched.
ROLE_VIOLATION_PATH = "/api/v1/edge/events"

MAX_EPISODE_KEY_LEN = 200
MAX_ZONE_ID_LEN = 100
MAX_ZONE_NAME_LEN = 200
# Zone types the merged slice-1 backend accepts on an unknown alert
# (ports.RoleZoneTypes); anything else is a 400 there, so the
# validator drops it at the source instead of wedging the spool.
ALERT_ZONE_TYPES = (
    "smoking_allowed", "smoking_forbidden", "restricted_entry",
    "ppe_required", "vehicle_only", "pedestrian_walkway",
    "loitering_watch",
)
MAX_CAMERA_ID_LEN = 100


# -- Records ------------------------------------------------------------------


@dataclass(frozen=True)
class UnknownAlertRecord:
    """One unknown-person alert (spec s.3.6), ready for the poster.

    ``episode_key`` is the ingestion idempotency key: re-sightings
    and retries upsert the same queue item instead of duplicating
    it. PPE observations ride along as context for Magdy, never as
    violations. Evidence references come from the existing
    snapshot/clip path via the pipeline-registered saver.
    ``face_embedding`` is the worker-computed embedding of the
    evidence face (the backend has no face model): it is sealed
    server-side and transferred to the visit/enrollment on
    resolution, then cleared — never served to operators.
    ``identified_later`` cancels the pending alert instead of
    upserting: the edge recognised the person after alerting.
    """

    episode_key: str
    camera_id: str
    zone_id: str
    zone_name: str
    zone_type: str
    severity: str
    identity_status: str  # "not_enrolled" | "not_identifiable"
    first_seen_at: datetime
    last_seen_at: datetime
    sighting_count: int = 1
    missing_mask: Optional[bool] = None
    missing_hairnet: Optional[bool] = None
    evidence_photo_ref: str = ""
    evidence_clip_ref: str = ""
    rules_version: str = ""
    camera_name: str = ""
    face_embedding: Optional[Tuple[float, ...]] = None
    identified_later: bool = False


def build_unknown_alert_payload(record: UnknownAlertRecord, site_id: str) -> dict:
    payload = {
        "site_id": site_id,
        "episode_key": record.episode_key,
        "camera_id": record.camera_id,
        "zone_id": record.zone_id,
        "zone_name": record.zone_name,
        "zone_type": record.zone_type,
        "severity": record.severity,
        "identity_status": record.identity_status,
        "ppe_observations": {
            "missing_mask": record.missing_mask,
            "missing_hairnet": record.missing_hairnet,
        },
        "snapshot_path": record.evidence_photo_ref,
        "clip_path": record.evidence_clip_ref,
        "first_seen_at": format_rfc3339(record.first_seen_at),
        "last_seen_at": format_rfc3339(record.last_seen_at),
        "sighting_count": record.sighting_count,
        "rules_version": record.rules_version,
        "camera_name": record.camera_name,
    }
    if record.face_embedding:
        payload["face_embedding"] = [float(v) for v in record.face_embedding]
    if record.identified_later:
        payload["identified_later"] = True
    return payload


def validate_unknown_alert_payload(payload: dict) -> Optional[str]:
    """Mirror the backend's constraints so an undeliverable alert is
    dropped at the source instead of wedging the spool."""
    if not payload.get("site_id"):
        return "site_id is required"
    key = payload.get("episode_key") or ""
    if not key or len(key) > MAX_EPISODE_KEY_LEN:
        return "episode_key is required and bounded"
    if payload.get("severity") not in ("routine", "elevated", "critical"):
        return "severity is not a known level"
    if payload.get("identity_status") not in ("not_enrolled", "not_identifiable"):
        return "identity_status is not a known cause"
    if len(payload.get("camera_id") or "") > MAX_CAMERA_ID_LEN:
        return "camera_id too long"
    if len(payload.get("zone_id") or "") > MAX_ZONE_ID_LEN:
        return "zone_id too long"
    if len(payload.get("zone_name") or "") > MAX_ZONE_NAME_LEN:
        return "zone_name too long"
    if len(payload.get("camera_name") or "") > MAX_ZONE_NAME_LEN:
        return "camera_name too long"
    embedding = payload.get("face_embedding")
    if embedding is not None and (
        not isinstance(embedding, list) or not embedding
        or len(embedding) > 4096
        or not all(isinstance(v, (int, float)) and v == v
                   and abs(v) != float("inf") for v in embedding)
    ):
        return "face_embedding is not a bounded finite vector"
    zone_type = payload.get("zone_type") or ""
    if zone_type and zone_type not in ALERT_ZONE_TYPES:
        return "zone_type is not a known type"
    return None


class UnknownAlertPoster(SpoolPoster):
    """Delivers unknown alerts to ``POST /api/v1/edge/unknown-alerts``.

    Upsert by episode key, so the spool discipline is "replace": a
    re-sighting's newer payload (last-seen, sighting count, better
    evidence) supersedes the queued one. Built in slice 2, first
    *used* by enforce (slice 3) — shadow creates no queue items.
    """

    path = UNKNOWN_ALERT_PATH
    kind = "unknown alert"
    on_duplicate = "replace"

    def _build_payload(self, record, site_id: str) -> dict:
        return build_unknown_alert_payload(record, site_id)

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return validate_unknown_alert_payload(payload)

    def _payload_key(self, payload: dict) -> str:
        return str(payload.get("episode_key") or "")

    def _spool_stamp(self, payload: dict) -> str:
        stamp = str(payload.get("first_seen_at") or "")
        return stamp.replace(":", "").replace("-", "")



@dataclass(frozen=True)
class RoleViolationRecord:
    """One role-rule violation (spec s.3.4), ready for the poster.

    Identity is known at emission, so the record carries the person
    business id (or visit id) plus the decision-time snapshot —
    role id/name, rule code, zone, rules version — that keeps
    reports truthful after roles or rules change. ``event_id`` is
    deterministic per (episode, rule code): a spool retry after a
    lost response deduplicates server-side instead of accusing
    twice.
    """

    event_id: str
    camera_id: str
    zone_id: str
    zone_name: str
    rule_code: str
    occurred_at: datetime
    role_id: str = ""
    role_name: str = ""
    person_business_id: str = ""
    person_match_confidence: float = 0.0
    visit_id: str = ""
    rules_version: str = ""
    snapshot_path: str = ""
    clip_path: str = ""
    bbox: Tuple[float, float, float, float] = ()
    confidence: float = 0.9


#: Rule code -> (event_type, severity) on the ingestion wire. The
#: backend stores event_type/severity as the violation's kind and
#: urgency; rule_code carries the matrix fact. Access into a denied
#: zone is critical like the legacy restricted-entry event; PPE
#: misses are warnings like the legacy PPE events.
ROLE_VIOLATION_WIRE = {
    "zone_access_denied": ("role.zone_access_denied", "CRITICAL"),
    "ppe_mask_missing": ("role.ppe_mask_missing", "WARNING"),
    "ppe_hairnet_missing": ("role.ppe_hairnet_missing", "WARNING"),
    "dwell_over_limit": ("role.dwell_over_limit", "WARNING"),
}


def build_role_violation_payload(record: RoleViolationRecord, site_id: str) -> dict:
    event_type, severity = ROLE_VIOLATION_WIRE.get(
        record.rule_code, ("role.rule_violation", "WARNING"))
    payload = {
        "event_id": record.event_id,
        "site_id": site_id,
        "camera_id": record.camera_id,
        "zone_id": record.zone_id,
        "event_type": event_type,
        "severity": severity,
        "occurred_at": format_rfc3339(record.occurred_at),
        "rule_id": "ROLE-RULES",
        "rule_version": record.rules_version,
        "confidence": float(record.confidence),
        "snapshot_rel_path": record.snapshot_path,
        "subject_status": "IDENTIFIED" if record.person_business_id else "VISITOR",
        "person_business_id": record.person_business_id,
        "person_match_confidence": float(record.person_match_confidence),
        "role_id": record.role_id,
        "role_name": record.role_name,
        "rule_code": record.rule_code,
        "identity_status": "identified",
        "visit_id": record.visit_id,
        "rules_version": record.rules_version,
        "payload": {
            "zone_name": record.zone_name,
            "clip_path": record.clip_path,
        },
    }
    if record.bbox:
        payload["bbox"] = [float(v) for v in record.bbox]
    return payload


def validate_role_violation_payload(payload: dict) -> Optional[str]:
    """Mirror backend ingestion validation (application.validateEvent)
    so an undeliverable violation drops at the source, not the spool."""
    if not payload.get("site_id"):
        return "site_id is required"
    if payload.get("rule_code") not in ROLE_VIOLATION_WIRE:
        return "rule_code is not a known code"
    if payload.get("severity") not in ("INFO", "WARNING", "CRITICAL",
                                       "CRITICAL_FIRE"):
        return "severity is not a known level"
    for field_name, cap in (("event_id", 64), ("camera_id", 100),
                            ("zone_id", 100), ("snapshot_rel_path", 255),
                            ("person_business_id", 100), ("role_id", 64),
                            ("role_name", 100), ("visit_id", 64),
                            ("rules_version", 128)):
        if len(payload.get(field_name) or "") > cap:
            return field_name + " too long"
    confidence = payload.get("confidence")
    if not isinstance(confidence, (int, float)) or not 0 <= confidence <= 1:
        return "confidence out of range"
    match = payload.get("person_match_confidence")
    if not isinstance(match, (int, float)) or not 0 <= match <= 1:
        return "person_match_confidence out of range"
    return None


class RoleViolationPoster(SpoolPoster):
    """Delivers role-rule violations to ``POST /api/v1/edge/events``.

    Spool discipline is the poster's default: the deterministic
    event id makes retries idempotent server-side, and a queued
    violation survives an edged restart exactly like the other
    persons posters.
    """

    path = ROLE_VIOLATION_PATH
    kind = "role-rule violation"

    def _build_payload(self, record, site_id: str) -> dict:
        return build_role_violation_payload(record, site_id)

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return validate_role_violation_payload(payload)

    def _payload_key(self, payload: dict) -> str:
        return str(payload.get("event_id") or "")

    def _spool_stamp(self, payload: dict) -> str:
        stamp = str(payload.get("occurred_at") or "")
        return stamp.replace(":", "").replace("-", "")


@dataclass(frozen=True)
class ShadowCounterReport:
    """One aggregate shadow report: counts only, never snapshots.

    Shadow must not become a shadow violation or alert store
    (spec s.5.1), so the wire carries tallies keyed by
    (outcome, rule_code, role_name, severity, identity_status) —
    nothing that identifies a person. Internal kinds are richer
    than the merged backend's three outcomes; translation happens
    in :func:`build_shadow_counter_payload`.
    """

    id: str
    window_start: datetime
    window_end: datetime
    counts: Tuple[dict, ...]
    rules_version: str = ""


#: Internal counter kind -> merged slice-1 backend outcome. The
#: backend accepts exactly would_violate / suppressed /
#: unknown_alert (DisallowUnknownFields, unknown outcome = 400).
#: Merged and counter-only unknowns are still unknown-person
#: occurrences, so they count as unknown_alert (severity + cause
#: preserved). role_unknown means evaluation was suppressed because
#: the person's role is not in the held document — counted as
#: suppressed with identity_status "identified" and no role name,
#: so the misconfiguration stays visible in the summary.
SHADOW_OUTCOME_BY_KIND = {
    "would_be_violation": "would_violate",
    "suppression": "suppressed",
    "unknown_alert": "unknown_alert",
    "unknown_alert_merged": "unknown_alert",
    "unknown_counter_only": "unknown_alert",
    "role_unknown": "suppressed",
}

MAX_SHADOW_COUNTERS = 256


def build_shadow_counter_payload(record: ShadowCounterReport, site_id: str) -> dict:
    """The merged backend shape: {site_id, at, counters[]}.

    ``at`` is the window end; the backend buckets counters by hour
    and offers no idempotency key, so an ambiguous spool retry can
    double-count a window — acceptable for a shadow preview, and
    the reason the spool key below is a content hash (a re-submit
    of the same report replaces, never duplicates, in the queue).
    Internal kinds that map to one outcome are summed per
    (outcome, rule_code, role_name, severity, identity_status).
    """
    merged: Dict[Tuple[str, str, str, str, str], int] = {}
    for entry in record.counts:
        outcome = SHADOW_OUTCOME_BY_KIND.get(entry.get("kind") or "")
        if outcome is None:
            log.warning("shadow counter kind dropped, no backend outcome: %r",
                        entry.get("kind"))
            continue
        key = (outcome, entry.get("rule_code") or "",
               entry.get("role_name") or "", entry.get("severity") or "",
               entry.get("identity_status") or "")
        merged[key] = merged.get(key, 0) + int(entry.get("count") or 0)
    return {
        "site_id": site_id,
        "at": format_rfc3339(record.window_end),
        "counters": [
            {
                "outcome": outcome,
                "rule_code": rule_code,
                "role_name": role_name,
                "identity_status": identity_status,
                "severity": severity,
                "count": count,
            }
            for (outcome, rule_code, role_name, severity, identity_status), count
            in sorted(merged.items()) if count >= 1
        ],
    }


def validate_shadow_counter_payload(payload: dict) -> Optional[str]:
    if not payload.get("site_id"):
        return "site_id is required"
    counters = payload.get("counters")
    if not isinstance(counters, list) or not counters:
        return "counters must be a non-empty list"
    if len(counters) > MAX_SHADOW_COUNTERS:
        return "counters exceeds the backend cap"
    for entry in counters:
        if entry.get("outcome") not in ("would_violate", "suppressed",
                                         "unknown_alert"):
            return "counter outcome is not a known outcome"
        if not isinstance(entry.get("count"), int) or entry["count"] < 1:
            return "counter count must be positive"
    return None


class ShadowCounterPoster(SpoolPoster):
    """Delivers shadow aggregates to ``POST /api/v1/edge/role-rule-shadow``."""

    path = SHADOW_COUNTER_PATH
    kind = "role-rule shadow counters"

    def _build_payload(self, record, site_id: str) -> dict:
        return build_shadow_counter_payload(record, site_id)

    def _validate_payload(self, payload: dict) -> Optional[str]:
        return validate_shadow_counter_payload(payload)

    def _payload_key(self, payload: dict) -> str:
        # No backend idempotency key; hash the content so a re-submit
        # of the same window replaces in the queue instead of doubling.
        canonical = json.dumps(payload, sort_keys=True, separators=(",", ":"))
        return hashlib.sha256(canonical.encode("utf-8")).hexdigest()

    def _spool_stamp(self, payload: dict) -> str:
        stamp = str(payload.get("at") or "")
        return stamp.replace(":", "").replace("-", "")


class ShadowCounters:
    """Thread-safe tallies for the shadow preview (spec s.3.5).

    Kinds: ``would_be_violation`` (per rule code), ``suppression``
    (a candidate the legacy path would have emitted that the matrix
    clears), ``unknown_alert`` (per severity + cause), and
    ``unknown_counter_only`` (routine-zone not_identifiable, counted
    but never queued), ``unknown_alert_merged`` and ``role_unknown``.
    Role names ride along (the backend summary keys on them); person
    ids never do.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._counts: Dict[Tuple[str, str, str, str, str], int] = {}
        self._window_start = datetime.now(timezone.utc)

    def increment(
        self,
        kind: str,
        rule_code: str = "",
        role_name: str = "",
        severity: str = "",
        identity_status: str = "",
    ) -> None:
        key = (kind, rule_code, role_name, severity, identity_status)
        with self._lock:
            self._counts[key] = self._counts.get(key, 0) + 1

    def snapshot(self) -> List[dict]:
        with self._lock:
            return [
                {
                    "kind": kind,
                    "rule_code": rule_code,
                    "role_name": role_name,
                    "severity": severity,
                    "identity_status": identity_status,
                    "count": count,
                }
                for (kind, rule_code, role_name, severity, identity_status), count
                in sorted(self._counts.items())
            ]

    def drain(self, window_end: datetime) -> Optional[ShadowCounterReport]:
        """Take the current tallies as one report and reset the window."""
        with self._lock:
            if not self._counts:
                self._window_start = window_end
                return None
            counts = tuple(
                {
                    "kind": kind,
                    "rule_code": rule_code,
                    "role_name": role_name,
                    "severity": severity,
                    "identity_status": identity_status,
                    "count": count,
                }
                for (kind, rule_code, role_name, severity, identity_status), count
                in sorted(self._counts.items())
            )
            report = ShadowCounterReport(
                id=str(uuid.uuid4()),
                window_start=self._window_start,
                window_end=window_end,
                counts=counts,
            )
            self._counts = {}
            self._window_start = window_end
            return report


# -- Engine -------------------------------------------------------------------


@dataclass
class _Episode:
    """One (camera, track, zone) candidate episode."""

    camera_id: str
    track_id: int
    zone_id: str
    zone_name: str
    zone_type: str
    first_seen_mono: float
    last_seen_mono: float
    first_seen_at: datetime
    last_seen_at: datetime
    identity: Optional[IdentityMatch] = None
    identity_status: str = ""  # "" until attempted; then a cause or "identified"
    identify_attempts: int = 0
    alert_key: str = ""
    alert_counted: bool = False
    sighting_count: int = 1
    exited_mono: Optional[float] = None
    evaluated_codes: set = field(default_factory=set)
    ppe: PpeObservation = field(default_factory=PpeObservation)
    # Enforce bookkeeping (slice 3). ``face_embedding`` is the best
    # usable face seen this episode (unknown-alert resolution);
    # ``alert_posted``/``alert_final_posted`` track queue delivery;
    # ``ppe_streaks`` is the per-dimension confirmation vote;
    # ``evidence`` caches the saved snapshot/clip for this episode.
    face_embedding: Optional[Tuple[float, ...]] = None
    alert_posted: bool = False
    alert_final_posted: bool = False
    alert_last_post_mono: float = 0.0
    ppe_streaks: Dict[str, int] = field(default_factory=dict)
    evidence: Tuple[str, str] = ("", "")


def _box_of(detection) -> Optional[Tuple[float, float, float, float]]:
    try:
        return (
            float(detection.x1), float(detection.y1),
            float(detection.x2), float(detection.y2),
        )
    except AttributeError:
        try:
            x1, y1, x2, y2 = detection
            return float(x1), float(y1), float(x2), float(y2)
        except (TypeError, ValueError):
            return None


class RoleRuleEngine(DwellRoleMixin):
    """Identify-on-candidate + evaluate + count (shadow) / emit (enforce).

    One instance per worker, shared by every camera pipeline (the
    registry and matrix are per-site). ``registry`` is the
    :class:`worker.persons.registry.PersonRegistry` the cache
    maintains; ``embedder`` the shared face embedder. Posters may be
    None (counters then stay in memory; enforce outcomes are logged
    and dropped — a deployment without posters must not accuse
    silently into the void, so emission without a poster is a loud
    log line, never a stored record).

    Evidence: pipelines register a per-camera saver
    (:meth:`register_evidence_saver`) that persists the snapshot +
    clip through the existing evidence path and returns their
    relative paths. Without a saver, records post with empty
    evidence paths rather than not posting at all.
    """

    def __init__(
        self,
        registry,
        embedder: FaceEmbedder,
        quality: Optional[FaceQuality] = None,
        enabled: bool = False,
        counters: Optional[ShadowCounters] = None,
        counter_poster=None,
        alert_poster=None,
        violation_poster=None,
        max_identify_attempts: int = 3,
        episode_gap_sec: float = 30.0,
        unknown_merge_window_sec: float = 1800.0,
        shadow_post_sec: float = 60.0,
        ppe_confirm_samples: int = 3,
    ) -> None:
        self._registry = registry
        self._embedder = embedder
        self._quality = quality or FaceQuality()
        self._enabled = bool(enabled)
        self.counters = counters or ShadowCounters()
        self._counter_poster = counter_poster
        self._alert_poster = alert_poster
        self._violation_poster = violation_poster
        self._ppe_confirm = max(1, int(ppe_confirm_samples))
        self._max_attempts = max(1, int(max_identify_attempts))
        self._episode_gap = float(episode_gap_sec)
        self._merge_window = float(unknown_merge_window_sec)
        self._shadow_post_sec = float(shadow_post_sec)
        self._lock = threading.Lock()
        self._episodes: Dict[Tuple[str, int, str], _Episode] = {}
        # (camera, zone) -> (alert_key, last_mono) for not_identifiable
        # merge-window reuse (spec s.3.6 anti-spam).
        self._merge_keys: Dict[Tuple[str, str], Tuple[str, float]] = {}
        # (door_id, track_id) -> dwell-entry episode (slice 6). Door
        # ids are site-unique in the floor plan, so no camera key.
        self._dwell_episodes: Dict[Tuple[str, int], _Episode] = {}
        # Cross-camera dedup (spec s.3.3): one violation per person
        # per zone per rule per continuous episode, whichever camera
        # saw the entry. Key -> last-seen mono; entries expire with
        # the episode gap. Unknown alerts dedupe the same way by
        # face embedding when one is usable.
        self._emitted: Dict[Tuple[str, str, str], float] = {}
        self._unknown_faces: List[Tuple[Tuple[float, ...], str, float]] = []
        self._evidence_savers: Dict[str, Callable] = {}
        self._last_mode = "off"
        # Actions collected under the lock, executed after it is
        # released (evidence IO + poster submits never block other
        # cameras' candidates). Only touched with the lock held.
        self._pending_actions: List[Callable[[], None]] = []
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None

    # -- state ------------------------------------------------------------

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def mode(self) -> str:
        if not self._enabled or self._registry is None:
            return "off"
        return self._registry.role_document.mode

    @property
    def enforcing(self) -> bool:
        """True only while the held document says enforce (spec s.3.5).

        The pipeline consults this to suppress the legacy intrusion
        emission the role path now owns; shadow/off leave legacy
        behaviour byte-for-byte.
        """
        return self.active and self.mode == "enforce"

    @property
    def active(self) -> bool:
        """True when a candidate could be evaluated right now."""
        return (
            self._enabled
            and self._registry is not None
            and self._embedder is not None
            and self._embedder.available
            and self.mode in ("shadow", "enforce")
        )

    def _observe_active(self) -> bool:
        """Gate + mode-transition bookkeeping for every observe call."""
        if not self.active:
            if self._last_mode != "off":
                log.info("role rules mode %s -> off/inactive", self._last_mode)
                self._last_mode = "off"
            return False
        mode = self.mode
        if mode != self._last_mode:
            # Transitions apply from the next candidate (spec s.3.3:
            # no retroactive violations, no retroactive alerts).
            log.info("role rules mode %s -> %s", self._last_mode, mode)
            self._last_mode = mode
        return True

    def register_evidence_saver(self, camera_id: str, saver: Callable) -> None:
        """Register one camera's evidence saver.

        ``saver(name, frame, detection, now_mono)`` persists the
        snapshot + clip and returns ``(snapshot_rel, clip_rel)``.
        Called outside the engine lock; must not raise (the engine
        also guards it).
        """
        with self._lock:
            self._evidence_savers[camera_id] = saver

    def _queue_action(self, action: Callable[[], None]) -> None:
        self._pending_actions.append(action)

    def _run_pending_actions(self) -> None:
        actions, self._pending_actions = self._pending_actions, []
        for action in actions:
            try:
                action()
            except Exception as exc:
                log.error("role-rule emission action failed: %s", exc)

    # -- identification -----------------------------------------------------

    def _identify(self, episode: _Episode, frame, box) -> None:
        """One identification attempt on the candidate frame. Never raises."""
        episode.identify_attempts += 1
        try:
            if frame is None or box is None:
                episode.identity_status = "not_identifiable"
                return
            x1, y1, x2, y2 = box
            candidates = [
                cand for cand in self._embedder.faces(frame)
                if x1 <= cand.center[0] <= x2 and y1 <= cand.center[1] <= y2
            ]
            chosen = best_face_embedding(candidates, self._quality) if candidates else None
            if chosen is None:
                # No face, or none clears the quality gate: possibly an
                # enrolled employee the camera cannot see well enough.
                episode.identity_status = "not_identifiable"
                return
            embedding, _face = chosen
            episode.face_embedding = tuple(float(v) for v in embedding)
            match, ambiguous = self._registry.match_identity(
                embedding, now=episode.last_seen_at
            )
            if match is not None:
                episode.identity = match
                episode.identity_status = "identified"
            elif ambiguous:
                # A usable face that names nobody safely is treated as
                # not identifiable, not as a stranger (anti-spam).
                episode.identity_status = "not_identifiable"
            else:
                episode.identity_status = "not_enrolled"
        except Exception as exc:
            log.error("role-rule identification failed: %s", exc)
            episode.identity_status = "not_identifiable"

    # -- candidate handling ---------------------------------------------------

    def _episode_for(
        self, camera_id, track_id, zone_id, zone_name, zone_type, wall_now, now_mono
    ) -> _Episode:
        key = (camera_id, int(track_id), zone_id)
        episode = self._episodes.get(key)
        if episode is not None and (
            episode.exited_mono is not None
            and now_mono - episode.exited_mono > self._episode_gap
        ):
            episode = None  # a new continuous episode (spec s.3.3)
        if episode is None:
            episode = _Episode(
                camera_id=camera_id,
                track_id=int(track_id),
                zone_id=zone_id,
                zone_name=zone_name,
                zone_type=zone_type,
                first_seen_mono=now_mono,
                last_seen_mono=now_mono,
                first_seen_at=wall_now,
                last_seen_at=wall_now,
            )
            self._episodes[key] = episode
        else:
            episode.last_seen_mono = now_mono
            episode.last_seen_at = wall_now
            episode.exited_mono = None
        return episode

    # -- unknown handling ---------------------------------------------------

    def _unknown_alert_key(self, episode: _Episode, severity: str,
                           now_mono: float) -> Tuple[str, bool]:
        """The episode's alert key + whether it merges into an earlier one.

        Anti-spam (spec s.3.6): repeated not_identifiable episodes
        from the same camera + zone inside the merge window reuse
        one key; critical never merges. Cross-camera: an unknown
        whose usable face matches a recent unknown alert's face
        (same worker, any camera) reuses that alert's key — one
        queue item per unknown person per continuous episode.
        """
        cause = episode.identity_status
        if cause == "not_enrolled" and episode.face_embedding:
            threshold = float(getattr(self._registry, "match_threshold", 0.35))
            for embedding, key, seen_mono in self._unknown_faces:
                if now_mono - seen_mono > self._merge_window:
                    continue
                if len(embedding) != len(episode.face_embedding):
                    continue
                similarity = float(np.dot(
                    np.asarray(embedding, dtype=np.float64),
                    np.asarray(episode.face_embedding, dtype=np.float64),
                ))
                if similarity >= threshold:
                    return key, True
        if cause == "not_identifiable" and severity != "critical":
            merge_key = (episode.camera_id, episode.zone_id)
            held = self._merge_keys.get(merge_key)
            if held is not None and now_mono - held[1] <= self._merge_window:
                self._merge_keys[merge_key] = (held[0], now_mono)
                return held[0], True
            key = self._new_alert_key(episode)
            self._merge_keys[merge_key] = (key, now_mono)
            return key, False
        return self._new_alert_key(episode), False

    def _alert_record(self, episode: _Episode, severity: str,
                      evidence: Tuple[str, str]) -> UnknownAlertRecord:
        return UnknownAlertRecord(
            episode_key=episode.alert_key,
            camera_id=episode.camera_id,
            zone_id=episode.zone_id,
            zone_name=episode.zone_name,
            zone_type=episode.zone_type,
            severity=severity,
            identity_status=episode.identity_status,
            first_seen_at=episode.first_seen_at,
            last_seen_at=episode.last_seen_at,
            sighting_count=episode.sighting_count,
            missing_mask=episode.ppe.missing_mask,
            missing_hairnet=episode.ppe.missing_hairnet,
            evidence_photo_ref=evidence[0],
            evidence_clip_ref=evidence[1],
            rules_version=self._registry.version if self._registry else "",
            face_embedding=episode.face_embedding,
        )

    def _post_alert(self, episode: _Episode, severity: str, frame,
                    detection, now_mono: float, final: bool = False) -> None:
        """Queue one alert upsert (evidence + poster run post-lock)."""
        saver = self._evidence_savers.get(episode.camera_id)
        cached = episode.evidence
        record = self._alert_record(episode, severity, cached)
        poster = self._alert_poster

        def action() -> None:
            evidence = cached
            if saver is not None and frame is not None and not evidence[0]:
                name = "unknown-" + hashlib.sha256(
                    record.episode_key.encode("utf-8")).hexdigest()[:24]
                try:
                    evidence = saver(name, frame, detection, now_mono)
                    episode.evidence = evidence
                except Exception as exc:
                    log.error("unknown-alert evidence save failed: %s", exc)
                    evidence = ("", "")
            if poster is None:
                log.warning(
                    "enforce: unknown alert %s not posted (no poster)",
                    record.episode_key)
                return
            poster.submit(UnknownAlertRecord(
                **{**record.__dict__,
                   "evidence_photo_ref": evidence[0],
                   "evidence_clip_ref": evidence[1]}))

        self._queue_action(action)
        episode.alert_posted = True
        episode.alert_last_post_mono = now_mono
        if final:
            episode.alert_final_posted = True

    def _handle_unknown(self, episode: _Episode, now_mono: float,
                        frame=None, detection=None) -> None:
        """One unknown episode: shadow-count it, or alert in enforce.

        Exactly once per episode for the first outcome; re-sightings
        upsert the same alert (throttled, plus a final upsert when
        the episode closes). Routine-zone not_identifiable is
        counter-only in every mode (spec s.3.6) — it never queues.
        """
        document = self._registry.role_document
        severity = document.severity_for(episode.zone_type)
        cause = episode.identity_status
        enforcing = self.mode == "enforce"
        if episode.alert_counted:
            # Re-sighting: keep the queue item's last-seen/sightings
            # fresh without flooding the spool on every frame.
            if (enforcing and episode.alert_posted
                    and not episode.alert_final_posted
                    and now_mono - episode.alert_last_post_mono >= 30.0):
                self._post_alert(episode, severity, frame, detection, now_mono)
            return
        if cause == "not_identifiable" and severity == "routine":
            self.counters.increment(
                "unknown_counter_only", severity=severity, identity_status=cause
            )
            episode.alert_counted = True
            return
        key, merged = self._unknown_alert_key(episode, severity, now_mono)
        episode.alert_key = key
        episode.alert_counted = True
        if cause == "not_enrolled" and episode.face_embedding and not merged:
            self._unknown_faces.append(
                (episode.face_embedding, key, now_mono))
            # Bound the dedup memory; stale entries expire by window.
            self._unknown_faces = [
                entry for entry in self._unknown_faces
                if now_mono - entry[2] <= self._merge_window
            ][-256:]
        if not enforcing:
            self.counters.increment(
                "unknown_alert_merged" if merged else "unknown_alert",
                severity=severity, identity_status=cause,
            )
            log.info(
                "shadow: unknown person (%s, %s) in zone %s on camera %s would alert",
                cause, severity, episode.zone_id, episode.camera_id,
            )
            return
        log.info(
            "enforce: unknown person (%s, %s) in zone %s on camera %s alerting",
            cause, severity, episode.zone_id, episode.camera_id,
        )
        self._post_alert(episode, severity, frame, detection, now_mono)

    def _cancel_alert_identified_later(self, episode: _Episode) -> None:
        """The track was recognised after alerting: auto-cancel (s.3.6)."""
        if not episode.alert_posted or not episode.alert_key:
            return
        if self.mode != "enforce" or self._alert_poster is None:
            return
        record = UnknownAlertRecord(
            episode_key=episode.alert_key,
            camera_id=episode.camera_id,
            zone_id=episode.zone_id,
            zone_name=episode.zone_name,
            zone_type=episode.zone_type,
            severity=self._registry.role_document.severity_for(episode.zone_type),
            identity_status=episode.identity_status
            if episode.identity_status in ("not_enrolled", "not_identifiable")
            else "not_identifiable",
            first_seen_at=episode.first_seen_at,
            last_seen_at=episode.last_seen_at,
            sighting_count=episode.sighting_count,
            rules_version=self._registry.version if self._registry else "",
            identified_later=True,
        )
        poster = self._alert_poster
        self._queue_action(lambda: poster.submit(record))
        episode.alert_posted = False
        episode.alert_final_posted = True

    @staticmethod
    def _new_alert_key(episode: _Episode) -> str:
        stamp = episode.first_seen_at.astimezone(timezone.utc).strftime("%Y%m%dT%H%M%S")
        return f"{episode.camera_id}:{episode.zone_id}:{episode.track_id}:{stamp}:{uuid.uuid4().hex[:8]}"[:MAX_EPISODE_KEY_LEN]

    # -- evaluation + emission ------------------------------------------------

    def _emit_violation(self, episode: _Episode, evaluation: Evaluation,
                        code: str, frame, detection, now_mono: float) -> None:
        """Queue one role-rule violation (deduped cross-camera)."""
        identity = episode.identity
        person_key = (identity.business_id or identity.visit_id
                      or identity.person_id or "")
        dedup_key = (person_key, episode.zone_id, code)
        last = self._emitted.get(dedup_key)
        if last is not None and now_mono - last <= self._episode_gap:
            # Same person, same zone, same rule, another camera (or a
            # re-entry inside the gap): one violation (spec s.3.3).
            self._emitted[dedup_key] = now_mono
            return
        self._emitted[dedup_key] = now_mono
        self._emitted = {
            key: seen for key, seen in self._emitted.items()
            if now_mono - seen <= self._episode_gap
        }
        event_id = str(uuid.uuid5(
            uuid.NAMESPACE_DNS,
            f"role:{episode.camera_id}:{episode.zone_id}:{episode.track_id}:"
            f"{episode.first_seen_at.isoformat()}:{code}",
        ))
        saver = self._evidence_savers.get(episode.camera_id)
        cached = episode.evidence
        poster = self._violation_poster
        record = RoleViolationRecord(
            event_id=event_id,
            camera_id=episode.camera_id,
            zone_id=episode.zone_id,
            zone_name=episode.zone_name,
            rule_code=code,
            occurred_at=episode.last_seen_at,
            role_id=evaluation.role_id,
            role_name=evaluation.role_name,
            person_business_id=identity.business_id,
            person_match_confidence=float(identity.confidence),
            visit_id=identity.visit_id,
            rules_version=self._registry.version if self._registry else "",
            snapshot_path=cached[0],
            clip_path=cached[1],
            bbox=_box_of(detection) or (),
            confidence=float(getattr(detection, "confidence", 0.9) or 0.9),
        )

        def action() -> None:
            evidence = cached
            if saver is not None and frame is not None and not evidence[0]:
                try:
                    evidence = saver(event_id, frame, detection, now_mono)
                    episode.evidence = evidence
                except Exception as exc:
                    log.error("role-violation evidence save failed: %s", exc)
                    evidence = ("", "")
            if poster is None:
                log.warning(
                    "enforce: role violation %s (%s) not posted (no poster)",
                    event_id, code)
                return
            poster.submit(RoleViolationRecord(
                **{**record.__dict__,
                   "snapshot_path": evidence[0],
                   "clip_path": evidence[1]}))

        self._queue_action(action)
        log.info(
            "enforce: %s (%s) in zone %s violates %s",
            person_key, evaluation.role_name, episode.zone_id, code,
        )

    def _evaluate_episode(
        self, episode: _Episode, ppe: Optional[PpeObservation], check_access: bool,
        legacy_would_emit: bool, frame=None, detection=None,
        now_mono: Optional[float] = None,
    ) -> Optional[Evaluation]:
        identity = episode.identity
        if identity is None:
            return None
        document = self._registry.role_document
        evaluation = evaluate(
            document,
            identity.role_id,
            episode.zone_id,
            episode.zone_type,
            when=episode.last_seen_at,
            ppe=ppe,
            visit_allowed_zone_ids=identity.allowed_zone_ids or None,
            check_access=check_access,
        )
        if evaluation is None:
            # Role not in the held document: invent nothing. In
            # enforce this also means no accusation — the matrix
            # cannot judge a role it does not hold.
            self.counters.increment("role_unknown", identity_status="identified")
            return None
        enforcing = self.mode == "enforce"
        mono = time.monotonic() if now_mono is None else float(now_mono)
        for code in evaluation.rule_codes:
            if code in episode.evaluated_codes:
                continue
            episode.evaluated_codes.add(code)
            if enforcing:
                self._emit_violation(
                    episode, evaluation, code, frame, detection, mono)
            else:
                self.counters.increment(
                    "would_be_violation", rule_code=code,
                    role_name=evaluation.role_name,
                    identity_status="identified",
                )
                log.info(
                    "shadow: %s (%s) in zone %s would violate %s",
                    identity.business_id or identity.visit_id,
                    evaluation.role_name, episode.zone_id, code,
                )
        if (not evaluation.rule_codes and legacy_would_emit
                and episode.zone_type and not enforcing):
            self.counters.increment(
                "suppression", role_name=evaluation.role_name,
                identity_status="identified",
            )
        return evaluation

    def observe_entry(
        self,
        camera_id: str,
        detection,
        zone_id: str,
        zone_name: str,
        zone_type: str,
        frame,
        wall_now: datetime,
        now_mono: Optional[float] = None,
    ) -> Optional[Evaluation]:
        """One confirmed zone entry candidate.

        Shadow counts the outcome; enforce emits violations / posts
        the unknown alert. Returns the evaluation for identified
        persons; None for unknowns and whenever inactive. Never raises.
        """
        if not self._observe_active():
            return None
        try:
            mono = time.monotonic() if now_mono is None else float(now_mono)
            track_id = int(getattr(detection, "track_id", -1))
            if track_id < 0:
                return None
            with self._lock:
                episode = self._episode_for(
                    camera_id, track_id, zone_id, zone_name, zone_type, wall_now, mono
                )
                if episode.identity is None and episode.identity_status != "not_enrolled":
                    # First attempt, or a not_identifiable retry on the
                    # entry frame of a re-entry within the episode.
                    if episode.identify_attempts < self._max_attempts:
                        self._identify(episode, frame, _box_of(detection))
                if episode.identity is None:
                    self._handle_unknown(episode, mono, frame, detection)
                    result = None
                else:
                    self._cancel_alert_identified_later(episode)
                    result = self._evaluate_episode(
                        episode,
                        ppe=episode.ppe,
                        check_access=True,
                        legacy_would_emit=(zone_type == "restricted_entry"),
                        frame=frame, detection=detection, now_mono=mono,
                    )
            self._run_pending_actions()
            return result
        except Exception as exc:
            log.error("role-rule entry observation failed: %s", exc)
            return None

    def observe_people(
        self,
        camera_id: str,
        people: Iterable,
        frame,
        wall_now: datetime,
        now_mono: Optional[float] = None,
    ) -> None:
        """Per-frame companion: retry pending identifications, prune.

        Only tracks with a pending not_identifiable episode are
        touched, and only until their bounded attempts run out — the
        frame path otherwise costs one dict scan. A track identified
        on retry is evaluated (and, in enforce, its posted alert is
        auto-cancelled as identified_later); the shadow counter
        already recorded stays as preview history. Episodes whose
        track vanished past the gap close with a final alert upsert.
        """
        if not self._observe_active():
            return
        try:
            mono = time.monotonic() if now_mono is None else float(now_mono)
            by_track = {
                int(getattr(p, "track_id", -1)): p for p in people or ()
            }
            with self._lock:
                for key, episode in list(self._episodes.items()):
                    if episode.camera_id != camera_id:
                        continue
                    person = by_track.get(episode.track_id)
                    if person is not None:
                        episode.last_seen_mono = mono
                        episode.last_seen_at = wall_now
                        episode.sighting_count += 1
                        if (
                            episode.identity is None
                            and episode.identity_status == "not_identifiable"
                            and episode.identify_attempts < self._max_attempts
                        ):
                            self._identify(episode, frame, _box_of(person))
                            if episode.identity is not None:
                                self._cancel_alert_identified_later(episode)
                                self._evaluate_episode(
                                    episode, ppe=episode.ppe, check_access=True,
                                    legacy_would_emit=(
                                        episode.zone_type == "restricted_entry"
                                    ),
                                    frame=frame, detection=person,
                                    now_mono=mono,
                                )
                            elif episode.alert_posted:
                                self._handle_unknown(
                                    episode, mono, frame, person)
                    elif mono - episode.last_seen_mono > self._episode_gap and (
                        episode.exited_mono is None
                        or mono - episode.exited_mono > self._episode_gap
                    ):
                        if (episode.alert_posted
                                and not episode.alert_final_posted
                                and self.mode == "enforce"):
                            severity = self._registry.role_document.severity_for(
                                episode.zone_type)
                            self._post_alert(
                                episode, severity, None, None, mono,
                                final=True)
                        del self._episodes[key]
            self._run_pending_actions()
        except Exception as exc:
            log.error("role-rule people observation failed: %s", exc)

    def observe_exit(
        self, camera_id: str, track_id: int, zone_id: str,
        now_mono: Optional[float] = None,
    ) -> None:
        """Mark an episode exited; it closes after the episode gap.

        A posted unknown alert gets its final upsert here (last-seen
        + sighting count as of exit), once.
        """
        if not self._enabled:
            return
        mono = time.monotonic() if now_mono is None else float(now_mono)
        with self._lock:
            episode = self._episodes.get((camera_id, int(track_id), zone_id))
            if episode is not None:
                episode.exited_mono = mono
                if (episode.alert_posted and not episode.alert_final_posted
                        and self.mode == "enforce"):
                    severity = self._registry.role_document.severity_for(
                        episode.zone_type)
                    self._post_alert(
                        episode, severity, None, None, mono, final=True)
        self._run_pending_actions()

    def observe_ppe_candidate(
        self,
        camera_id: str,
        detection,
        zone_id: str,
        zone_name: str,
        zone_type: str,
        ppe: PpeObservation,
        frame,
        wall_now: datetime,
        now_mono: Optional[float] = None,
    ) -> Optional[Evaluation]:
        """One PPE candidate episode (mask/hairnet observation).

        Identified: PPE dimensions evaluate (access was judged at
        entry). Unknown: the observation attaches to the episode as
        alert context and alerts — never a violation (spec s.2.3).
        A missing dimension must confirm over
        ``ppe_confirm_samples`` consecutive candidate samples before
        it can accuse (the factory vote's discipline, per person);
        an explicit compliant observation resets that dimension.
        Never raises.
        """
        if not self._observe_active():
            return None
        try:
            mono = time.monotonic() if now_mono is None else float(now_mono)
            track_id = int(getattr(detection, "track_id", -1))
            if track_id < 0:
                return None
            with self._lock:
                episode = self._episode_for(
                    camera_id, track_id, zone_id, zone_name, zone_type, wall_now, mono
                )
                episode.ppe = ppe
                confirmed = self._confirm_ppe(episode, ppe)
                if episode.identity is None and episode.identity_status != "not_enrolled":
                    if episode.identify_attempts < self._max_attempts:
                        self._identify(episode, frame, _box_of(detection))
                if episode.identity is None:
                    self._handle_unknown(episode, mono, frame, detection)
                    result = None
                else:
                    self._cancel_alert_identified_later(episode)
                    result = self._evaluate_episode(
                        episode, ppe=confirmed, check_access=False,
                        legacy_would_emit=True,
                        frame=frame, detection=detection, now_mono=mono,
                    )
            self._run_pending_actions()
            return result
        except Exception as exc:
            log.error("role-rule PPE observation failed: %s", exc)
            return None


    def _confirm_ppe(self, episode: _Episode,
                     ppe: PpeObservation) -> PpeObservation:
        """Per-dimension confirmation vote over candidate samples."""
        confirmed = {}
        for dimension, missing in (("mask", ppe.missing_mask),
                                   ("hairnet", ppe.missing_hairnet)):
            if missing is None:
                confirmed[dimension] = None
                continue
            if not missing:
                episode.ppe_streaks[dimension] = 0
                confirmed[dimension] = False
                continue
            streak = episode.ppe_streaks.get(dimension, 0) + 1
            episode.ppe_streaks[dimension] = streak
            confirmed[dimension] = (
                True if streak >= self._ppe_confirm else None)
        return PpeObservation(
            missing_mask=confirmed["mask"],
            missing_hairnet=confirmed["hairnet"],
        )

    # -- shadow reporting -----------------------------------------------------

    def flush_counters(self, wall_now: Optional[datetime] = None) -> bool:
        """Post one aggregate counter report. True when one was sent."""
        moment = wall_now or datetime.now(timezone.utc)
        report = self.counters.drain(moment)
        if report is None:
            return False
        report = ShadowCounterReport(
            id=report.id,
            window_start=report.window_start,
            window_end=report.window_end,
            counts=report.counts,
            rules_version=self._registry.version if self._registry else "",
        )
        if self._counter_poster is None:
            log.info("shadow counters (no poster): %s", list(report.counts))
            return False
        try:
            return bool(self._counter_poster.submit(report))
        except Exception as exc:
            log.error("shadow counter poster raised: %s", exc)
            return False

    def start(self) -> None:
        """Start the periodic shadow-counter poster (shadow mode only
        matters; the loop itself is inert while inactive)."""
        if not self._enabled or self._thread is not None:
            return
        self._stop.clear()
        self._thread = threading.Thread(
            target=self._counter_loop, daemon=True, name="role-rule-shadow"
        )
        self._thread.start()
        if self._counter_poster is not None:
            self._counter_poster.start()
        if self._alert_poster is not None:
            self._alert_poster.start()
        if self._violation_poster is not None:
            self._violation_poster.start()

    def stop(self) -> None:
        self._stop.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None
        try:
            self.flush_counters()
        except Exception as exc:
            log.error("final shadow counter flush failed: %s", exc)
        for poster in (self._counter_poster, self._alert_poster,
                       self._violation_poster):
            if poster is not None:
                try:
                    poster.stop()
                except Exception as exc:
                    log.error("role-rule poster stop failed: %s", exc)

    def _counter_loop(self) -> None:
        while not self._stop.wait(self._shadow_post_sec):
            # Shadow aggregates post only in shadow; enforce outcomes
            # are records, not counters (spec s.3.5).
            if self.active and self.mode == "shadow":
                self.flush_counters()


def _spool_dir_for(config, subdir: str) -> str:
    root = getattr(config, "persons_spool_dir", "") or ""
    if not root:
        snapshots = getattr(config, "snapshot_base_dir", "")
        if snapshots:
            root = os.path.join(
                os.path.dirname(os.path.abspath(snapshots)), "persons-spool"
            )
    return os.path.join(root, subdir) if root else ""


def role_engine_from_config(config, registry=None, embedder=None) -> Optional[RoleRuleEngine]:
    """Build the engine from a WorkerConfig, or None when it cannot run.

    Both flags must be on (spec s.3.5): ``ROLE_RULES_ENABLED`` gates
    this path, ``PERSONS_ENABLED`` owns the registry it reads. With
    either off the supervisor holds None and pipelines are exactly
    the legacy ones. The embedder should be the supervisor's shared
    instance (the attributor's); built here only when not supplied.
    """
    if not getattr(config, "role_rules_enabled", False):
        return None
    if not getattr(config, "persons_enabled", False) or registry is None:
        log.warning(
            "ROLE_RULES_ENABLED is set but persons/registry are not; "
            "role rules stay off"
        )
        return None
    from worker.persons.quality import quality_from_config

    quality = quality_from_config(config)
    if embedder is None:
        from worker.persons.face_embedder import create_face_embedder

        embedder = create_face_embedder(
            getattr(config, "persons_face_model_dir", "") or "", quality
        )
    base = os.getenv("EDGED_HTTP_ADDR", "")
    token = config.shared_secret_token
    site_id = lambda: config.site_id  # noqa: E731 - reporter convention
    max_spool = int(getattr(config, "persons_spool_max_items", 2000))
    counter_poster = ShadowCounterPoster(
        base, token, site_id,
        spool_dir=_spool_dir_for(config, "role-shadow"), max_spool=max_spool,
        autostart=False,
    )
    alert_poster = UnknownAlertPoster(
        base, token, site_id,
        spool_dir=_spool_dir_for(config, "unknown-alerts"), max_spool=max_spool,
        autostart=False,
    )
    violation_poster = RoleViolationPoster(
        base, token, site_id,
        spool_dir=_spool_dir_for(config, "role-violations"),
        max_spool=max_spool,
        autostart=False,
    )
    return RoleRuleEngine(
        registry,
        embedder,
        quality=quality,
        enabled=True,
        counter_poster=counter_poster,
        alert_poster=alert_poster,
        violation_poster=violation_poster,
        ppe_confirm_samples=int(
            getattr(config, "role_ppe_confirm_samples", 3)),
        max_identify_attempts=int(getattr(config, "role_identify_max_attempts", 3)),
        episode_gap_sec=float(getattr(config, "role_episode_gap_sec", 30.0)),
        unknown_merge_window_sec=float(
            getattr(config, "role_unknown_merge_window_sec", 1800.0)
        ),
        shadow_post_sec=float(getattr(config, "role_shadow_post_sec", 60.0)),
    )
