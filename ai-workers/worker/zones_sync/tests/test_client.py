"""The sync cache: refresh, version gating, fail-stale, refusals.

Mirrors the person-registry cache's discipline: a good fetch applies
atomically, the same content is a no-op, and any failure — transport,
malformed, wrong site, wrong camera — keeps the last good plan.
"""
from worker.config import WorkerConfig
from worker.zones_sync.client import FloorPlanStore, ZonesSyncCache, zones_cache_from_config
from worker.zones_sync.tests.floor_fixtures import ZONE, calibration_document, documents


class ScriptedFetch:
    def __init__(self, *steps):
        self.steps = list(steps)
        self.calls = 0

    def __call__(self):
        self.calls += 1
        step = self.steps.pop(0) if self.steps else self.default
        if isinstance(step, Exception):
            raise step
        return step

    default = None


def _cache(fetch, store=None, on_swap=None, site_id="site-1"):
    return ZonesSyncCache(store or FloorPlanStore(), fetch, poll_sec=60.0,
                          site_id=site_id, on_swap=on_swap)


def test_first_sync_applies_and_reports_the_swap():
    swapped = []
    cache = _cache(ScriptedFetch(documents()), on_swap=swapped.append)
    assert cache.sync_once() is True
    plan = cache.store.current()
    assert plan is not None and len(plan.zones) == 1
    assert swapped == [plan]


def test_same_content_is_a_noop():
    fetch = ScriptedFetch(documents(), documents())
    cache = _cache(fetch)
    assert cache.sync_once() is True
    assert cache.sync_once() is False  # identical content hash: nothing re-applied


def test_changed_content_replaces_the_plan():
    renamed = documents(zones=[dict(ZONE, name="Renamed")])
    cache = _cache(ScriptedFetch(documents(), renamed))
    assert cache.sync_once() is True
    first_version = cache.store.version
    assert cache.sync_once() is True
    assert cache.store.version != first_version
    assert cache.store.current().zones[0].name == "Renamed"


def test_fetch_failure_keeps_the_stale_plan():
    fetch = ScriptedFetch(documents(), RuntimeError("edged unreachable"))
    cache = _cache(fetch)
    assert cache.sync_once() is True
    held = cache.store.current()
    assert cache.sync_once() is False
    assert cache.store.current() is held  # untouched, not even re-parsed


def test_malformed_documents_keep_the_stale_plan():
    fetch = ScriptedFetch(documents(), {"zones": {"zones": "oops"}})
    cache = _cache(fetch)
    assert cache.sync_once() is True
    held = cache.store.current()
    assert cache.sync_once() is False
    assert cache.store.current() is held


def test_wrong_site_document_is_refused():
    foreign = dict(documents(), site_id="another-site")
    cache = _cache(ScriptedFetch(foreign))
    assert cache.sync_once() is False
    assert cache.store.current() is None


def test_wrong_camera_calibration_is_refused():
    wrong = documents(calibrations={"cam-1": calibration_document("cam-2")})
    cache = _cache(ScriptedFetch(wrong))
    assert cache.sync_once() is False
    assert cache.store.current() is None


def test_swap_callback_failure_does_not_block_the_swap():
    def broken_callback(plan):
        raise RuntimeError("dwell handoff failed")

    cache = _cache(ScriptedFetch(documents()), on_swap=broken_callback)
    assert cache.sync_once() is True
    assert cache.store.current() is not None


def test_cache_is_none_when_the_flag_is_off():
    config = WorkerConfig()
    assert zones_cache_from_config(config) is None
    config.zones_v2_enabled = True
    cache = zones_cache_from_config(config, fetch=lambda: documents())
    assert cache is not None
    assert cache.sync_once() is True


def test_production_fetch_is_one_get_of_the_edge_twin(monkeypatch):
    """The production fetch: a single worker-token GET of the twin
    route, whose combined document (site_id/version included) applies
    as served — no per-resource composition on the client."""
    import worker.edge_http

    calls = []

    def fake_http_get(url, token):
        calls.append((url, token))
        served = documents()
        served["site_id"] = "site-1"
        served["version"] = "served-content-hash"
        return served

    monkeypatch.setattr(worker.edge_http, "http_get", fake_http_get)
    monkeypatch.setenv("EDGED_HTTP_ADDR", "edged:9090")
    config = WorkerConfig()
    config.zones_v2_enabled = True
    config.site_id = "site-1"
    config.shared_secret_token = "worker-token"
    cache = zones_cache_from_config(config)
    assert cache is not None
    assert cache.sync_once() is True
    assert calls == [("http://edged:9090/api/v1/edge/zones-v2?site_id=site-1",
                      "worker-token")]
    plan = cache.store.current()
    assert plan is not None and len(plan.zones) == 1
