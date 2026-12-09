"""Violation attribution: naming the enrolled person behind a violation.

Spec (PERSON_IDENTITY_AND_REPORTS, identification flow): when a
violation event is produced, the worker takes the event's evidence
snapshot — never a live frame — finds the violating person's face in
it, embeds it, and matches it against the cached enrolled registry.
A match rides back to edged as an attribution record
(:class:`AttributionPoster`): ``person_id`` +
``person_match_confidence`` + match source ``"auto"``. No usable face,
no match, or an ambiguous match leaves the violation unattributed —
the person stays "unknown", exactly as today, and an operator can link
or enroll them from the UI instead.

Discipline:

- **Snapshot level only.** This runs once per emitted violation event,
  on the frame that was just saved as its evidence. It never runs on
  the live detection path, and with the feature off (or no face models
  installed, or an empty registry) it returns before touching the
  image — zero cost to the FPS budget.
- **Association before matching.** A face counts only when its centre
  falls inside one of the violating persons' boxes: a bystander's face
  in the same snapshot must never inherit the violation.
- **Never raises.** Attribution annotates violations; it must not be
  able to prevent one being reported. Every failure is a logged None.
"""

import logging
import uuid
from dataclasses import dataclass
from datetime import datetime
from typing import Iterable, Optional, Sequence, Tuple

import numpy as np

from worker.persons.face_embedder import FaceEmbedder, best_face_embedding
from worker.persons.quality import FaceQuality

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class AttributionRecord:
    """One automatic attribution of a violation event to a person.

    ``person_id`` is the registry id (UUID) — the identity the swarm
    envelope and the coordinator work with. ``business_id`` is the
    operator's own id for the person: it is what the backend stores in
    ``violations.person_id`` and therefore what the attribution wire
    payload carries in its ``person_id`` field (the backend resolves it
    against the registry). ``match_source`` is "auto" for everything
    the worker produces — "manual" attributions are made by operators
    in the UI and never travel this path.
    """

    id: str
    event_id: str
    camera_id: str
    person_id: str
    person_match_confidence: float
    occurred_at: datetime
    match_source: str = "auto"
    business_id: str = ""


def _box_of(detection) -> Optional[Tuple[float, float, float, float]]:
    """A pixel box from a Detection (attributes) or a 4-sequence."""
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


class PersonAttributor:
    """Matches violation snapshots against the enrolled registry.

    One instance per worker, shared by every camera pipeline (the
    registry it reads is per-site). ``poster`` is anything with
    ``submit(record) -> bool``; ``registry`` a
    :class:`worker.persons.registry.PersonRegistry`; ``embedder`` a
    :class:`worker.persons.face_embedder.FaceEmbedder`.
    """

    def __init__(
        self,
        poster,
        registry,
        embedder: FaceEmbedder,
        quality: Optional[FaceQuality] = None,
        enabled: bool = False,
    ) -> None:
        self._poster = poster
        self._registry = registry
        self._embedder = embedder
        self._quality = quality or FaceQuality()
        self._enabled = bool(enabled)

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def active(self) -> bool:
        """True when a call could possibly attribute: on, models, people."""
        return self._enabled and self._embedder.available and len(self._registry) > 0

    def attribute_event(
        self,
        event_id: str,
        camera_id: str,
        image_bgr: Optional[np.ndarray],
        person_detections: Iterable,
        wall_now: datetime,
    ) -> Optional[AttributionRecord]:
        """Attribute one emitted violation event. None when unattributed.

        ``person_detections`` are the violating persons (the detector's
        objects, or plain ``(x1, y1, x2, y2)`` boxes). Returns the
        record when one was built AND accepted by the poster; the
        caller ignores the result either way. Never raises.
        """
        if not self.active or image_bgr is None:
            return None
        try:
            boxes = [b for b in (_box_of(d) for d in person_detections or ()) if b is not None]
            if not boxes:
                return None
            candidates = [
                cand for cand in self._embedder.faces(image_bgr)
                if any(
                    x1 <= cand.center[0] <= x2 and y1 <= cand.center[1] <= y2
                    for (x1, y1, x2, y2) in boxes
                )
            ]
            if not candidates:
                return None
            chosen = best_face_embedding(candidates, self._quality)
            if chosen is None:
                return None
            embedding, _face = chosen
            match = self._registry.match(embedding)
            if match is None:
                return None
            record = AttributionRecord(
                id=str(uuid.uuid4()),
                event_id=str(event_id),
                camera_id=str(camera_id),
                person_id=match.person_id,
                business_id=match.business_id,
                person_match_confidence=match.confidence,
                occurred_at=wall_now,
            )
            try:
                accepted = self._poster.submit(record)
            except Exception as exc:  # a poster must not raise, but the event path is not its hostage
                log.error("person attribution poster raised on event %s: %s", event_id, exc)
                accepted = False
            if not accepted:
                return None
            log.info(
                "violation %s attributed to %s (confidence %.3f)",
                event_id, match.business_id, match.confidence,
            )
            return record
        except Exception as exc:
            log.error("person attribution failed for event %s: %s", event_id, exc)
            return None

    def flush(self) -> None:
        """Best-effort delivery attempt (worker shutdown). Never raises."""
        try:
            self._poster.flush()
        except Exception as exc:
            log.error("person attribution flush failed: %s", exc)

    def stop(self) -> None:
        """Stop the poster's background delivery. Never raises."""
        try:
            self._poster.stop()
        except Exception as exc:
            log.error("person attribution poster stop failed: %s", exc)


def attributor_from_config(
    config, registry=None, poster=None, embedder=None
) -> PersonAttributor:
    """Build the attributor from a WorkerConfig — the supervisor's wiring.

    Mirrors ``learning.producer_from_config``: always returns an
    attributor (so pipeline wiring is unconditional), with the feature
    switched by ``PERSONS_ENABLED``. The registry defaults to the one
    the config-built cache maintains; the embedder defaults to the
    config-built factory result (the null adapter until face models
    are installed — see face_embedder's module docstring).
    """
    from worker.persons.quality import quality_from_config

    quality = quality_from_config(config)
    if registry is None:
        from worker.persons.registry import PersonRegistry

        registry = PersonRegistry(
            match_threshold=float(getattr(config, "persons_match_threshold", 0.35)),
            match_margin=float(getattr(config, "persons_match_margin", 0.05)),
        )
    if poster is None:
        from worker.persons.poster import attribution_poster_from_config

        # With the feature off the poster does not even start its
        # flusher thread: a default deployment gains no threads, no
        # spool and no behaviour from this package.
        poster = attribution_poster_from_config(
            config, autostart=bool(getattr(config, "persons_enabled", False))
        )
    if embedder is None:
        from worker.persons.face_embedder import create_face_embedder

        embedder = create_face_embedder(
            getattr(config, "persons_face_model_dir", "") or "", quality
        )
    return PersonAttributor(
        poster,
        registry,
        embedder,
        quality=quality,
        enabled=bool(getattr(config, "persons_enabled", False)),
    )
