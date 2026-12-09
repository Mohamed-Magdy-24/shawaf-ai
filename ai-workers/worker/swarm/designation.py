"""Designated-person tracking: following one identity across cameras.

Spec (PERSON_IDENTITY_AND_REPORTS, designated-person tracking): from a
person profile or a live violation, an operator designates a person;
the swarm follows that identity across cameras and the UI shows the
live path — current camera, trail of cameras with timestamps.

The coordinator half of that feature lives here, as data plus the
matching rule; the coordinator itself only calls the hook
(``Coordinator._note_designated``) after an ingest resolves an event's
global identity:

- A designation names its target one of two ways: a registry
  ``person_id`` (events the edge attributor stamped with that id —
  see events.py — identify the person; the coordinator then follows
  the global identity those events resolved to), or a ``global_id``
  (an appearance cluster: the anonymous-but-trackable identity).
- Following survives merging by construction: identities are compared
  through the coordinator's link resolution, so when the designated
  identity is absorbed into another, the designation follows the
  survivor — the trail continues instead of ending at the merge.
- A designation is **time-boxed** (spec): ``expires_at`` is compared
  against event time — never a wall clock — so behaviour stays a
  deterministic function of the event stream, like every other
  coordinator decision. Past expiry, updates simply stop.
- Each match emits a :class:`PositionUpdate`: the identity, the
  camera, the event time, the floor position when known, and the
  camera's ``ptz_capable`` flag from the topology. The flag is a
  passthrough for the UI's zoom affordance — this package contains no
  PTZ actuation, and the camera layer has no ONVIF control path yet;
  moving a camera is adoption work, not something faked here.
- Designations are operator state, not event state: they are **not**
  persisted in the store and do not survive a coordinator restore.
  The UI re-issues a designation after a restart, and its expiry
  bounds how long a forgotten one can linger.
"""

import uuid
from dataclasses import dataclass
from typing import Dict, Optional, Tuple


@dataclass(frozen=True)
class TrackDesignation:
    """One operator's instruction to follow one identity.

    Exactly one target: ``person_id`` (a registry identity, matched
    against event-carried ids) or ``global_id`` (an appearance
    cluster). ``designated_at``/``expires_at`` are event-clock epoch
    seconds; ``expires_at=None`` means the designation runs until it
    is cleared — callers should still pass an expiry (the spec's
    time-box), this only keeps the type honest.
    """

    designation_id: str
    person_id: Optional[str] = None
    global_id: Optional[str] = None
    designated_at: float = 0.0
    expires_at: Optional[float] = None

    def __post_init__(self) -> None:
        if bool(self.person_id) == bool(self.global_id):
            raise ValueError("a designation names exactly one target: person_id or global_id")
        if self.expires_at is not None and self.expires_at <= self.designated_at:
            raise ValueError("expires_at must be after designated_at")

    @classmethod
    def for_person(
        cls, person_id: str, at: float, ttl_sec: Optional[float] = None
    ) -> "TrackDesignation":
        return cls(
            designation_id=str(uuid.uuid4()),
            person_id=person_id,
            designated_at=float(at),
            expires_at=(float(at) + float(ttl_sec)) if ttl_sec is not None else None,
        )

    @classmethod
    def for_global(
        cls, global_id: str, at: float, ttl_sec: Optional[float] = None
    ) -> "TrackDesignation":
        return cls(
            designation_id=str(uuid.uuid4()),
            global_id=global_id,
            designated_at=float(at),
            expires_at=(float(at) + float(ttl_sec)) if ttl_sec is not None else None,
        )

    def live_at(self, at: float) -> bool:
        """True when an event at this time is inside the designation."""
        return self.expires_at is None or at <= self.expires_at


@dataclass(frozen=True)
class PositionUpdate:
    """One sighting of the designated identity, for the UI's trail.

    ``global_id`` is the resolved (root) identity at sighting time —
    after a merge it is the survivor's id, which is what makes the
    trail continuous across merges.
    """

    designation_id: str
    global_id: str
    camera_id: str
    observed_at: float
    floor_position: Optional[Tuple[float, float]] = None
    ptz_capable: bool = False
    person_id: Optional[str] = None

    def to_dict(self) -> Dict[str, object]:
        return {
            "designation_id": self.designation_id,
            "global_id": self.global_id,
            "camera_id": self.camera_id,
            "observed_at": self.observed_at,
            "floor_position": (
                list(self.floor_position) if self.floor_position is not None else None
            ),
            "ptz_capable": self.ptz_capable,
            "person_id": self.person_id,
        }
