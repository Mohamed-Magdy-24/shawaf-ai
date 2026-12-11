"""The enrolled-person registry: the edge agent's in-memory copy.

Spec (PERSON_IDENTITY_AND_REPORTS): enrollment is manual only — a
person exists here solely because an operator enrolled them in the UI
with an ID, a name and a photo. The backend owns the registry (persons
table, migration 00036; embeddings encrypted at rest there). The edge
agent's half, this module:

- **fetches** the site's registry from edged over the worker channel
  (``GET /api/v1/edge/person-registry``, worker Bearer token — the same
  transport discipline as every other edge reporter), receiving
  embeddings decrypted for in-memory use only;
- **holds them in memory only** — no file in this module is ever opened
  for writing; embeddings live in numpy arrays in this process and are
  gone when it exits;
- **re-syncs** on a config poll interval (``PERSONS_REGISTRY_POLL_SEC``)
  and immediately when :meth:`PersonRegistryCache.notify_changed` is
  called (the change-notification hook for the backend half to poke);
- **matches** a query embedding by cosine similarity against every
  enrolled embedding, under a configurable threshold and ambiguity
  margin — both from ``WorkerConfig``, never hardcoded.

Fetch contract (the backend half implements the other side)::

    GET /api/v1/edge/person-registry?site_id=<uuid>
    Authorization: Bearer <worker shared secret>   (workerAuthMiddleware)
    Answer: 200 {
      "site_id": "<uuid>",
      "version": "<opaque version string>",
      "persons": [
        {"person_id": "<uuid>", "business_id": "E-104",
         "full_name": "…", "embeddings": ["<base64>", …]},
        …
      ]
    }

Role rules (ROLE_BASED_RULES spec s.5.1) extend the same document —
identity and rules must apply atomically, so there is no second
endpoint: persons gain ``role_id``; ``visits`` carries active,
unexpired visit entries (temporary embedding, Visitor role,
``allowed_zone_ids``, ``valid_from``/``valid_until``); ``roles`` / ``rules`` /
``unknown_alerts.severity_by_zone_type`` / ``mode`` carry the matrix
and rollout mode, parsed by ``worker.persons.roles``. A document
without that section (a pre-roles backend) parses to mode off and an
empty matrix: legacy behaviour, never invented rules. Visit
embeddings are memory-only exactly like person embeddings and are
dropped from the match pool the moment they expire.

One embedding on the wire is base64 (standard alphabet) of the
vector's float32 components in little-endian order — 4*len(vector)
bytes before encoding; the backend's sync handler documents the same
encoding. Persons the backend holds no embedding for are omitted from
the document entirely.

A sync whose ``version`` equals the held one is a no-op. A malformed
document — or one naming a different site — keeps the previous registry
untouched: a bad fetch must never wipe the identities the agent already
holds, and must never import another site's people. Malformed person
entries are skipped individually, with a warning, in the counting
package's fail-off voice.
"""

import base64
import binascii
import logging
import math
import threading
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from typing import Callable, List, Optional, Sequence, Tuple

import numpy as np

from worker.persons.roles import RoleRulesDocument, parse_role_rules

log = logging.getLogger(__name__)

#: The registry document path on edged, behind workerAuthMiddleware.
REGISTRY_PATH = "/api/v1/edge/person-registry"

# Bounds mirroring the persons table (migration 00036): a UUID person id,
# a short operator-chosen business id, a bounded display name, and a
# bounded number of enrollment embeddings per person.
MAX_BUSINESS_ID_LEN = 64
MAX_FULL_NAME_LEN = 200
MAX_EMBEDDINGS_PER_PERSON = 8
MAX_PERSONS = 10000
MAX_VISITS = 2000
MAX_ALLOWED_ZONES_PER_VISIT = 256


def _normalise(v: np.ndarray) -> np.ndarray:
    v = np.asarray(v, dtype=np.float32)
    n = float(np.linalg.norm(v))
    return v / n if n > 0 else v


