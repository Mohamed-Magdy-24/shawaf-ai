"""Edge-agent swarm: shared event store + dedup coordinator (design doc s.5).

Agents append sighting/violation/crossing events to a shared append-only
store; the coordinator merges identities across cameras (topology +
transit time + floor position + appearance embeddings), so the same
carton or person seen by two cameras is counted once, and plans camera
reassignment when an agent dies. Merges are recorded with their evidence
and are exactly reversible.
"""

from worker.swarm.config import SwarmConfig, coordinator_from_config, parse_swarm_settings
from worker.swarm.designation import PositionUpdate, TrackDesignation
from worker.swarm.coordinator import (
    AgentStatus,
    Coordinator,
    GlobalIdentity,
    IngestResult,
    MergeRecord,
    ReassignmentPlan,
    SwarmCounts,
)
from worker.swarm.events import (
    KIND_CROSSING,
    KIND_SIGHTING,
    KIND_VIOLATION,
    SCHEMA_VERSION,
    SUBJECT_CARTON,
    SUBJECT_PERSON,
    SUBJECT_VEHICLE,
    SwarmEvent,
    event_from_dict,
)
from worker.swarm.store import EventStore, FolderEventStore, InMemoryEventStore
from worker.swarm.topology import CameraTopology, ConveyorLink, parse_swarm_topology

__all__ = [
    "AgentStatus",
    "CameraTopology",
    "ConveyorLink",
    "Coordinator",
    "EventStore",
    "FolderEventStore",
    "GlobalIdentity",
    "InMemoryEventStore",
    "IngestResult",
    "KIND_CROSSING",
    "KIND_SIGHTING",
    "KIND_VIOLATION",
    "MergeRecord",
    "PositionUpdate",
    "ReassignmentPlan",
    "SCHEMA_VERSION",
    "SUBJECT_CARTON",
    "SUBJECT_PERSON",
    "SUBJECT_VEHICLE",
    "SwarmConfig",
    "SwarmCounts",
    "SwarmEvent",
    "TrackDesignation",
    "coordinator_from_config",
    "event_from_dict",
    "parse_swarm_settings",
    "parse_swarm_topology",
]
