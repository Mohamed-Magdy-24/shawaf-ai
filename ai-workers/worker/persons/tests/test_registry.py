"""Person registry: cosine matching, ambiguity, sync, memory-only."""
import base64
import threading
import time
import uuid

import numpy as np
import pytest

from worker.persons.registry import (
    EnrolledPerson,
    PersonRegistry,
    PersonRegistryCache,
    parse_registry_document,
)

SITE = str(uuid.uuid4())
P1 = str(uuid.uuid4())
P2 = str(uuid.uuid4())


def _unit(*values):
    v = np.asarray(values, dtype=np.float32)
    return v / np.linalg.norm(v)


def _person(person_id, business_id, *embeddings):
    return EnrolledPerson(
        person_id=person_id, business_id=business_id,
        full_name=business_id + " Name", embeddings=tuple(embeddings),
    )


def _registry(threshold=0.35, margin=0.05):
    registry = PersonRegistry(match_threshold=threshold, match_margin=margin)
    registry.replace_all(
        [
            _person(P1, "E-1", _unit(1.0, 0.0, 0.0)),
            _person(P2, "E-2", _unit(0.0, 1.0, 0.0)),
        ],
        version="1",
    )
    return registry


def test_match_above_threshold_names_the_person():
    match = _registry().match(_unit(0.98, 0.2, 0.0))
    assert match is not None
    assert match.person_id == P1
    assert match.business_id == "E-1"
    assert match.confidence > 0.95


def test_match_below_threshold_stays_unknown():
    registry = _registry(threshold=0.9)
    assert registry.match(_unit(0.6, 0.6, 0.53)) is None


def test_ambiguous_match_refuses_to_attribute():
    # Equally close to both enrolled people: inside the margin, so the
    # answer must be None — a wrong name is worse than no name.
    registry = _registry()
    assert registry.match(_unit(1.0, 1.0, 0.0)) is None


def test_match_uses_the_best_of_a_persons_embeddings():
    registry = PersonRegistry(match_threshold=0.35, match_margin=0.05)
    registry.replace_all(
        [_person(P1, "E-1", _unit(1.0, 0.0, 0.0), _unit(0.0, 0.0, 1.0)),
         _person(P2, "E-2", _unit(0.0, 1.0, 0.0))],
        version="1",
    )
    match = registry.match(_unit(0.1, 0.1, 0.99))
    assert match is not None and match.person_id == P1


def test_empty_registry_and_wrong_dimension_match_nothing():
    registry = PersonRegistry()
    assert len(registry) == 0
    assert registry.match(_unit(1.0, 0.0)) is None
    registry = _registry()
    assert registry.match(_unit(1.0, 0.0)) is None  # 2-d query, 3-d registry


def test_invalid_thresholds_are_refused():
    with pytest.raises(ValueError):
        PersonRegistry(match_threshold=1.5)
    with pytest.raises(ValueError):
        PersonRegistry(match_margin=-0.1)


def _document(persons, version="7", site_id=SITE):
    return {"site_id": site_id, "version": version, "persons": persons}


def _wire(vector):
    """One embedding as the backend sends it: base64 of LE float32."""
    return base64.b64encode(np.asarray(vector, dtype="<f4").tobytes()).decode("ascii")


def _entry(person_id, business_id, embeddings):
    return {
        "person_id": person_id, "business_id": business_id,
        "full_name": business_id + " Name",
        "embeddings": [_wire(e) for e in embeddings],
    }


def test_parse_document_normalises_and_skips_bad_entries():
    doc = _document([
        _entry(P1, "E-1", [_unit(3.0, 0.0, 0.0)]),  # not unit: normalised on ingest
        _entry("not-a-uuid", "E-X", [_unit(1.0, 0.0, 0.0)]),
        _entry(P2, "E-2", [[0.0, 0.0, 0.0]]),  # zero vector: unusable
        {"person_id": P2, "business_id": "E-3", "full_name": "No embeddings"},
    ])
    parsed = parse_registry_document(doc, SITE)
    assert parsed is not None
    persons, version = parsed
    assert version == "7"
    assert [p.business_id for p in persons] == ["E-1"]
    assert np.isclose(np.linalg.norm(persons[0].embeddings[0]), 1.0)


def test_parse_document_for_another_site_is_refused():
    assert parse_registry_document(_document([], site_id=str(uuid.uuid4())), SITE) is None
    assert parse_registry_document("not a document", SITE) is None
    assert parse_registry_document({"persons": "nope"}, SITE) is None


def test_cache_sync_swaps_on_version_change_only():
    docs = [
        _document([_entry(P1, "E-1", [_unit(1.0, 0.0, 0.0)])], version="1"),
        _document([_entry(P1, "E-1", [_unit(1.0, 0.0, 0.0)])], version="1"),  # same version
        _document([_entry(P2, "E-2", [_unit(0.0, 1.0, 0.0)])], version="2"),
    ]
    cache = PersonRegistryCache(PersonRegistry(), lambda: docs.pop(0), poll_sec=60.0, site_id=SITE)
    assert cache.sync_once() is True
    assert len(cache.registry) == 1 and cache.registry.version == "1"
    assert cache.sync_once() is False  # same version: no swap
    assert cache.sync_once() is True
    assert cache.registry.match(_unit(0.0, 1.0, 0.0)).person_id == P2


def test_cache_keeps_the_registry_when_a_fetch_fails_or_is_refused():
    registry = _registry()
    calls = {"n": 0}

    def flaky():
        calls["n"] += 1
        if calls["n"] == 1:
            raise ConnectionError("edged is down")
        return _document([], site_id=str(uuid.uuid4()))  # wrong site

    cache = PersonRegistryCache(registry, flaky, poll_sec=60.0, site_id=SITE)
    assert cache.sync_once() is False
    assert cache.sync_once() is False
    assert len(registry) == 2 and registry.version == "1"


def test_cache_is_memory_only(tmp_path, monkeypatch):
    # Syncing must not write anything anywhere: run inside an empty
    # directory and prove it stays empty.
    monkeypatch.chdir(tmp_path)
    cache = PersonRegistryCache(
        PersonRegistry(),
        lambda: _document([_entry(P1, "E-1", [_unit(1.0, 0.0, 0.0)])]),
        poll_sec=60.0, site_id=SITE,
    )
    assert cache.sync_once() is True
    assert list(tmp_path.iterdir()) == []


def test_cache_poll_loop_and_change_notification():
    fetches = []
    changed = threading.Event()

    def fetch():
        fetches.append(1)
        return _document([], version=str(len(fetches)))

    cache = PersonRegistryCache(PersonRegistry(), fetch, poll_sec=30.0, site_id=SITE)
    cache.start()
    try:
        # The loop syncs once on entry; a notification forces another.
        deadline = time.time() + 5.0
        while len(fetches) < 1 and time.time() < deadline:
            time.sleep(0.02)
        cache.notify_changed()
        while len(fetches) < 2 and time.time() < deadline:
            time.sleep(0.02)
        changed.set()
        assert len(fetches) >= 2
    finally:
        cache.stop()
    assert changed.is_set()
