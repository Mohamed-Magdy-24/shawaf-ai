"""Swarm settings: every threshold the coordinator enforces, from config.

Nothing in the coordinator's code paths hardcodes a distance, a window or
a similarity threshold — they all live here, and here they are only
defaults. Production values come from SWARM_CONFIG_JSON (parsed in the
counting package's fail-off voice) and the topology from
SWARM_TOPOLOGY_JSON (see topology.py). The defaults that the design doc
fixes are marked as such; the rest are starting points a deployment is
expected to calibrate, exactly like the appearance embedders' per-adapter
thresholds in worker/appearance.py.

Adoption note: this module reads a WorkerConfig through getattr, so it is
inert until WorkerConfig grows the four fields — ``swarm_enabled``,
``swarm_topology_json``, ``swarm_config_json``, ``swarm_store_dir`` —
documented in the package NOTES. Until then, ``coordinator_from_config``
returns None and the pipeline runs exactly as before.
"""

import json
import logging
from dataclasses import dataclass, fields
from typing import Optional

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class SwarmConfig:
    """Coordinator thresholds and windows (seconds, metres, cosine 0..1)."""

    # Failover (design s.5.4): agents heartbeat every 5 s; an agent with
    # no heartbeat for 15 s is dead and its cameras are reassigned.
    heartbeat_interval_sec: float = 5.0
    agent_dead_after_sec: float = 15.0

    # Persons (design s.5.3): merge across an overlapping pair when the
    # sightings are within 3 s and 1.5 m on the floor and the appearance
    # embeddings are similar enough.
    person_window_sec: float = 3.0
    person_max_distance_m: float = 1.5
    person_embedding_threshold: float = 0.75

    # Vehicles (design s.5.3): gate pairing by floor-position continuity,
    # the same gates as persons unless a deployment calibrates otherwise.
    vehicle_window_sec: float = 3.0
    vehicle_max_distance_m: float = 1.5
    vehicle_embedding_threshold: float = 0.75

    # Null-embedding fallback: when either side has no embedding, topology
    # + time + floor proximity must carry the decision alone, so both
    # gates tighten. A merge made this way records that it had no
    # appearance evidence.
    null_embedding_window_sec: float = 1.5
    null_embedding_max_distance_m: float = 0.75

    # When two candidate identities both clear the gates and their scores
    # are this close, the match is ambiguous and the coordinator merges
    # nothing: a missed merge double-counts one episode (visible,
    # correctable), a wrong merge hides a second person (a safety bug).
    ambiguity_margin: float = 0.05

    # Violations (design s.5.3): one violation per global person per zone
    # per continuous episode; the episode ends when the person has been
    # out of the zone for longer than this.
    episode_gap_sec: float = 30.0

    # Cartons: two cameras watching the same count point report the same
    # physical crossing within this window of each other.
    carton_same_point_window_sec: float = 2.0

    def window_for(self, subject_kind: str) -> float:
        return self.vehicle_window_sec if subject_kind == "vehicle" else self.person_window_sec

    def max_distance_for(self, subject_kind: str) -> float:
        return (
            self.vehicle_max_distance_m
            if subject_kind == "vehicle"
            else self.person_max_distance_m
        )

    def embedding_threshold_for(self, subject_kind: str) -> float:
        return (
            self.vehicle_embedding_threshold
            if subject_kind == "vehicle"
            else self.person_embedding_threshold
        )


_NUMERIC_FIELDS = {f.name for f in fields(SwarmConfig)}


def parse_swarm_settings(raw: object) -> SwarmConfig:
    """Parse the SWARM_CONFIG_JSON config value over the defaults.

    Shape: ``{"person_window_sec": 3.0, ...}`` — any subset of the
    SwarmConfig field names, each a positive number. Unknown keys and
    bad values are skipped with a warning; a malformed document yields
    the defaults. Swarm dedup fails OFF or conservative, never sideways.
    """
    if not raw:
        return SwarmConfig()
    data = raw
    if isinstance(raw, str):
        try:
            data = json.loads(raw)
        except ValueError as exc:
            log.warning("SWARM_CONFIG_JSON is not valid JSON (%s); swarm defaults apply", exc)
            return SwarmConfig()
    if not isinstance(data, dict):
        log.warning("SWARM_CONFIG_JSON must be an object; swarm defaults apply")
        return SwarmConfig()
    overrides = {}
    for key, value in data.items():
        if key not in _NUMERIC_FIELDS:
            log.warning("swarm setting ignored: unknown key %r", key)
            continue
        if isinstance(value, bool) or not isinstance(value, (int, float)) or float(value) <= 0.0:
            log.warning("swarm setting ignored: %s must be a positive number: %r", key, value)
            continue
        overrides[key] = float(value)
    return SwarmConfig(**overrides)


def coordinator_from_config(config: object):
    """Build a Coordinator from a WorkerConfig, or None when disabled.

    Disabled means: the swarm flag is off, the topology is empty (no
    overlapping pair and no conveyor link — nothing can ever merge, so
    running a coordinator would be theatre), or the store cannot be
    opened. Every refusal is logged; the pipeline treats None as "no
    swarm", exactly like an unconfigured production poster.
    """
    if not getattr(config, "swarm_enabled", False):
        return None
    # Imported here so importing this module never drags the coordinator
    # (or a store backend) into a process that has the swarm off.
    from worker.swarm.coordinator import Coordinator
    from worker.swarm.store import FolderEventStore, InMemoryEventStore
    from worker.swarm.topology import parse_swarm_topology

    topology = parse_swarm_topology(getattr(config, "swarm_topology_json", ""))
    if not topology:
        log.warning("swarm enabled but topology is empty; swarm dedup disabled")
        return None
    settings = parse_swarm_settings(getattr(config, "swarm_config_json", ""))
    store_dir = getattr(config, "swarm_store_dir", "") or ""
    store = FolderEventStore(store_dir) if store_dir else InMemoryEventStore()
    if store.events():
        # A store that already holds events belongs to a previous run of
        # this worker (a restart, or a replacement agent taking over):
        # rebuild the coordinator by replaying it, so identities and
        # counts survive and re-emitted events land as duplicates. The
        # plain constructor would treat the stored ids as duplicates
        # without ever loading the state behind them (see
        # Coordinator.restore).
        log.info("swarm: restoring coordinator state from the event store")
        return Coordinator.restore(settings=settings, topology=topology, store=store)
    return Coordinator(settings=settings, topology=topology, store=store)
