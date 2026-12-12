"""Dwell episodes: how long a person stayed behind a dwell door.

Spec (PERSON_IDENTITY_AND_REPORTS, bathroom/dwell doors): an operator
marks a door as kind **dwell** with a per-door threshold. The zones_v2
dual-tripwire door machine (:class:`worker.zones_v2.doors.Door`) already
decides what an entry and an exit are — an approach is neither — so this
module does no geometry at all. It consumes ``DoorEvent``s for dwell
doors and turns an entry/exit pair into one **dwell episode**:

- entry opens the episode; exit closes it;
- ``duration_sec`` is measured on the door machine's monotonic clock,
  so wall-clock adjustments never stretch or shrink a stay;
- ``over_threshold`` is duration strictly greater than the door's
  threshold;
- the episode names the identified ``person_id`` when the caller's
  resolver knows the track, else the anonymous ``cluster_ref`` — so an
  episode recorded before enrollment re-attributes to the person when
  they are enrolled and linked later (history follows the person).
  ``person_id`` here is the person's **business id**: it is the key
  ``dwell_episodes.person_id`` stores on the backend, so the resolver
  must answer in business ids, not registry UUIDs.

Counting is by the door only. There is no sensor, camera or inference
inside the room; nothing in this module can see past the tripwires.

Delivery is through :class:`worker.persons.poster.DwellPoster`:
``observe`` only ever calls ``poster.submit`` (spool + queue) — it
never posts inline, so a slow edged cannot stall the frame loop that
feeds the door machine (the security pass's synchronous-flush lesson).

Episodes whose track vanishes without an exit (camera restarted, track
lost) are closed by :meth:`DwellTracker.close_stale` under a
configurable age cap, with ``end_reason="track_lost"`` and the duration
measured to the last time the door machine saw the track — reported
honestly as an estimate, never silently dropped and never presented as
an observed exit. Worker shutdown closes the rest via
:meth:`DwellTracker.close_all`.
"""

import json
import logging
import uuid
from dataclasses import dataclass
from datetime import datetime, timedelta
from typing import Callable, Dict, List, Optional, Tuple

log = logging.getLogger(__name__)

#: Default age cap for an open episode before close_stale ends it.
DEFAULT_MAX_OPEN_SEC = 4 * 3600.0

#: Identity resolver: (door_id, track_id) -> (person_id, cluster_ref),
#: either element possibly None. ``person_id`` is the person's business
#: id (see the module docstring). Supplied by the caller — the tracker
#: itself knows nothing about registries or journeys.
IdentityResolver = Callable[[str, int], Tuple[Optional[str], Optional[str]]]

#: Role verdict provider: (door_id, track_id, duration_sec,
#: door_threshold_sec, entered_wall) -> DwellRoleVerdict or None.
#: Supplied by the role-rule engine (slice 6); None = no role verdict
#: (feature off / unknown person — unknowns never dwell-violate).
RoleVerdictProvider = Callable[
    [str, int, float, float, datetime], Optional["DwellRoleVerdict"]
]


@dataclass(frozen=True)
class DwellDoorConfig:
    """One dwell door: its threshold and where its episodes belong.

    ``alert_inbox`` mirrors the spec's per-door setting (over-threshold
    episodes may also raise an inbox alert); the worker only records
    the flag on the episode stream — whether an alert is raised is the
    backend's decision, so the flag is carried, not acted on, here.
    """

    door_id: str
    threshold_sec: float
    camera_id: str = ""
    alert_inbox: bool = False


