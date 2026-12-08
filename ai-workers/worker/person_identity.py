import logging
import time
from typing import Callable, Dict, Iterable, List, Optional, Set, Tuple

logger = logging.getLogger(__name__)


class IdentityBook:
    """
    Per-camera identity state, shared between CameraPipeline and its
    collaborators: the identity coordinator (None or switched off means the
    anonymous path), who each track was matched to on the latest detection
    frame, and when each track was first seen.
    """

    def __init__(self, coordinator=None):
        self.coordinator = coordinator
        self.who: Dict[int, object] = {}
        self.first_seen: Dict[int, float] = {}


def role_of(book: IdentityBook, track_id: int, now: float) -> str:
    """worker = a face match to an enrolled employee (a lead to confirm). visitor = looked at for a while with
    matching on and an enrolled gallery, and no match. person = we cannot tell (matching off, no enrolled faces, or too early)."""
    who = book.who.get(track_id)
    if who is not None and who.employee_id:
        return "worker"
    idn = book.coordinator
    if (idn is not None and idn.active and idn.flags.face_matching and idn.engine is not None
            and idn.engine.available and len(idn.gallery) and now - book.first_seen.get(track_id, now) >= 4.0):
        return "visitor"
    return "person"


def identity_fields(book: IdentityBook, track_id: int) -> dict:
    """Only present while an admin switch is on. A face match is a lead for a person to confirm."""
    who = book.who.get(track_id)
    if who is None:
        return {}
    out = {"journey_id": who.journey_id}
    if who.employee_id:
        out.update({"employee_id": who.employee_id, "identity_confidence": round(float(who.score), 3)})
    return out


def is_violating(book: IdentityBook, track_id: int, alerted: set) -> bool:
    """True while this person raised an alert here, or their journey has an open incident on any camera."""
    if track_id in alerted:
        return True
    who = book.who.get(track_id)
    return bool(who is not None and book.coordinator is not None and book.coordinator.open_incident(who.journey_id) is not None)


class PersonIdentity:
    """
    Feeds tracked people to the identity coordinator and answers the
    overlay's per-person questions (role, identity fields, violation state,
    event lead). Extracted from CameraPipeline; behaviour unchanged.
    """

    def __init__(self, camera_id: str, book: IdentityBook, on_follow: Callable[[int, float], None]):
        self.camera_id = camera_id
        self.book = book
        self._on_follow = on_follow  # called with (journey_id, now) for each matched person

    def observe(self, frame, people: List) -> None:
        """Matches this frame's people against the gallery and records who is who.
        A no-op beyond clearing last frame's matches when identity is off."""
        book = self.book
        book.who = {}
        identity = book.coordinator
        if identity is not None and identity.active:
            now = time.monotonic()
            for d in people:
                crop = frame[max(int(d.y1), 0):max(int(d.y2), 0), max(int(d.x1), 0):max(int(d.x2), 0)]
                who = identity.observe(self.camera_id, int(d.track_id), crop, now)
                if who is not None:
                    book.who[int(d.track_id)] = who
                    self._on_follow(who.journey_id, now)
            for inc in identity.tick(now):
                logger.info("Incident %s closed (%s)", inc.incident_id, inc.end_reason)

    def note_seen(self, people: List, in_zone_ids: Set[int], now: float) -> None:
        """Remembers when each visible track was first seen; forgets tracks that are long gone."""
        first_seen = self.book.first_seen
        for d in people:
            first_seen.setdefault(int(d.track_id), now)
        if len(first_seen) > 500:  # forget tracks that are long gone
            self.book.first_seen = {t: v for t, v in first_seen.items() if now - v < 600 or t in in_zone_ids}

    def role_of(self, track_id: int, now: float) -> str:
        return role_of(self.book, track_id, now)

    def identity_fields(self, track_id: int) -> dict:
        return identity_fields(self.book, track_id)

    def is_violating(self, track_id: int, alerted: set) -> bool:
        return is_violating(self.book, track_id, alerted)

    def lead_for(self, dets) -> Tuple[str, float]:
        """(employee_id, score) of the first matched person, or ("", 0.0). Only a lead to confirm."""
        identity = self.book.coordinator
        if identity is None or not identity.active:
            return "", 0.0
        for d in dets:
            who = self.book.who.get(int(getattr(d, "track_id", -1)))
            identity.violation(self.camera_id, int(getattr(d, "track_id", -1)), time.monotonic())
            if who is not None and who.employee_id:
                return who.employee_id, min(1.0, max(0.0, float(who.score)))  # float rounding can exceed 1
        return "", 0.0