@dataclass(frozen=True)
class EnrolledPerson:
    """One registry entry: identity fields plus unit-norm embeddings.

    ``role_id`` is the person's assigned role (ROLE_BASED_RULES s.1.2);
    empty when the document predates roles or carries none — the role
    evaluator refuses to judge a role it does not hold.
    """

    person_id: str
    business_id: str
    full_name: str
    embeddings: Tuple[np.ndarray, ...]
    role_id: str = ""


@dataclass(frozen=True)
class VisitEntry:
    """One active visit's temporary recognition entry (spec s.3.6).

    Relayed only while the visit is active; the worker additionally
    refuses it at match time outside ``[valid_from, valid_until]``,
    so a stale document can never extend a visit. The embedding is
    memory-only and dies with the document swap or the process.
    """

    visit_id: str
    role_id: str
    embeddings: Tuple[np.ndarray, ...]
    expires_at: datetime
    valid_from: Optional[datetime] = None
    allowed_zone_ids: Tuple[str, ...] = ()
    visitor_name: str = ""


@dataclass(frozen=True)
class IdentityMatch:
    """A match against enrolled persons plus active visits.

    ``kind`` is "person" or "visit". For a person, ``person_id`` /
    ``business_id`` name them; for a visit, ``visit_id`` does and
    ``allowed_zone_ids`` carries the visit's optional zone list.
    ``role_id`` is what the role evaluator judges either way.
    """

    kind: str
    role_id: str
    confidence: float
    person_id: str = ""
    business_id: str = ""
    full_name: str = ""
    visit_id: str = ""
    allowed_zone_ids: Tuple[str, ...] = ()


@dataclass(frozen=True)
class PersonMatch:
    """A registry match: who, and the cosine confidence that says so."""

    person_id: str
    business_id: str
    full_name: str
    confidence: float
    role_id: str = ""


