"""The swarm event envelope: what edge agents append to the shared store.

Design doc s.5.2: agents are stateless about identity; everything they know
travels as events in a shared, append-only store, and only the coordinator
merges identities. This module is the contract for those events — a
versioned envelope with strict validation, in the same fail-off voice as
the counting package's config parsing: anything malformed is rejected with
a logged warning, never half-accepted.

Envelope rules:

- ``event_id`` is the idempotency key. It is chosen by the emitting agent
  and must be stable across re-emission: when a camera is reassigned after
  an agent dies, the new agent may re-emit the previous agent's in-flight
  events, and the coordinator must recognise them as the same events (see
  coordinator.ingest). Ids are restricted to a path-safe alphabet so the
  folder store can use them as file names.
- ``observed_at`` is the edge clock, epoch seconds. The coordinator never
  reads a wall clock for merge decisions; every decision is a function of
  the events themselves, which is what makes a store replay reproduce the
  same merges.
- ``floor_position`` is the subject's position on the floor plane, in
  metres, computed at the edge with the camera's zones_v2 homography
  (``zones_v2.geometry.bbox_floor_point`` over the detection's foot point)
  where a calibration exists, else None. The coordinator does no image
  geometry; it consumes floor positions.
- ``embedding`` is an appearance embedding for the local track, produced
  by the edge's AppearanceEmbedder (worker/appearance.py — whole-body
  appearance, never a face), carried inline as plain floats and/or named
  by ``embedding_ref`` (an opaque store reference under which the full
  vector is kept). Either may be absent: the coordinator's documented
  null-embedding behaviour then falls back to topology + time + floor
  proximity under stricter gates (see coordinator.py).
- ``person_id`` is the enrolled-registry identity the edge attributor
  attached to this sighting (worker.persons — governed, manual
  enrollment only), when it could. It never influences merging; it is
  how an operator's track designation (see designation.py) recognises
  the person it was asked to follow.

Kinds: ``sighting`` (a local track observed by one camera), ``violation``
(a rule fired for a local track, zone-scoped, persons only) and
``crossing`` (a carton crossing a conveyor count point). Subjects:
``person``, ``carton``, ``vehicle``.
"""

import logging
import math
import re
from dataclasses import dataclass
from typing import Dict, List, Optional, Tuple

log = logging.getLogger(__name__)

SCHEMA_VERSION = 1

KIND_SIGHTING = "sighting"
KIND_VIOLATION = "violation"
KIND_CROSSING = "crossing"
KINDS = (KIND_SIGHTING, KIND_VIOLATION, KIND_CROSSING)

SUBJECT_PERSON = "person"
SUBJECT_CARTON = "carton"
SUBJECT_VEHICLE = "vehicle"
SUBJECTS = (SUBJECT_PERSON, SUBJECT_CARTON, SUBJECT_VEHICLE)

# Which subjects each kind may carry. A violation is a person rule firing;
# a crossing is a carton passing a count point; a sighting is any subject.
_KIND_SUBJECTS = {
    KIND_SIGHTING: SUBJECTS,
    KIND_VIOLATION: (SUBJECT_PERSON,),
    KIND_CROSSING: (SUBJECT_CARTON,),
}

_ID_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$")


def _is_id(value: object) -> bool:
    return isinstance(value, str) and bool(_ID_RE.match(value))


def _is_finite_number(value: object) -> bool:
    return (
        isinstance(value, (int, float))
        and not isinstance(value, bool)
        and math.isfinite(float(value))
    )


def _parse_position(value: object) -> Optional[Tuple[float, float]]:
    if value is None:
        return None
    if (
        isinstance(value, (list, tuple))
        and len(value) == 2
        and all(_is_finite_number(v) for v in value)
    ):
        return (float(value[0]), float(value[1]))
    raise ValueError("floor_position must be [x, y] in metres or null")


def _parse_embedding(value: object) -> Optional[Tuple[float, ...]]:
    if value is None:
        return None
    if (
        isinstance(value, (list, tuple))
        and len(value) > 0
        and all(_is_finite_number(v) for v in value)
    ):
        return tuple(float(v) for v in value)
    raise ValueError("embedding must be a non-empty list of numbers or null")


