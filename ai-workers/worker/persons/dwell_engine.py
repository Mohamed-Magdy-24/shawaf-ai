"""Dwell role-limit judging for the role-rule engine (slice 6).

Mixed into RoleRuleEngine: identify at dwell-door entry once per
stay, judge the closed stay against the role limit (spec s.2.4).
Shadow counts would-be outcomes; enforce emits dwell_over_limit
through the slice 3 violation path. Unknowns never dwell-violate.
Door crossings only — never a camera inside.
"""
from __future__ import annotations

import logging
import time
import uuid
from datetime import datetime, timedelta
from typing import Optional

from worker.persons.dwell import DwellRoleVerdict
from worker.persons.roles import evaluate_dwell

log = logging.getLogger(__name__)


class DwellRoleMixin:
    """Dwell methods for RoleRuleEngine (see module docstring).

    Uses engine state: active, mode, counters, _lock, _registry,
    _dwell_episodes, _violation_poster, _identify, _queue_action.
    """

    # -- dwell role limits (slice 6, spec s.2.4) ----------------------------

    def observe_dwell_entry(
        self,
        camera_id: str,
        door_id: str,
        detection,
        frame,
        wall_now: datetime,
        now_mono: Optional[float] = None,
    ) -> None:
        """Identify at dwell-door entry, once per stay.

        The identity is cached under (door, track) until the stay
        closes and :meth:`dwell_verdict` consumes it. Unknowns are
        remembered as unknown — they never dwell-violate (spec
        s.1.4); the stay is context, not an accusation. Never raises.
        """
        if not self.active:
            return
        try:
            mono = time.monotonic() if now_mono is None else float(now_mono)
            track_id = int(getattr(detection, "track_id", -1))
            if track_id < 0 or not door_id:
                return
            with self._lock:
                from worker.persons.role_engine import _Episode, _box_of
                episode = _Episode(
                    camera_id=camera_id, track_id=track_id,
                    zone_id="", zone_name="", zone_type="",
                    first_seen_mono=mono, last_seen_mono=mono,
                    first_seen_at=wall_now, last_seen_at=wall_now,
                )
                self._identify(episode, frame, _box_of(detection))
                self._dwell_episodes[(door_id, track_id)] = episode
        except Exception as exc:
            log.error("dwell-entry identification failed: %s", exc)

    def dwell_verdict(
        self,
        door_id: str,
        track_id: int,
        duration_sec: float,
        door_threshold_sec: float,
        entered_wall: datetime,
    ) -> Optional[DwellRoleVerdict]:
        """Judge one closed stay; the DwellTracker's verdict provider.

        Shadow: counts would-be violation / suppression, emits
        nothing. Enforce: same verdict, plus a dwell_over_limit
        violation through the slice 3 emission path. Unknown or
        unidentified stays return None — the legacy door-threshold
        episode stands, nobody is accused. Never raises.
        """
        if not self.active:
            return None
        try:
            with self._lock:
                episode = self._dwell_episodes.pop((door_id, int(track_id)), None)
                if episode is None or episode.identity is None:
                    if episode is not None:
                        self.counters.increment(
                            "unknown_counter_only",
                            identity_status=episode.identity_status or "not_identifiable",
                        )
                    return None
                identity = episode.identity
                document = self._registry.role_document
                result = evaluate_dwell(
                    document, identity.role_id, duration_sec,
                    door_threshold_sec, when=entered_wall,
                )
                if result is None:
                    self.counters.increment(
                        "role_unknown", identity_status="identified"
                    )
                    return None
                if result.over_limit and self.mode != "enforce":
                    self.counters.increment(
                        "would_be_violation", rule_code=result.rule_code,
                        role_name=result.role_name,
                        identity_status="identified",
                    )
                if result.over_limit:
                    log.info(
                        "dwell: %s (%s) stayed %.0fs at door %s, over the "
                        "%.0fs role limit (%s mode)",
                        identity.business_id or identity.visit_id,
                        result.role_name, duration_sec, door_id, result.limit_sec,
                        self.mode,
                    )
                elif result.over_door_threshold:
                    # Legacy door flag would have accused; the role
                    # limit says no — a suppression, counted as such.
                    self.counters.increment(
                        "suppression", role_name=result.role_name,
                        identity_status="identified",
                    )
                verdict = DwellRoleVerdict(
                    limit_sec=result.limit_sec,
                    over_limit=result.over_limit,
                    role_id=result.role_id,
                    role_name=result.role_name,
                    rule_code=result.rule_code,
                    rules_version=document.version,
                    person_business_id=identity.business_id or "",
                )
                if result.over_limit and self.mode == "enforce":
                    self._emit_dwell_violation(
                        episode, door_id, verdict, duration_sec, entered_wall)
            self._run_pending_actions()
            return verdict
        except Exception as exc:
            log.error("dwell verdict failed: %s", exc)
            return None

    def _emit_dwell_violation(self, episode: _Episode, door_id: str,
                              verdict: DwellRoleVerdict, duration_sec: float,
                              entered_wall: datetime) -> None:
        """Queue one dwell_over_limit violation (slice 3 path).

        No frame survives to stay-close, so no evidence snapshot;
        the dwell episode row carries the duration detail. Event id
        is deterministic per (door, track, entry) for spool dedup.
        Caller holds the lock.
        """
        identity = episode.identity
        event_id = str(uuid.uuid5(
            uuid.NAMESPACE_DNS,
            f"role-dwell:{door_id}:{episode.track_id}:"
            f"{entered_wall.isoformat()}:{verdict.rule_code}",
        ))
        from worker.persons.role_engine import RoleViolationRecord
        poster = self._violation_poster
        record = RoleViolationRecord(
            event_id=event_id,
            camera_id=episode.camera_id,
            zone_id=door_id,
            zone_name=door_id,
            rule_code=verdict.rule_code,
            occurred_at=entered_wall + timedelta(seconds=duration_sec),
            role_id=verdict.role_id,
            role_name=verdict.role_name,
            person_business_id=identity.business_id,
            person_match_confidence=float(identity.confidence),
            visit_id=identity.visit_id,
            rules_version=verdict.rules_version,
        )

        def action() -> None:
            if poster is None:
                log.warning(
                    "enforce: dwell violation %s not posted (no poster)",
                    event_id)
                return
            poster.submit(record)

        self._queue_action(action)