def parse_dwell_doors(text: str) -> Dict[str, DwellDoorConfig]:
    """Parse PERSONS_DWELL_DOORS_JSON into {door_id: DwellDoorConfig}.

    Accepted per entry: a bare number (threshold seconds) or an object
    ``{"threshold_sec": n, "camera_id": "…", "alert_inbox": bool}``.
    Malformed entries are logged and skipped; broken JSON yields no
    doors — dwell fails OFF, never sideways (the parse_production_lines
    discipline).
    """
    if not text:
        return {}
    try:
        raw = json.loads(text)
    except (ValueError, TypeError) as exc:
        log.warning("PERSONS_DWELL_DOORS_JSON ignored: not valid JSON: %s", exc)
        return {}
    if not isinstance(raw, dict):
        log.warning("PERSONS_DWELL_DOORS_JSON ignored: top level is not an object")
        return {}
    doors: Dict[str, DwellDoorConfig] = {}
    for door_id, entry in raw.items():
        if not isinstance(door_id, str) or not door_id or len(door_id) > 128:
            log.warning("dwell door ignored: invalid door id %r", door_id)
            continue
        threshold = entry.get("threshold_sec") if isinstance(entry, dict) else entry
        try:
            threshold_sec = float(threshold)  # type: ignore[arg-type]
        except (TypeError, ValueError):
            log.warning("dwell door %s ignored: threshold is not a number: %r", door_id, entry)
            continue
        if not 0.0 < threshold_sec:
            log.warning("dwell door %s ignored: threshold must be positive: %r", door_id, entry)
            continue
        camera_id = ""
        alert_inbox = False
        if isinstance(entry, dict):
            cam = entry.get("camera_id")
            if isinstance(cam, str) and len(cam) <= 128:
                camera_id = cam
            alert_inbox = entry.get("alert_inbox") is True
        doors[door_id] = DwellDoorConfig(
            door_id=door_id, threshold_sec=threshold_sec,
            camera_id=camera_id, alert_inbox=alert_inbox,
        )
    return doors


@dataclass(frozen=True)
class DwellRoleVerdict:
    """The role-rule judgement on one closed stay (spec s.2.4).

    ``limit_sec`` None = the role has no limit; ``over_limit`` is the
    enforceable fact, distinct from the door-only ``over_threshold``
    on the episode. ``rule_code`` is "dwell_over_limit" when over.
    """

    limit_sec: Optional[float]
    over_limit: bool
    role_id: str = ""
    role_name: str = ""
    rule_code: str = ""
    rules_version: str = ""
    person_business_id: str = ""


@dataclass(frozen=True)
class DwellEpisode:
    """One closed dwell episode — the dwell_episodes row, worker half.

    ``entered_at``/``exited_at`` are wall-clock for reporting;
    ``duration_sec`` comes from the monotonic door clock. ``end_reason``
    is "exit" for an observed exit, "track_lost" for a stale close,
    "shutdown" for a worker stop, "superseded" when a track re-entered
    without an observed exit (the door machine was reset mid-stay).
    """

    id: str
    door_id: str
    camera_id: str
    person_id: Optional[str]
    cluster_ref: Optional[str]
    entered_at: datetime
    exited_at: datetime
    duration_sec: float
    over_threshold: bool
    end_reason: str
    # Role-rule verdict (slice 6). Defaults preserve the legacy
    # episode exactly: no limit recorded, over_limit mirrors the
    # door threshold, no role snapshot.
    limit_sec: Optional[float] = None
    over_limit: bool = False
    role_id: str = ""
    role_name: str = ""
    rule_code: str = ""
    rules_version: str = ""


@dataclass
class _OpenEpisode:
    episode_id: str
    door_id: str
    track_id: int
    entered_mono: float
    entered_wall: datetime
    last_seen_mono: float
    person_id: Optional[str] = None
    cluster_ref: Optional[str] = None