@dataclass(frozen=True)
class SwarmEvent:
    """One immutable, validated swarm event (see module docstring)."""

    event_id: str
    site_id: str
    camera_id: str
    agent_id: str
    local_track_id: str
    subject_kind: str
    kind: str
    observed_at: float
    floor_position: Optional[Tuple[float, float]] = None
    zone_id: Optional[str] = None
    embedding_ref: Optional[str] = None
    embedding: Optional[Tuple[float, ...]] = None
    sku: Optional[str] = None
    line_id: Optional[str] = None
    point_id: Optional[str] = None
    evidence_ref: Optional[str] = None
    model_version: Optional[str] = None
    person_id: Optional[str] = None
    schema_version: int = SCHEMA_VERSION

    def to_dict(self) -> Dict[str, object]:
        return {
            "schema_version": self.schema_version,
            "event_id": self.event_id,
            "site_id": self.site_id,
            "camera_id": self.camera_id,
            "agent_id": self.agent_id,
            "local_track_id": self.local_track_id,
            "subject_kind": self.subject_kind,
            "kind": self.kind,
            "observed_at": self.observed_at,
            "floor_position": (
                list(self.floor_position) if self.floor_position is not None else None
            ),
            "zone_id": self.zone_id,
            "embedding_ref": self.embedding_ref,
            "embedding": list(self.embedding) if self.embedding is not None else None,
            "sku": self.sku,
            "line_id": self.line_id,
            "point_id": self.point_id,
            "evidence_ref": self.evidence_ref,
            "model_version": self.model_version,
            "person_id": self.person_id,
        }


def event_from_dict(data: object) -> Optional[SwarmEvent]:
    """Parse one envelope dict, or None when invalid (fail off, logged).

    Unknown keys are ignored: additive fields may appear within a schema
    version, and a version bump — not a surprise key — is what gates a
    breaking change. Every known field is type-checked.
    """
    if not isinstance(data, dict):
        log.warning("swarm event ignored: not an object: %r", data)
        return None
    version = data.get("schema_version")
    if version != SCHEMA_VERSION:
        log.warning("swarm event ignored: unsupported schema_version %r", version)
        return None
    for key in ("event_id", "site_id", "camera_id", "agent_id", "local_track_id"):
        if not _is_id(data.get(key)):
            log.warning("swarm event ignored: %s missing or not a safe id: %r", key, data.get(key))
            return None
    subject = data.get("subject_kind")
    kind = data.get("kind")
    if subject not in SUBJECTS:
        log.warning("swarm event ignored: unknown subject_kind %r", subject)
        return None
    if kind not in KINDS:
        log.warning("swarm event ignored: unknown kind %r", kind)
        return None
    if subject not in _KIND_SUBJECTS[kind]:
        log.warning("swarm event ignored: %s events cannot carry subject %r", kind, subject)
        return None
    observed_at = data.get("observed_at")
    if not _is_finite_number(observed_at) or float(observed_at) <= 0.0:
        log.warning("swarm event ignored: observed_at not a positive epoch time: %r", observed_at)
        return None
    try:
        floor_position = _parse_position(data.get("floor_position"))
        embedding = _parse_embedding(data.get("embedding"))
    except ValueError as exc:
        log.warning("swarm event ignored: %s", exc)
        return None
    optional_ids: Dict[str, Optional[str]] = {}
    for key in ("zone_id", "embedding_ref", "sku", "line_id", "point_id", "evidence_ref", "model_version", "person_id"):
        value = data.get(key)
        if value is not None and not isinstance(value, str):
            log.warning("swarm event ignored: %s must be a string or null: %r", key, value)
            return None
        optional_ids[key] = value
    if kind == KIND_CROSSING and not optional_ids["point_id"]:
        log.warning("swarm event ignored: crossing without a point_id")
        return None
    if kind == KIND_VIOLATION and not optional_ids["zone_id"]:
        log.warning("swarm event ignored: violation without a zone_id")
        return None
    return SwarmEvent(
        event_id=data["event_id"],
        site_id=data["site_id"],
        camera_id=data["camera_id"],
        agent_id=data["agent_id"],
        local_track_id=data["local_track_id"],
        subject_kind=subject,
        kind=kind,
        observed_at=float(observed_at),
        floor_position=floor_position,
        embedding=embedding,
        **optional_ids,
    )


def embedding_similarity(
    a: Optional[Tuple[float, ...]], b: Optional[Tuple[float, ...]]
) -> Optional[float]:
    """Cosine similarity of two appearance embeddings, or None.

    The edge's embedders return unit vectors, so this is their dot
    product; the vectors are re-normalised defensively because envelopes
    cross a JSON boundary. None when either side is absent, empty,
    zero-norm, or a different dimension — the caller treats None as "no
    appearance evidence", never as a low score.
    """
    if not a or not b or len(a) != len(b):
        return None
    dot = sum(x * y for x, y in zip(a, b))
    norm_a = math.sqrt(sum(x * x for x in a))
    norm_b = math.sqrt(sum(y * y for y in b))
    if norm_a <= 0.0 or norm_b <= 0.0:
        return None
    return dot / (norm_a * norm_b)


def floor_distance(
    a: Optional[Tuple[float, float]], b: Optional[Tuple[float, float]]
) -> Optional[float]:
    """Euclidean distance between two floor positions in metres, or None."""
    if a is None or b is None:
        return None
    return math.hypot(a[0] - b[0], a[1] - b[1])
