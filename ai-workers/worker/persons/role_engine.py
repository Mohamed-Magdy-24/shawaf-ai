"""Role-rule runtime: identify on candidate, shadow first (slice 2).

ROLE_BASED_RULES spec s.3.2 inverts today's order — detect candidate
-> identify -> evaluate role x zone -> emit / suppress / alert. This
module is that runtime; ``worker.persons.roles`` is the pure decision
half it calls. Slice 2 ships it in **shadow**: candidates are
identified and evaluated, would-be violations, suppressions and
unknown alerts are counted and reported as aggregates, and *nothing*
is emitted — no violation records, no unknown-alert queue items
(spec s.3.5). Enforce (slice 3) flips emission on the same paths;
the alert poster below is built and tested now so that flip is a
wiring change, not new machinery. If the relayed mode already says
"enforce" while this slice is what is deployed, the engine logs it
once and keeps shadowing: a mode the deployed code cannot honour
must never silently become accusations.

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
from datetime import datetime, timezone
from typing import Dict, Iterable, List, Optional, Tuple

import numpy as np

from worker.persons.face_embedder import FaceEmbedder, best_face_embedding
from worker.persons.poster import format_rfc3339
from worker.persons.quality import FaceQuality
from worker.persons.registry import IdentityMatch
from worker.persons.roles import (
    Evaluation,
    PpeObservation,
    evaluate,
)
from worker.spool_poster import SpoolPoster

log = logging.getLogger(__name__)

UNKNOWN_ALERT_PATH = "/api/v1/edge/unknown-alerts"
SHADOW_COUNTER_PATH = "/api/v1/edge/role-rule-shadow"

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
    violations. Evidence references are filled by the enforce slice
    from the existing snapshot/clip path; shadow never posts these.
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


def build_unknown_alert_payload(record: UnknownAlertRecord, site_id: str) -> dict:
    return {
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
    }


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
    """One (camera, track, zone) candidate episode being shadowed."""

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


class RoleRuleEngine:
    """Identify-on-candidate + evaluate + count, shadow-only in slice 2.

    One instance per worker, shared by every camera pipeline (the
    registry and matrix are per-site). ``registry`` is the
    :class:`worker.persons.registry.PersonRegistry` the cache
    maintains; ``embedder`` the shared face embedder. Posters may be
    None (counters then stay in memory, alerts unposted — shadow
    never posts alerts either way).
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
        max_identify_attempts: int = 3,
        episode_gap_sec: float = 30.0,
        unknown_merge_window_sec: float = 1800.0,
        shadow_post_sec: float = 60.0,
    ) -> None:
        self._registry = registry
        self._embedder = embedder
        self._quality = quality or FaceQuality()
        self._enabled = bool(enabled)
        self.counters = counters or ShadowCounters()
        self._counter_poster = counter_poster
        self._alert_poster = alert_poster
        self._max_attempts = max(1, int(max_identify_attempts))
        self._episode_gap = float(episode_gap_sec)
        self._merge_window = float(unknown_merge_window_sec)
        self._shadow_post_sec = float(shadow_post_sec)
        self._lock = threading.Lock()
        self._episodes: Dict[Tuple[str, int, str], _Episode] = {}
        # (camera, zone) -> (alert_key, last_mono) for not_identifiable
        # merge-window reuse (spec s.3.6 anti-spam).
        self._merge_keys: Dict[Tuple[str, str], Tuple[str, float]] = {}
        self._enforce_warned = False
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
    def active(self) -> bool:
        """True when a candidate could be shadow-evaluated right now."""
        return (
            self._enabled
            and self._registry is not None
            and self._embedder is not None
            and self._embedder.available
            and self.mode in ("shadow", "enforce")
        )

    def _shadow_active(self) -> bool:
        if not self.active:
            return False
        if self.mode == "enforce" and not self._enforce_warned:
            # Slice 2 cannot honour enforce; shadow instead of
            # silently accusing nobody *or* everybody.
            self._enforce_warned = True
            log.warning(
                "role rules mode is enforce but this worker build only "
                "shadows (slice 2); counting would-be outcomes, emitting nothing"
            )
        return True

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

    def _count_unknown(self, episode: _Episode, now_mono: float) -> None:
        """Shadow-count one unknown episode's would-be alert (once)."""
        if episode.alert_counted:
            return
        document = self._registry.role_document
        severity = document.severity_for(episode.zone_type)
        cause = episode.identity_status
        if cause == "not_identifiable" and severity == "routine":
            # Counter only, no queue item (spec s.3.6 anti-spam).
            self.counters.increment(
                "unknown_counter_only", severity=severity, identity_status=cause
            )
            episode.alert_counted = True
            return
        # Merge window: repeated not_identifiable episodes from the
        # same camera + zone reuse one alert key. Critical never merges.
        if cause == "not_identifiable" and severity != "critical":
            merge_key = (episode.camera_id, episode.zone_id)
            held = self._merge_keys.get(merge_key)
            if held is not None and now_mono - held[1] <= self._merge_window:
                episode.alert_key = held[0]
                self._merge_keys[merge_key] = (held[0], now_mono)
                episode.alert_counted = True
                self.counters.increment(
                    "unknown_alert_merged", severity=severity, identity_status=cause
                )
                return
            episode.alert_key = self._new_alert_key(episode)
            self._merge_keys[merge_key] = (episode.alert_key, now_mono)
        else:
            episode.alert_key = self._new_alert_key(episode)
        episode.alert_counted = True
        self.counters.increment(
            "unknown_alert", severity=severity, identity_status=cause
        )
        log.info(
            "shadow: unknown person (%s, %s) in zone %s on camera %s would alert",
            cause, severity, episode.zone_id, episode.camera_id,
        )

    @staticmethod
    def _new_alert_key(episode: _Episode) -> str:
        stamp = episode.first_seen_at.astimezone(timezone.utc).strftime("%Y%m%dT%H%M%S")
        return f"{episode.camera_id}:{episode.zone_id}:{episode.track_id}:{stamp}:{uuid.uuid4().hex[:8]}"[:MAX_EPISODE_KEY_LEN]

    def _evaluate_episode(
        self, episode: _Episode, ppe: Optional[PpeObservation], check_access: bool,
        legacy_would_emit: bool,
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
            # Role not in the held document: invent nothing.
            self.counters.increment("role_unknown", identity_status="identified")
            return None
        for code in evaluation.rule_codes:
            if code not in episode.evaluated_codes:
                episode.evaluated_codes.add(code)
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
        if not evaluation.rule_codes and legacy_would_emit:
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
        """One confirmed zone entry candidate. Shadow-counts the outcome.

        Returns the evaluation for identified persons (slice 3 will
        emit from it); None for unknowns and whenever inactive.
        Never raises.
        """
        if not self._shadow_active():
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
                    self._count_unknown(episode, mono)
                    return None
                return self._evaluate_episode(
                    episode,
                    ppe=episode.ppe,
                    check_access=True,
                    legacy_would_emit=(zone_type == "restricted_entry"),
                )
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
        on retry has its would-be alert superseded by evaluation;
        the counter already recorded stays as shadow history (the
        preview is honest about volume either way).
        """
        if not self._shadow_active():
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
                                self._evaluate_episode(
                                    episode, ppe=episode.ppe, check_access=True,
                                    legacy_would_emit=(
                                        episode.zone_type == "restricted_entry"
                                    ),
                                )
                    elif mono - episode.last_seen_mono > self._episode_gap and (
                        episode.exited_mono is None
                        or mono - episode.exited_mono > self._episode_gap
                    ):
                        del self._episodes[key]
        except Exception as exc:
            log.error("role-rule people observation failed: %s", exc)

    def observe_exit(
        self, camera_id: str, track_id: int, zone_id: str,
        now_mono: Optional[float] = None,
    ) -> None:
        """Mark an episode exited; it closes after the episode gap."""
        if not self._enabled:
            return
        mono = time.monotonic() if now_mono is None else float(now_mono)
        with self._lock:
            episode = self._episodes.get((camera_id, int(track_id), zone_id))
            if episode is not None:
                episode.exited_mono = mono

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
        alert context and counts as a would-be alert — never a
        violation (spec s.2.3). Never raises.
        """
        if not self._shadow_active():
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
                if episode.identity is None and episode.identity_status != "not_enrolled":
                    if episode.identify_attempts < self._max_attempts:
                        self._identify(episode, frame, _box_of(detection))
                if episode.identity is None:
                    self._count_unknown(episode, mono)
                    return None
                return self._evaluate_episode(
                    episode, ppe=ppe, check_access=False, legacy_would_emit=True
                )
        except Exception as exc:
            log.error("role-rule PPE observation failed: %s", exc)
            return None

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

    def stop(self) -> None:
        self._stop.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None
        try:
            self.flush_counters()
        except Exception as exc:
            log.error("final shadow counter flush failed: %s", exc)
        for poster in (self._counter_poster, self._alert_poster):
            if poster is not None:
                try:
                    poster.stop()
                except Exception as exc:
                    log.error("role-rule poster stop failed: %s", exc)

    def _counter_loop(self) -> None:
        while not self._stop.wait(self._shadow_post_sec):
            if self._shadow_active():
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
    return RoleRuleEngine(
        registry,
        embedder,
        quality=quality,
        enabled=True,
        counter_poster=counter_poster,
        alert_poster=alert_poster,
        max_identify_attempts=int(getattr(config, "role_identify_max_attempts", 3)),
        episode_gap_sec=float(getattr(config, "role_episode_gap_sec", 30.0)),
        unknown_merge_window_sec=float(
            getattr(config, "role_unknown_merge_window_sec", 1800.0)
        ),
        shadow_post_sec=float(getattr(config, "role_shadow_post_sec", 60.0)),
    )