class PersonRegistry:
    """The in-memory registry plus the matcher. Thread-safe swaps.

    Matching mirrors ``worker.identity.Gallery.match``'s semantics —
    a person's score is the best cosine over their enrollment
    embeddings; the best person must clear the threshold AND beat the
    runner-up by the margin, or the answer is None (ambiguous). An
    unknown person stays unknown: this class never invents an identity.
    """

    def __init__(self, match_threshold: float = 0.35, match_margin: float = 0.05) -> None:
        if not 0.0 <= float(match_threshold) <= 1.0:
            raise ValueError(f"match_threshold must be within [0, 1], got {match_threshold!r}")
        if not 0.0 <= float(match_margin) <= 1.0:
            raise ValueError(f"match_margin must be within [0, 1], got {match_margin!r}")
        self._threshold = float(match_threshold)
        self._margin = float(match_margin)
        self._lock = threading.Lock()
        self._persons: Tuple[EnrolledPerson, ...] = ()
        self._visits: Tuple[VisitEntry, ...] = ()
        self._role_document = RoleRulesDocument()
        self._version = ""
        self._dim = 0

    def __len__(self) -> int:
        with self._lock:
            return len(self._persons)

    @property
    def version(self) -> str:
        with self._lock:
            return self._version

    @property
    def role_document(self) -> RoleRulesDocument:
        """The held roles/rules/mode section (mode off until synced)."""
        with self._lock:
            return self._role_document

    @property
    def visits(self) -> Tuple[VisitEntry, ...]:
        with self._lock:
            return self._visits

    def replace_all(
        self,
        persons: Sequence[EnrolledPerson],
        version: str,
        visits: Sequence[VisitEntry] = (),
        role_document: Optional[RoleRulesDocument] = None,
    ) -> None:
        """Atomically swap the whole registry (a sync is all-or-nothing).

        Persons, visits and the role matrix swap together: a person
        reassigned to Management, or a visit just marked, must never
        evaluate against yesterday's matrix (spec s.5.1).
        """
        dim = 0
        for entry in list(persons) + list(visits):
            for emb in entry.embeddings:
                dim = dim or int(emb.shape[0])
        with self._lock:
            self._persons = tuple(persons)
            self._visits = tuple(visits)
            self._role_document = role_document or RoleRulesDocument(version=str(version))
            self._version = str(version)
            self._dim = dim

    def match(self, embedding: np.ndarray) -> Optional[PersonMatch]:
        """Best enrolled person for a query embedding, or None.

        None when the registry is empty, the query's dimension differs
        from the registry's, the best score is below threshold, or the
        runner-up is within the ambiguity margin of the best.
        """
        with self._lock:
            persons, dim = self._persons, self._dim
        if not persons or dim == 0:
            return None
        q = _normalise(embedding)
        if q.shape[0] != dim:
            return None
        scored = []
        for person in persons:
            score = max(float(q @ emb) for emb in person.embeddings)
            scored.append((score, person))
        scored.sort(key=lambda item: -item[0])
        best_score, best = scored[0]
        if best_score < self._threshold:
            return None
        if len(scored) > 1 and best_score - scored[1][0] < self._margin:
            log.info(
                "person match ambiguous: %s at %.3f vs %s at %.3f (margin %.3f); no attribution",
                best.business_id, best_score, scored[1][1].business_id, scored[1][0], self._margin,
            )
            return None
        return PersonMatch(
            person_id=best.person_id,
            business_id=best.business_id,
            full_name=best.full_name,
            confidence=best_score,
            role_id=best.role_id,
        )

    def match_identity(
        self, embedding: np.ndarray, now: Optional[datetime] = None
    ) -> Tuple[Optional[IdentityMatch], bool]:
        """Match against enrolled persons plus active visits.

        Returns ``(match, ambiguous)``. The pool is combined — a
        visitor and an enrolled person compete on the same threshold
        and ambiguity margin, so a face close to both names nobody.
        ``ambiguous`` distinguishes "usable face, no safe answer"
        (the caller treats it as not identifiable) from a plain
        no-match (not enrolled). Expired visits never match, however
        stale the held document is.
        """
        moment = now or datetime.now(timezone.utc)
        with self._lock:
            persons, visits, dim = self._persons, self._visits, self._dim
        if dim == 0 or (not persons and not visits):
            return None, False
        q = _normalise(embedding)
        if q.shape[0] != dim:
            return None, False
        scored = []
        for person in persons:
            score = max(float(q @ emb) for emb in person.embeddings)
            scored.append((score, IdentityMatch(
                kind="person", role_id=person.role_id, confidence=score,
                person_id=person.person_id, business_id=person.business_id,
                full_name=person.full_name,
            )))
        for visit in visits:
            if visit.expires_at <= moment:
                continue
            if visit.valid_from is not None and moment < visit.valid_from:
                continue
            score = max(float(q @ emb) for emb in visit.embeddings)
            scored.append((score, IdentityMatch(
                kind="visit", role_id=visit.role_id, confidence=score,
                visit_id=visit.visit_id,
                allowed_zone_ids=visit.allowed_zone_ids,
                full_name=visit.visitor_name,
            )))
        if not scored:
            return None, False
        scored.sort(key=lambda item: -item[0])
        best_score, best = scored[0]
        if best_score < self._threshold:
            return None, False
        if len(scored) > 1 and best_score - scored[1][0] < self._margin:
            log.info(
                "identity match ambiguous: %s at %.3f vs runner-up at %.3f "
                "(margin %.3f); no identity",
                best.business_id or best.visit_id, best_score,
                scored[1][0], self._margin,
            )
            return None, True
        return best, False


def _decode_wire_embedding(raw: object) -> Optional[np.ndarray]:
    """One wire embedding: base64 of little-endian float32 components."""
    if not isinstance(raw, str) or not raw:
        return None
    try:
        data = base64.b64decode(raw, validate=True)
    except (binascii.Error, ValueError):
        return None
    if not data or len(data) % 4 != 0:
        return None
    vec = _normalise(np.frombuffer(data, dtype="<f4").astype(np.float32))
    if not np.all(np.isfinite(vec)) or float(np.linalg.norm(vec)) == 0.0:
        return None
    return vec


