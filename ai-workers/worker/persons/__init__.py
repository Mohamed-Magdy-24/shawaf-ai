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
- ``roles`` — the pure role-rule evaluator (ROLE_BASED_RULES):
  worker/management/custom roles, matrix resolution, PPE-by-place
  semantics, unknown-alert severity. No I/O.
- ``role_engine`` — identify-on-candidate runtime over the evaluator:
  episode-scoped identification (enrolled + active visits), unknown
  alerts (never violations), shadow counters. Slice 2 shadows only.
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
    DwellRoleVerdict,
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
    IdentityMatch,
    ParsedRegistry,
    PersonMatch,
    PersonRegistry,
    PersonRegistryCache,
    VisitEntry,
    parse_registry_document,
    parse_registry_document_full,
    registry_cache_from_config,
)
from worker.persons.role_engine import (
    ROLE_VIOLATION_PATH,
    SHADOW_COUNTER_PATH,
    UNKNOWN_ALERT_PATH,
    RoleRuleEngine,
    RoleViolationPoster,
    RoleViolationRecord,
    ShadowCounterPoster,
    ShadowCounters,
    UnknownAlertPoster,
    UnknownAlertRecord,
    build_role_violation_payload,
    build_shadow_counter_payload,
    build_unknown_alert_payload,
    role_engine_from_config,
    validate_role_violation_payload,
    validate_shadow_counter_payload,
    validate_unknown_alert_payload,
)
from worker.persons.roles import (
    Evaluation,
    EffectiveRule,
    PpeObservation,
    Role,
    RoleRule,
    RoleRulesDocument,
    evaluate,
    parse_role_rules,
    resolve,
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
    "DwellRoleVerdict",
    "DwellPoster",
    "DwellTracker",
    "EnrolledPerson",
    "FaceCandidate",
    "FaceEmbedder",
    "EffectiveRule",
    "Evaluation",
    "FaceQuality",
    "IdentityMatch",
    "NullFaceEmbedder",
    "OnnxFaceEmbedder",
    "PersonAttributor",
    "PersonMatch",
    "PersonRegistry",
    "PersonRegistryCache",
    "PpeObservation",
    "ParsedRegistry",
    "Role",
    "RoleRule",
    "ROLE_VIOLATION_PATH",
    "RoleRuleEngine",
    "RoleViolationPoster",
    "RoleViolationRecord",
    "RoleRulesDocument",
    "SHADOW_COUNTER_PATH",
    "ShadowCounterPoster",
    "ShadowCounters",
    "UNKNOWN_ALERT_PATH",
    "UnknownAlertPoster",
    "UnknownAlertRecord",
    "VisitEntry",
    "attribution_poster_from_config",
    "attributor_from_config",
    "best_face_embedding",
    "build_attribution_payload",
    "build_dwell_payload",
    "build_role_violation_payload",
    "build_shadow_counter_payload",
    "build_unknown_alert_payload",
    "create_face_embedder",
    "dwell_poster_from_config",
    "face_quality_ok",
    "evaluate",
    "parse_dwell_doors",
    "parse_registry_document",
    "parse_registry_document_full",
    "parse_role_rules",
    "resolve",
    "role_engine_from_config",
    "quality_from_config",
    "registry_cache_from_config",
    "tracker_from_config",
    "validate_attribution_payload",
    "validate_dwell_payload",
    "validate_role_violation_payload",
    "validate_shadow_counter_payload",
    "validate_unknown_alert_payload",
]
