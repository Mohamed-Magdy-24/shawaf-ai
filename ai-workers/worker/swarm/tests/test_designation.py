"""Designated-person tracking: designation, following, expiry, PTZ flag."""
import pytest

from worker.swarm.config import SwarmConfig
from worker.swarm.coordinator import Coordinator
from worker.swarm.designation import TrackDesignation
from worker.swarm.events import SwarmEvent
from worker.swarm.store import InMemoryEventStore
from worker.swarm.topology import CameraTopology, parse_swarm_topology

EMB_A = (1.0, 0.0, 0.0)
EMB_B = (0.0, 1.0, 0.0)


def _coordinator(topology=None):
    if topology is None:
        topology = CameraTopology(overlaps={("cam-1", "cam-2")})
    return Coordinator(
        settings=SwarmConfig(), topology=topology, store=InMemoryEventStore()
    )


def _sighting(event_id, camera, track, at, embedding=EMB_A, person_id=None, kind="sighting"):
    return SwarmEvent(
        event_id=event_id, site_id="site-1", camera_id=camera, agent_id="agent-1",
        local_track_id=track, subject_kind="person", kind=kind,
        observed_at=at, floor_position=(1.0, 1.0), embedding=embedding,
        zone_id="zone-1" if kind == "violation" else None,
        person_id=person_id,
    )


def test_no_designation_no_updates():
    coordinator = _coordinator()
    coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    assert coordinator.take_position_updates() == []


def test_designation_by_global_id_emits_camera_and_time():
    coordinator = _coordinator()
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0, ttl_sec=600.0))
    coordinator.ingest(_sighting("e2", "cam-1", "t1", 105.0))
    updates = coordinator.take_position_updates()
    assert len(updates) == 1
    update = updates[0]
    assert update.camera_id == "cam-1" and update.observed_at == 105.0
    assert update.global_id == first.global_id
    assert update.floor_position == (1.0, 1.0)
    assert update.ptz_capable is False
    assert coordinator.take_position_updates() == []  # drained


def test_designation_follows_the_identity_across_cameras_and_merges():
    coordinator = _coordinator()
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0, ttl_sec=600.0))
    # The same person appears on the overlapping camera: the sightings
    # merge, and the trail continues on the survivor.
    coordinator.ingest(_sighting("e2", "cam-2", "t9", 101.0))
    updates = coordinator.take_position_updates()
    assert len(updates) == 1
    assert updates[0].camera_id == "cam-2"
    assert updates[0].global_id == first.global_id


def test_designation_by_person_id_follows_the_resolved_identity():
    coordinator = _coordinator()
    coordinator.designate(TrackDesignation.for_person("person-7", at=100.0, ttl_sec=600.0))
    # First sighting carries the attributor's stamp: the identity is found.
    coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0, person_id="person-7"))
    # Later sightings of the same track carry no stamp; still followed.
    coordinator.ingest(_sighting("e2", "cam-1", "t1", 110.0))
    # A different person is not followed.
    coordinator.ingest(_sighting("e3", "cam-1", "t2", 111.0, embedding=EMB_B, person_id="person-9"))
    updates = coordinator.take_position_updates()
    assert [u.observed_at for u in updates] == [100.0, 110.0]
    assert all(u.person_id == "person-7" for u in updates)


def test_expired_designation_stops_emitting():
    coordinator = _coordinator()
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0, ttl_sec=10.0))
    coordinator.ingest(_sighting("e2", "cam-1", "t1", 105.0))
    coordinator.ingest(_sighting("e3", "cam-1", "t1", 111.0))  # past expiry (110.0)
    updates = coordinator.take_position_updates()
    assert [u.observed_at for u in updates] == [105.0]


def test_clearing_the_designation_stops_the_trail():
    coordinator = _coordinator()
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0))
    coordinator.clear_designation()
    assert coordinator.designation is None
    coordinator.ingest(_sighting("e2", "cam-1", "t1", 105.0))
    assert coordinator.take_position_updates() == []


def test_ptz_capability_is_passed_through_from_topology():
    topology = parse_swarm_topology(
        {"overlaps": [["cam-1", "cam-2"]], "cameras": {"cam-2": {"ptz": True}}}
    )
    assert topology.ptz_capable("cam-2") is True
    assert topology.ptz_capable("cam-1") is False
    assert topology.ptz_capable("cam-unknown") is False
    coordinator = _coordinator(topology)
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0, ttl_sec=600.0))
    coordinator.ingest(_sighting("e2", "cam-2", "t9", 101.0))
    updates = coordinator.take_position_updates()
    assert len(updates) == 1 and updates[0].ptz_capable is True
    assert updates[0].to_dict()["ptz_capable"] is True


def test_designation_needs_exactly_one_target_and_a_sane_expiry():
    with pytest.raises(ValueError):
        TrackDesignation(designation_id="d1")
    with pytest.raises(ValueError):
        TrackDesignation(designation_id="d1", person_id="p", global_id="g")
    with pytest.raises(ValueError):
        TrackDesignation.for_global("g-1", at=100.0, ttl_sec=-5.0)


def test_callbacks_receive_updates_and_duplicates_do_not_repeat_them():
    coordinator = _coordinator()
    seen = []
    coordinator.on_position_update.append(seen.append)
    first = coordinator.ingest(_sighting("e1", "cam-1", "t1", 100.0))
    coordinator.designate(TrackDesignation.for_global(first.global_id, at=100.0, ttl_sec=600.0))
    event = _sighting("e2", "cam-1", "t1", 105.0)
    coordinator.ingest(event)
    coordinator.ingest(event)  # duplicate: no second update
    assert len(seen) == 1 and seen[0].observed_at == 105.0


def test_non_person_events_never_emit_updates():
    coordinator = _coordinator()
    coordinator.designate(TrackDesignation.for_person("person-7", at=100.0, ttl_sec=600.0))
    coordinator.ingest(SwarmEvent(
        event_id="c1", site_id="site-1", camera_id="cam-1", agent_id="agent-1",
        local_track_id="k1", subject_kind="carton", kind="crossing",
        observed_at=100.0, point_id="P1", person_id="person-7",
    ))
    assert coordinator.take_position_updates() == []
