"""Designated-person tracking relay: designation sync + sighting delivery.

The relay is the worker side of the backend track contract
(migration 00039): it polls the edge designations document and
drives the swarm coordinator, and it posts the coordinator's
position updates back as track sightings.
"""
import uuid
from datetime import datetime, timezone

import pytest

from worker.persons.poster import (
    TrackSightingPoster,
    build_track_sighting_payload,
    validate_track_sighting_payload,
)
from worker.persons.tracking import (
    TrackDesignationSync,
    TrackSighting,
    parse_designations_document,
    track_relay_from_config,
)
from worker.swarm.config import SwarmConfig
from worker.swarm.coordinator import Coordinator
from worker.swarm.events import SwarmEvent
from worker.swarm.store import InMemoryEventStore
from worker.swarm.topology import CameraTopology

SITE = str(uuid.uuid4())
PERSON = str(uuid.uuid4())
DESIGNATION = str(uuid.uuid4())
EMB_A = (1.0, 0.0, 0.0)

T0 = 1_700_000_000.0  # a fixed epoch so timestamps are deterministic


def _coordinator():
    return Coordinator(
        settings=SwarmConfig(),
        topology=CameraTopology(overlaps={("cam-1", "cam-2")}),
        store=InMemoryEventStore(),
    )


def _doc(entry, version="v1"):
    return {"site_id": SITE, "version": version, "designations": [entry] if entry else []}


def _entry(**overrides):
    entry = {
        "designation_id": DESIGNATION,
        "person_id": PERSON,
        "global_id": None,
        "designated_at": T0,
        "expires_at": T0 + 1800.0,
    }
    entry.update(overrides)
    return entry


class StubPost:
    def __init__(self):
        self.calls = []

    def __call__(self, url, token, payload):
        self.calls.append((url, token, payload))


def _poster(stub, tmp_path):
    return TrackSightingPoster(
        "http://edged:8080", "worker-token", SITE,
        spool_dir=str(tmp_path), post=stub, autostart=False,
    )


def _relay(coordinator, docs, poster):
    queue = list(docs)

    def fetch():
        item = queue.pop(0)
        if isinstance(item, Exception):
            raise item
        return item

    return TrackDesignationSync(coordinator, fetch, poster, poll_sec=15.0, site_id=SITE)


def _sighting(event_id, camera, track, at, person_id=None):
    return SwarmEvent(
        event_id=event_id, site_id=SITE, camera_id=camera, agent_id="agent-1",
        local_track_id=track, subject_kind="person", kind="sighting",
        observed_at=at, floor_position=(1.0, 1.0), embedding=EMB_A,
        person_id=person_id,
    )


# ---------------------------------------------------------------------------
# Document parsing
# ---------------------------------------------------------------------------

def test_parse_document_shapes():
    entry, version = parse_designations_document(_doc(_entry()), SITE)
    assert entry["designation_id"] == DESIGNATION and version == "v1"
    entry, _ = parse_designations_document(_doc(None), SITE)
    assert entry is None
    assert parse_designations_document({"site_id": "other"}, SITE) is None
    assert parse_designations_document("nope", SITE) is None
    assert parse_designations_document({"site_id": SITE, "designations": "x"}, SITE) is None


# ---------------------------------------------------------------------------
# Designation sync
# ---------------------------------------------------------------------------

def test_sync_applies_person_designation_with_backend_id(tmp_path):
    coordinator = _coordinator()
    relay = _relay(coordinator, [_doc(_entry())], _poster(StubPost(), tmp_path))
    assert relay.sync_once() is True
    designation = coordinator.designation
    assert designation is not None
    # The coordinator follows the BACKEND's designation id, so the
    # sightings it emits key on the operator's session.
    assert designation.designation_id == DESIGNATION
    assert designation.person_id == PERSON
    assert designation.designated_at == T0
    assert designation.expires_at == T0 + 1800.0


def test_sync_same_version_is_a_noop(tmp_path):
    coordinator = _coordinator()
    relay = _relay(coordinator, [_doc(_entry()), _doc(_entry())], _poster(StubPost(), tmp_path))
    assert relay.sync_once() is True
    assert relay.sync_once() is False


def test_sync_empty_document_clears_the_designation(tmp_path):
    coordinator = _coordinator()
    relay = _relay(
        coordinator,
        [_doc(_entry()), _doc(None, version="v2")],
        _poster(StubPost(), tmp_path),
    )
    assert relay.sync_once() is True
    assert coordinator.designation is not None
    assert relay.sync_once() is True
    assert coordinator.designation is None


def test_sync_superseding_designation_replaces_the_old_one(tmp_path):
    coordinator = _coordinator()
    other = str(uuid.uuid4())
    relay = _relay(
        coordinator,
        [_doc(_entry()), _doc(_entry(designation_id=other), version="v2")],
        _poster(StubPost(), tmp_path),
    )
    relay.sync_once()
    relay.sync_once()
    assert coordinator.designation.designation_id == other


def test_sync_wrong_site_and_fetch_failure_keep_state(tmp_path):
    coordinator = _coordinator()
    bad_site = {"site_id": str(uuid.uuid4()), "version": "v9", "designations": [_entry()]}
    relay = _relay(
        coordinator,
        [_doc(_entry()), bad_site, RuntimeError("edged down")],
        _poster(StubPost(), tmp_path),
    )
    assert relay.sync_once() is True
    assert relay.sync_once() is False
    assert relay.sync_once() is False
    assert coordinator.designation.designation_id == DESIGNATION


