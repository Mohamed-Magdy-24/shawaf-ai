"""Governed person identity, worker side (PERSON_IDENTITY_AND_REPORTS).

Manual enrollment only: the people this package can name are exactly
the people an operator enrolled in the UI. Face embeddings are matched
only against that site's registry, which the agent holds **in memory
only**; violations with no usable face — or no unambiguous match —
stay anonymous, as before. Everything here is behind ``WorkerConfig``
flags that default OFF, and with them off the worker behaves exactly
as it did before this package existed.

Pieces:

- ``face_embedder`` — the face-embedding port (null adapter + the
  ONNX YuNet/AuraFace slot; the weight files are not in this
  repository, and the module docstring says exactly what installing
  them takes).
- ``quality`` — the face quality gate (size / detector score /
  sharpness) applied before any embedding is matched.
- ``registry`` — the in-memory enrolled-person registry, its cosine
  matcher (threshold + ambiguity margin), and the cache that syncs it
  from edged on a poll interval or a change notification.
- ``attribution`` — snapshot-level violation attribution: face →
  embedding → registry match → an attribution record carrying the
  spec's ``person_id`` / ``person_match_confidence``.
- ``poster`` — durable, spool-backed delivery of attribution records
  and dwell episodes; submit queues, a background thread delivers —
  the frame loop never posts.
- ``dwell`` — dwell episodes from zones_v2 door events: entry/exit
  pairs, monotonic durations, per-door over-threshold flags, person or
  anonymous-cluster attribution.
"""

from worker.persons.attribution import (
    AttributionRecord,
    PersonAttributor,
    attributor_from_config,
)
from worker.persons.dwell import (
    DEFAULT_MAX_OPEN_SEC,
    DwellDoorConfig,
    DwellEpisode,
    DwellTracker,
    parse_dwell_doors,
    tracker_from_config,
)
from worker.persons.face_embedder import (
    FaceCandidate,
    FaceEmbedder,
    NullFaceEmbedder,
    OnnxFaceEmbedder,
    best_face_embedding,
    create_face_embedder,
)
from worker.persons.poster import (
    ATTRIBUTION_PATH,
    DWELL_PATH,
    AttributionPoster,
    DwellPoster,
    attribution_poster_from_config,
    build_attribution_payload,
    build_dwell_payload,
    dwell_poster_from_config,
    validate_attribution_payload,
    validate_dwell_payload,
)
from worker.persons.quality import FaceQuality, face_quality_ok, quality_from_config
from worker.persons.registry import (
    REGISTRY_PATH,
    EnrolledPerson,
    PersonMatch,
    PersonRegistry,
    PersonRegistryCache,
    parse_registry_document,
    registry_cache_from_config,
)

__all__ = [
    "ATTRIBUTION_PATH",
    "DWELL_PATH",
    "DEFAULT_MAX_OPEN_SEC",
    "REGISTRY_PATH",
    "AttributionPoster",
    "AttributionRecord",
    "DwellDoorConfig",
    "DwellEpisode",
    "DwellPoster",
    "DwellTracker",
    "EnrolledPerson",
    "FaceCandidate",
    "FaceEmbedder",
    "FaceQuality",
    "NullFaceEmbedder",
    "OnnxFaceEmbedder",
    "PersonAttributor",
    "PersonMatch",
    "PersonRegistry",
    "PersonRegistryCache",
    "attribution_poster_from_config",
    "attributor_from_config",
    "best_face_embedding",
    "build_attribution_payload",
    "build_dwell_payload",
    "create_face_embedder",
    "dwell_poster_from_config",
    "face_quality_ok",
    "parse_dwell_doors",
    "parse_registry_document",
    "quality_from_config",
    "registry_cache_from_config",
    "tracker_from_config",
    "validate_attribution_payload",
    "validate_dwell_payload",
]
