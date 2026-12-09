"""Persons config: every flag defaults OFF, env values are honoured."""
import pytest

from worker.config import WorkerConfig
from worker.persons.attribution import attributor_from_config
from worker.persons.dwell import tracker_from_config
from worker.persons.registry import registry_cache_from_config

PERSONS_ENV = [
    "PERSONS_ENABLED", "PERSONS_FACE_MODEL_DIR", "PERSONS_MATCH_THRESHOLD",
    "PERSONS_MATCH_MARGIN", "PERSONS_MIN_FACE_PX", "PERSONS_MIN_DET_SCORE",
    "PERSONS_MIN_SHARPNESS", "PERSONS_REGISTRY_POLL_SEC", "PERSONS_SPOOL_DIR",
    "PERSONS_SPOOL_MAX_ITEMS", "PERSONS_DWELL_ENABLED",
    "PERSONS_DWELL_DOORS_JSON", "PERSONS_DWELL_MAX_OPEN_SEC",
]


@pytest.fixture(autouse=True)
def _clean_env(monkeypatch):
    for name in PERSONS_ENV:
        monkeypatch.delenv(name, raising=False)


def test_persons_defaults_are_off_and_conservative():
    config = WorkerConfig(site_id="site-1")
    assert config.persons_enabled is False
    assert config.persons_dwell_enabled is False
    assert config.persons_face_model_dir == ""
    assert config.persons_match_threshold == 0.35
    assert config.persons_match_margin == 0.05
    assert config.persons_min_face_px == 48
    assert config.persons_min_det_score == 0.8
    assert config.persons_min_sharpness == 40.0
    assert config.persons_registry_poll_sec == 60.0
    assert config.persons_dwell_doors_json == ""
    assert config.persons_dwell_max_open_sec == 14400.0


def test_persons_env_values_are_parsed(monkeypatch):
    monkeypatch.setenv("PERSONS_ENABLED", "true")
    monkeypatch.setenv("PERSONS_MATCH_THRESHOLD", "0.55")
    monkeypatch.setenv("PERSONS_REGISTRY_POLL_SEC", "15")
    monkeypatch.setenv("PERSONS_DWELL_ENABLED", "1")
    monkeypatch.setenv("PERSONS_DWELL_DOORS_JSON", '{"door-bath-1": 600}')
    config = WorkerConfig(site_id="site-1")
    assert config.persons_enabled is True
    assert config.persons_match_threshold == 0.55
    assert config.persons_registry_poll_sec == 15.0
    assert config.persons_dwell_enabled is True
    assert config.persons_dwell_doors_json == '{"door-bath-1": 600}'


def test_builders_are_inert_by_default(tmp_path):
    config = WorkerConfig(site_id="site-1")
    config.snapshot_base_dir = str(tmp_path / "snapshots")
    # No registry cache while the feature is off: nothing is fetched,
    # no thread exists, no spool directories are created.
    assert registry_cache_from_config(config) is None
    attributor = attributor_from_config(config)
    assert attributor.enabled is False and attributor.active is False
    tracker = tracker_from_config(config)
    assert tracker.enabled is False and tracker.open_count == 0
    assert not (tmp_path / "persons-spool").exists()


def test_builders_activate_with_the_flag(monkeypatch, tmp_path):
    monkeypatch.setenv("PERSONS_ENABLED", "true")
    monkeypatch.setenv("PERSONS_DWELL_ENABLED", "true")
    monkeypatch.setenv("PERSONS_DWELL_DOORS_JSON", '{"door-bath-1": 600}')
    config = WorkerConfig(site_id="00000000-0000-0000-0000-000000000001")
    config.snapshot_base_dir = str(tmp_path / "snapshots")
    cache = registry_cache_from_config(config, fetch=lambda: {"persons": [], "version": "1"})
    assert cache is not None
    assert cache.sync_once() is True  # empty document applies cleanly
    attributor = attributor_from_config(config, registry=cache.registry)
    assert attributor.enabled is True
    # Still not active: no face models are installed in this repository.
    assert attributor.active is False
    tracker = tracker_from_config(config)
    assert tracker.enabled is True
    cache.stop()
    attributor.stop()
    tracker.stop()