def _parse_embedding_list(value: object) -> Optional[Tuple[np.ndarray, ...]]:
    if not isinstance(value, (list, tuple)) or not value or len(value) > MAX_EMBEDDINGS_PER_PERSON:
        return None
    out = []
    dim = 0
    for raw in value:
        vec = _decode_wire_embedding(raw)
        if vec is None:
            return None
        if dim and vec.shape[0] != dim:
            return None
        dim = int(vec.shape[0])
        out.append(vec)
    return tuple(out)


def _parse_person(entry: object) -> Optional[EnrolledPerson]:
    if not isinstance(entry, dict):
        log.warning("person registry entry ignored: not an object: %r", entry)
        return None
    person_id = entry.get("person_id")
    try:
        uuid.UUID(str(person_id))
    except (ValueError, AttributeError, TypeError):
        log.warning("person registry entry ignored: person_id is not a UUID: %r", person_id)
        return None
    business_id = entry.get("business_id")
    if not isinstance(business_id, str) or not business_id or len(business_id) > MAX_BUSINESS_ID_LEN:
        log.warning("person registry entry ignored: invalid business_id: %r", business_id)
        return None
    full_name = entry.get("full_name")
    if not isinstance(full_name, str) or len(full_name) > MAX_FULL_NAME_LEN:
        log.warning("person registry entry ignored: invalid full_name: %r", full_name)
        return None
    embeddings = _parse_embedding_list(entry.get("embeddings"))
    if embeddings is None:
        log.warning("person registry entry ignored: no usable embeddings for %s", business_id)
        return None
    role_id = entry.get("role_id")
    return EnrolledPerson(
        person_id=str(person_id), business_id=business_id,
        full_name=full_name, embeddings=embeddings,
        role_id=role_id if isinstance(role_id, str) and len(role_id) <= 128 else "",
    )


def _parse_expiry(value: object) -> Optional[datetime]:
    try:
        stamp = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except (ValueError, TypeError):
        return None
    return stamp if stamp.tzinfo is not None else None


def _parse_visit(entry: object) -> Optional[VisitEntry]:
    """One active-visit entry. Anything unusable is skipped, never
    guessed: a visit without a parseable expiry must not become a
    permanent recognition entry."""
    if not isinstance(entry, dict):
        log.warning("visit entry ignored: not an object: %r", entry)
        return None
    visit_id = entry.get("visit_id")
    try:
        uuid.UUID(str(visit_id))
    except (ValueError, AttributeError, TypeError):
        log.warning("visit entry ignored: visit_id is not a UUID: %r", visit_id)
        return None
    role_id = entry.get("role_id")
    if not isinstance(role_id, str) or not role_id or len(role_id) > 128:
        log.warning("visit entry ignored: invalid role_id: %r", role_id)
        return None
    # Merged slice-1 relay shape: valid_from / valid_until (RFC3339).
    # expires_at is accepted as a fallback for a pre-merge backend.
    expires_at = _parse_expiry(entry.get("valid_until") or entry.get("expires_at"))
    if expires_at is None:
        log.warning("visit entry ignored: unparseable valid_until: %r",
                    entry.get("valid_until") or entry.get("expires_at"))
        return None
    valid_from = None
    if entry.get("valid_from") is not None:
        valid_from = _parse_expiry(entry.get("valid_from"))
        if valid_from is None:
            log.warning("visit entry ignored: unparseable valid_from: %r",
                        entry.get("valid_from"))
            return None
    embeddings = _parse_embedding_list(entry.get("embeddings"))
    if embeddings is None:
        log.warning("visit entry ignored: no usable embeddings for %s", visit_id)
        return None
    allowed_raw = entry.get("allowed_zone_ids")
    allowed: Tuple[str, ...] = ()
    if allowed_raw is not None:
        if (
            not isinstance(allowed_raw, list)
            or len(allowed_raw) > MAX_ALLOWED_ZONES_PER_VISIT
            or not all(isinstance(z, str) and z and len(z) <= 128 for z in allowed_raw)
        ):
            log.warning("visit entry ignored: invalid allowed_zone_ids: %r", allowed_raw)
            return None
        allowed = tuple(allowed_raw)
    visitor_name = entry.get("visitor_name")
    return VisitEntry(
        visit_id=str(visit_id),
        role_id=role_id,
        embeddings=embeddings,
        expires_at=expires_at,
        valid_from=valid_from,
        allowed_zone_ids=allowed,
        visitor_name=visitor_name if isinstance(visitor_name, str)
        and len(visitor_name) <= MAX_FULL_NAME_LEN else "",
    )