def test_sync_cluster_designation_targets_the_global_id(tmp_path):
    coordinator = _coordinator()
    entry = _entry(person_id=None, global_id="cluster-7")
    relay = _relay(coordinator, [_doc(entry)], _poster(StubPost(), tmp_path))
    assert relay.sync_once() is True
    assert coordinator.designation.global_id == "cluster-7"
    assert coordinator.designation.person_id is None


# ---------------------------------------------------------------------------
# Sighting delivery, end to end through the real coordinator
# ---------------------------------------------------------------------------

def test_designated_sightings_are_posted_with_the_full_position(tmp_path):
    coordinator = _coordinator()
    stub = StubPost()
    poster = _poster(stub, tmp_path)
    relay = _relay(coordinator, [_doc(_entry())], poster)
    assert relay.sync_once() is True

    coordinator.ingest(_sighting("e1", "cam-1", "t1", T0 + 5.0, person_id=PERSON))
    coordinator.ingest(_sighting("e2", "cam-2", "t9", T0 + 6.0, person_id=PERSON))

    # The relay drains the coordinator's buffer as it consumes it.
    assert coordinator.take_position_updates() == []

    poster.flush()
    assert len(stub.calls) == 2
    url, token, first = stub.calls[0]
    assert url.endswith("/api/v1/edge/track-sightings")
    assert first["designation_id"] == DESIGNATION
    assert first["camera_id"] == "cam-1"
    assert first["observed_at"] == "2023-11-14T22:13:25Z"
    assert first["floor_position"] == [1.0, 1.0]
    assert first["ptz_capable"] is False
    assert first["person_id"] == PERSON
    assert first["site_id"] == SITE
    _, _, second = stub.calls[1]
    assert second["camera_id"] == "cam-2"


def test_undesignated_sightings_post_nothing(tmp_path):
    coordinator = _coordinator()
    stub = StubPost()
    poster = _poster(stub, tmp_path)
    _relay(coordinator, [], poster)  # constructed (callback registered), never synced
    coordinator.ingest(_sighting("e1", "cam-1", "t1", T0 + 5.0, person_id=PERSON))
    poster.flush()
    assert stub.calls == []


# ---------------------------------------------------------------------------
# Sighting payload contract
# ---------------------------------------------------------------------------

def _record(**overrides):
    fields = dict(
        designation_id=DESIGNATION, global_id="cluster-7", camera_id="cam-1",
        observed_at=datetime(2026, 12, 9, 10, 0, tzinfo=timezone.utc),
        floor_position=(2.0, 3.5), ptz_capable=True, person_id=PERSON,
    )
    fields.update(overrides)
    return TrackSighting(**fields)


def test_sighting_payload_shape_and_validation():
    payload = build_track_sighting_payload(_record(), SITE)
    assert payload == {
        "site_id": SITE,
        "designation_id": DESIGNATION,
        "global_id": "cluster-7",
        "camera_id": "cam-1",
        "observed_at": "2026-12-09T10:00:00Z",
        "floor_position": [2.0, 3.5],
        "ptz_capable": True,
        "person_id": PERSON,
    }
    assert validate_track_sighting_payload(payload) is None

    no_floor = build_track_sighting_payload(_record(floor_position=None, person_id=None), SITE)
    assert no_floor["floor_position"] is None and no_floor["person_id"] is None
    assert validate_track_sighting_payload(no_floor) is None


@pytest.mark.parametrize("mutate", [
    lambda p: p.update(site_id="not-a-uuid"),
    lambda p: p.update(designation_id="not-a-uuid"),
    lambda p: p.update(global_id=""),
    lambda p: p.update(camera_id="x" * 101),
    lambda p: p.update(observed_at="not-a-time"),
    lambda p: p.update(floor_position=[1.0]),
    lambda p: p.update(floor_position=[1.0, float("inf")]),
    lambda p: p.update(ptz_capable="yes"),
    lambda p: p.update(person_id="not-a-uuid"),
])
def test_sighting_payload_validation_refusals(mutate):
    payload = build_track_sighting_payload(_record(), SITE)
    mutate(payload)
    assert validate_track_sighting_payload(payload) is not None


def test_poster_refuses_an_invalid_record(tmp_path):
    stub = StubPost()
    poster = _poster(stub, tmp_path)
    assert poster.submit(_record(camera_id="x" * 101)) is False
    assert poster.submit(_record()) is True
    poster.flush()
    assert len(stub.calls) == 1


# ---------------------------------------------------------------------------
# Factory gating
# ---------------------------------------------------------------------------

class _Config:
    persons_enabled = True
    persons_track_poll_sec = 15.0
    persons_spool_max_items = 2000
    persons_spool_dir = ""
    snapshot_base_dir = ""
    shared_secret_token = "tok"
    site_id = SITE


def test_factory_gating(tmp_path):
    coordinator = _coordinator()
    poster = _poster(StubPost(), tmp_path)
    assert track_relay_from_config(_Config(), coordinator=None, poster=poster) is None

    off = _Config()
    off.persons_enabled = False
    assert track_relay_from_config(off, coordinator=coordinator, poster=poster) is None

    relay = track_relay_from_config(
        _Config(), coordinator=coordinator, fetch=lambda: _doc(None), poster=poster
    )
    assert relay is not None
    assert relay.sync_once() is False  # empty document, nothing applied