class DwellTracker:
    """Turns door events for dwell doors into delivered episodes.

    One instance per worker. ``poster`` is anything with
    ``submit(episode) -> bool`` (the :class:`DwellPoster` in
    production). The tracker is fed by whoever runs the door machines —
    the zones_v2 adoption in the pipeline — and is inert until then:
    with no doors configured, or the feature off, ``observe`` is a
    no-op and nothing is delivered.
    """

    def __init__(
        self,
        poster,
        doors: Optional[Dict[str, DwellDoorConfig]] = None,
        enabled: bool = False,
        max_open_sec: float = DEFAULT_MAX_OPEN_SEC,
        resolver: Optional[IdentityResolver] = None,
        role_verdict: Optional[RoleVerdictProvider] = None,
    ) -> None:
        if float(max_open_sec) <= 0:
            raise ValueError(f"max_open_sec must be positive, got {max_open_sec!r}")
        self._poster = poster
        self._doors = dict(doors or {})
        self._enabled = bool(enabled)
        self._max_open = float(max_open_sec)
        self._resolver = resolver
        self._role_verdict = role_verdict
        self._open: Dict[Tuple[str, int], _OpenEpisode] = {}

    @property
    def enabled(self) -> bool:
        return self._enabled

    @property
    def open_count(self) -> int:
        return len(self._open)

    def set_doors(self, doors: Dict[str, DwellDoorConfig]) -> None:
        """Replace the dwell-door set (a config push from edged)."""
        self._doors = dict(doors or {})

    def set_resolver(self, resolver: Optional[IdentityResolver]) -> None:
        self._resolver = resolver

    def set_role_verdict(self, provider: Optional[RoleVerdictProvider]) -> None:
        """Wire the role-rule engine's dwell verdict (slice 6)."""
        self._role_verdict = provider

    # -- feeding -------------------------------------------------------------

    def observe(self, event, wall_at: datetime) -> Optional[DwellEpisode]:
        """Consume one zones_v2 ``DoorEvent``. Returns a closed episode.

        Only "entry"/"exit" matter; approaches and loitering are the
        door machine's business, not a stay. ``wall_at`` is the wall
        time corresponding to ``event.at`` (the caller's clocks, paired
        at the feed site like the production windows pair theirs).
        Never raises.
        """
        if not self._enabled:
            return None
        try:
            door = self._doors.get(event.door_id)
            if door is None:
                return None
            key = (event.door_id, int(event.track_id))
            if event.kind == "entry":
                closed = None
                if key in self._open:
                    closed = self._close(key, event.at, wall_at, "superseded")
                opened = _OpenEpisode(
                    episode_id=str(uuid.uuid4()),
                    door_id=event.door_id,
                    track_id=int(event.track_id),
                    entered_mono=float(event.at),
                    entered_wall=wall_at,
                    last_seen_mono=float(event.at),
                )
                self._resolve_into(opened)
                self._open[key] = opened
                return closed
            if event.kind == "exit":
                if key not in self._open:
                    log.debug(
                        "dwell exit without an open episode at %s track %s (entered before tracking started)",
                        event.door_id, event.track_id,
                    )
                    return None
                return self._close(key, event.at, wall_at, "exit")
            opened = self._open.get(key)
            if opened is not None:
                opened.last_seen_mono = float(event.at)
            return None
        except Exception as exc:
            log.error("dwell tracking failed on %s event: %s", getattr(event, "door_id", "?"), exc)
            return None

    def note_seen(self, door_id: str, track_id: int, at_mono: float) -> None:
        """Refresh an open episode's last-seen time (the track still exists)."""
        opened = self._open.get((door_id, int(track_id)))
        if opened is not None:
            opened.last_seen_mono = float(at_mono)

    # -- closing ---------------------------------------------------------------

    def close_stale(self, now_mono: float, wall_now: datetime) -> List[DwellEpisode]:
        """Close episodes open past the age cap, as "track_lost".

        Duration is measured to the episode's last-seen time, and the
        reported exit time is the wall time that corresponds to it —
        an estimate, labelled by the end reason.
        """
        closed = []
        for key, opened in list(self._open.items()):
            if now_mono - opened.entered_mono >= self._max_open:
                wall_exit = opened.entered_wall + timedelta(
                    seconds=max(0.0, opened.last_seen_mono - opened.entered_mono)
                )
                episode = self._close(key, opened.last_seen_mono, wall_exit, "track_lost")
                if episode is not None:
                    closed.append(episode)
        return closed

    def close_all(self, wall_now: datetime) -> List[DwellEpisode]:
        """Close every open episode (worker shutdown)."""
        closed = []
        for key in list(self._open.keys()):
            opened = self._open[key]
            wall_exit = opened.entered_wall + timedelta(
                seconds=max(0.0, opened.last_seen_mono - opened.entered_mono)
            )
            episode = self._close(key, opened.last_seen_mono, wall_exit, "shutdown")
            if episode is not None:
                closed.append(episode)
        return closed

    def flush(self) -> None:
        """Best-effort delivery attempt (worker shutdown). Never raises."""
        try:
            self._poster.flush()
        except Exception as exc:
            log.error("dwell episode flush failed: %s", exc)

    def stop(self) -> None:
        try:
            self._poster.stop()
        except Exception as exc:
            log.error("dwell poster stop failed: %s", exc)

    # -- internals ---------------------------------------------------------------

    def _resolve_into(self, opened: _OpenEpisode) -> None:
        if self._resolver is None:
            return
        try:
            person_id, cluster_ref = self._resolver(opened.door_id, opened.track_id)
        except Exception as exc:
            log.error("dwell identity resolver failed at %s: %s", opened.door_id, exc)
            return
        opened.person_id = person_id
        opened.cluster_ref = cluster_ref

    def _close(
        self, key: Tuple[str, int], at_mono: float, wall_at: datetime, reason: str
    ) -> Optional[DwellEpisode]:
        opened = self._open.pop(key, None)
        if opened is None:
            return None
        door = self._doors.get(opened.door_id)
        if door is None:
            return None
        if opened.person_id is None and opened.cluster_ref is None:
            # Identity is most settled at the end of a stay: ask again.
            self._resolve_into(opened)
        if opened.person_id is None and not opened.cluster_ref:
            # The backend refuses an episode naming nobody at all; keep
            # it attributable to the door track instead of dropping it.
            opened.cluster_ref = f"door-track:{opened.door_id}:{opened.track_id}"
        duration = max(0.0, float(at_mono) - opened.entered_mono)
        verdict = None
        if self._role_verdict is not None:
            try:
                verdict = self._role_verdict(
                    opened.door_id, opened.track_id, duration,
                    door.threshold_sec, opened.entered_wall,
                )
            except Exception as exc:
                log.error("dwell role verdict failed at %s: %s", opened.door_id, exc)
        episode = DwellEpisode(
            id=opened.episode_id,
            door_id=opened.door_id,
            camera_id=door.camera_id,
            person_id=opened.person_id or (verdict.person_business_id if verdict else None),
            cluster_ref=opened.cluster_ref,
            entered_at=opened.entered_wall,
            exited_at=wall_at,
            duration_sec=duration,
            over_threshold=duration > door.threshold_sec,
            end_reason=reason,
            limit_sec=verdict.limit_sec if verdict else None,
            over_limit=verdict.over_limit if verdict else duration > door.threshold_sec,
            role_id=verdict.role_id if verdict else "",
            role_name=verdict.role_name if verdict else "",
            rule_code=verdict.rule_code if verdict else "",
            rules_version=verdict.rules_version if verdict else "",
        )
        try:
            self._poster.submit(episode)
        except Exception as exc:
            log.error("dwell poster raised on episode %s: %s", episode.id, exc)
        return episode


def tracker_from_config(config, poster=None, resolver: Optional[IdentityResolver] = None) -> DwellTracker:
    """Build the dwell tracker from a WorkerConfig — supervisor wiring.

    Switched by ``PERSONS_DWELL_ENABLED``; doors from
    ``PERSONS_DWELL_DOORS_JSON``. Returns a tracker either way (the
    pipeline wiring stays unconditional); disabled or door-less, it is
    a no-op.
    """
    if poster is None:
        from worker.persons.poster import dwell_poster_from_config

        poster = dwell_poster_from_config(
            config, autostart=bool(getattr(config, "persons_dwell_enabled", False))
        )
    return DwellTracker(
        poster,
        doors=parse_dwell_doors(getattr(config, "persons_dwell_doors_json", "") or ""),
        enabled=bool(getattr(config, "persons_dwell_enabled", False)),
        max_open_sec=float(getattr(config, "persons_dwell_max_open_sec", DEFAULT_MAX_OPEN_SEC)),
        resolver=resolver,
    )