@dataclass(frozen=True)
class ParsedRegistry:
    """One whole registry document, parsed (persons + roles section)."""

    persons: List[EnrolledPerson]
    visits: List[VisitEntry]
    role_document: RoleRulesDocument
    version: str


def parse_registry_document(
    document: object, expected_site_id: str = ""
) -> Optional[Tuple[List[EnrolledPerson], str]]:
    """Parse one registry document into (persons, version), or None.

    The pre-roles shape, kept for existing callers; the cache uses
    :func:`parse_registry_document_full`.
    """
    parsed = parse_registry_document_full(document, expected_site_id)
    if parsed is None:
        return None
    return parsed.persons, parsed.version


def parse_registry_document_full(
    document: object, expected_site_id: str = ""
) -> Optional[ParsedRegistry]:
    """Parse one registry document whole, or None to keep the held one.

    None — keep the previous registry — when the document is not an
    object, names a different site than ``expected_site_id`` (when one
    is configured), or carries more entries than the bound. Individual
    bad entries are skipped, not fatal. The roles section degrades
    entry by entry inside ``parse_role_rules``; its absence is mode
    off, never a refused document.
    """
    if not isinstance(document, dict):
        log.warning("person registry sync ignored: document is not an object")
        return None
    site_id = document.get("site_id")
    if expected_site_id and site_id is not None and str(site_id) != expected_site_id:
        log.warning(
            "person registry sync refused: document is for site %s, this worker serves %s",
            site_id, expected_site_id,
        )
        return None
    raw_persons = document.get("persons")
    if not isinstance(raw_persons, list):
        log.warning("person registry sync ignored: persons is not a list")
        return None
    if len(raw_persons) > MAX_PERSONS:
        log.warning("person registry sync ignored: %d persons exceeds the bound", len(raw_persons))
        return None
    persons = []
    dim = 0
    for entry in raw_persons:
        person = _parse_person(entry)
        if person is None:
            continue
        pdim = int(person.embeddings[0].shape[0])
        if dim and pdim != dim:
            log.warning(
                "person registry entry ignored: embedding dimension %d != registry dimension %d (%s)",
                pdim, dim, person.business_id,
            )
            continue
        dim = dim or pdim
        persons.append(person)
    visits = []
    raw_visits = document.get("visits")
    if isinstance(raw_visits, list) and len(raw_visits) <= MAX_VISITS:
        for entry in raw_visits:
            visit = _parse_visit(entry)
            if visit is None:
                continue
            vdim = int(visit.embeddings[0].shape[0])
            if dim and vdim != dim:
                log.warning(
                    "visit entry ignored: embedding dimension %d != registry dimension %d (%s)",
                    vdim, dim, visit.visit_id,
                )
                continue
            dim = dim or vdim
            visits.append(visit)
    elif raw_visits is not None:
        log.warning("visits section ignored: not a bounded list")
    version = document.get("version")
    version = "" if version is None else str(version)
    return ParsedRegistry(
        persons=persons,
        visits=visits,
        role_document=parse_role_rules(document, version),
        version=version,
    )


class PersonRegistryCache:
    """Keeps a :class:`PersonRegistry` synced with edged.

    ``fetch`` is a zero-arg callable returning the registry document
    (injectable for tests; in production it is an ``http_get`` against
    edged, built by :func:`registry_cache_from_config`). The poll loop
    is a daemon thread started explicitly; :meth:`notify_changed` wakes
    it for an immediate re-sync. Nothing here touches the disk.
    """

    def __init__(
        self,
        registry: PersonRegistry,
        fetch: Callable[[], object],
        poll_sec: float = 60.0,
        site_id: str = "",
    ) -> None:
        if float(poll_sec) <= 0:
            raise ValueError(f"poll_sec must be positive, got {poll_sec!r}")
        self._registry = registry
        self._fetch = fetch
        self._poll_sec = float(poll_sec)
        self._site_id = site_id
        self._wake = threading.Event()
        self._stop = threading.Event()
        self._thread: Optional[threading.Thread] = None

    @property
    def registry(self) -> PersonRegistry:
        return self._registry

    def sync_once(self) -> bool:
        """Fetch and apply one document. True when the registry changed.

        Never raises: a transport failure or a refused document leaves
        the held registry exactly as it was.
        """
        try:
            document = self._fetch()
        except Exception as exc:
            log.warning("person registry sync failed (keeping current registry): %s", exc)
            return False
        parsed = parse_registry_document_full(document, self._site_id)
        if parsed is None:
            return False
        if parsed.version and parsed.version == self._registry.version:
            return False
        self._registry.replace_all(
            parsed.persons, parsed.version,
            visits=parsed.visits, role_document=parsed.role_document,
        )
        log.info(
            "person registry synced: %d persons, %d visits, role mode %s (version %s)",
            len(parsed.persons), len(parsed.visits),
            parsed.role_document.mode, parsed.version or "?",
        )
        return True

    def notify_changed(self) -> None:
        """Change notification: wake the poll loop for an immediate sync."""
        self._wake.set()

    def start(self) -> None:
        if self._thread is not None and self._thread.is_alive():
            return
        self._stop.clear()
        self._thread = threading.Thread(target=self._loop, daemon=True, name="person-registry-sync")
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()
        self._wake.set()
        if self._thread is not None and self._thread.is_alive():
            self._thread.join(timeout=2)
        self._thread = None

    def _loop(self) -> None:
        while not self._stop.is_set():
            self.sync_once()
            self._wake.wait(self._poll_sec)
            self._wake.clear()


def registry_cache_from_config(
    config, registry: Optional[PersonRegistry] = None, fetch: Optional[Callable[[], object]] = None
) -> Optional[PersonRegistryCache]:
    """Build the cache from a WorkerConfig, or None when persons are off.

    The fetch targets ``EDGED_HTTP_ADDR`` + :data:`REGISTRY_PATH` with
    the worker's shared-secret token, via ``worker.edge_http.http_get``
    (imported lazily). The site id travels as the ``site_id`` query
    parameter — the backend binds a site-scoped token to its site and
    refuses any other, and with the global token the parameter names
    the site whose registry is being synced. With no edged address (or
    no site id) the cache still exists — every sync simply fails soft
    and the registry stays empty — so the wiring shape never depends on
    deployment order.
    """
    if not getattr(config, "persons_enabled", False):
        return None
    if registry is None:
        registry = PersonRegistry(
            match_threshold=float(getattr(config, "persons_match_threshold", 0.35)),
            match_margin=float(getattr(config, "persons_match_margin", 0.05)),
        )
    if fetch is None:
        import os

        base = (os.getenv("EDGED_HTTP_ADDR", "") or "").strip().rstrip("/")
        if base and "://" not in base:
            base = "http://" + base
        url = base + REGISTRY_PATH if base else ""
        site_id = getattr(config, "site_id", "") or ""
        if url and site_id:
            url = url + "?site_id=" + site_id
        token = config.shared_secret_token

        def fetch() -> object:  # noqa: F811 - the production fetch
            if not url:
                raise RuntimeError("EDGED_HTTP_ADDR is not configured")
            from worker.edge_http import http_get

            return http_get(url, token)

    return PersonRegistryCache(
        registry,
        fetch,
        poll_sec=float(getattr(config, "persons_registry_poll_sec", 60.0)),
        site_id=getattr(config, "site_id", "") or "",
    )
