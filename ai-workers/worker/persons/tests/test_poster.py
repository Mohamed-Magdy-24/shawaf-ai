"""Persons posters: spool custody, queue-don't-flush, background delivery."""
import json
import os
import threading
import time
import uuid
from datetime import datetime, timezone

import pytest

from worker.edge_http import EdgeHTTPError
from worker.persons.attribution import AttributionRecord
from worker.persons.dwell import DwellEpisode
from worker.persons.poster import (
    AttributionPoster,
    DwellPoster,
    build_attribution_payload,
    build_dwell_payload,
    validate_attribution_payload,
    validate_dwell_payload,
)

SITE = str(uuid.uuid4())
NOW = datetime(2026, 12, 9, 10, 0, tzinfo=timezone.utc)


def _record(**overrides):
    fields = dict(
        id=str(uuid.uuid4()), event_id=str(uuid.uuid4()), camera_id="cam-1",
        person_id=str(uuid.uuid4()), business_id="E-104",
        person_match_confidence=0.91,
        occurred_at=NOW, match_source="auto",
    )
    fields.update(overrides)
    return AttributionRecord(**fields)


def _episode(**overrides):
    fields = dict(
        id=str(uuid.uuid4()), door_id="door-bath-1", camera_id="cam-3",
        person_id=None, cluster_ref="journey:12",
        entered_at=NOW, exited_at=NOW, duration_sec=1500.0,
        over_threshold=True, end_reason="exit",
    )
    fields.update(overrides)
    return DwellEpisode(**fields)


class StubPost:
    def __init__(self, error=None):
        self.calls = []
        self.error = error

    def __call__(self, url, token, payload):
        self.calls.append((url, token, payload))
        if self.error is not None:
            raise self.error


def _poster(cls, post, tmp_path, **kwargs):
    kwargs.setdefault("autostart", False)
    return cls(
        "http://edged:8080", "worker-token", SITE,
        spool_dir=str(tmp_path / "spool"), post=post, **kwargs,
    )


def test_payloads_carry_the_backend_contract_field_names():
    record = _record()
    payload = build_attribution_payload(record, SITE)
    # The wire person_id is the business id (violations.person_id holds
    # business ids); the registry UUID never leaves the worker.
    assert payload == {
        "site_id": SITE,
        "violation_id": record.event_id,
        "person_id": "E-104",
        "confidence": 0.91,
    }
    assert validate_attribution_payload(payload) is None

    dwell = build_dwell_payload(_episode(), SITE)
    # Unidentified person: empty string, never null; the backend
    # computes the duration, so none is sent.
    assert dwell["person_id"] == "" and dwell["cluster_ref"] == "journey:12"
    assert dwell["over_threshold"] is True
    assert "duration_sec" not in dwell and "camera_id" not in dwell
    assert validate_dwell_payload(dwell) is None

    identified = build_dwell_payload(_episode(person_id="E-104", cluster_ref=None), SITE)
    assert identified["person_id"] == "E-104" and identified["cluster_ref"] == ""
    assert validate_dwell_payload(identified) is None


def test_validators_refuse_what_the_backend_would_refuse():
    bad = build_attribution_payload(_record(person_match_confidence=1.5), SITE)
    assert validate_attribution_payload(bad) is not None
    bad = build_attribution_payload(_record(), SITE)
    bad["violation_id"] = "not-a-uuid"
    assert validate_attribution_payload(bad) is not None
    bad = build_attribution_payload(_record(business_id=""), SITE)
    assert validate_attribution_payload(bad) is not None  # no business id, no attribution
    bad = build_dwell_payload(_episode(person_id=None, cluster_ref=None), SITE)
    assert validate_dwell_payload(bad) is not None  # an episode must name somebody
    bad = build_dwell_payload(_episode(), SITE)
    bad["exited_at"] = "not-a-timestamp"
    assert validate_dwell_payload(bad) is not None


def test_submit_spools_and_queues_without_posting_inline(tmp_path):
    post = StubPost()
    poster = _poster(AttributionPoster, post, tmp_path)
    record = _record()
    assert poster.submit(record) is True
    assert post.calls == []  # the frame loop never posts: delivery is background/explicit
    assert poster.pending == 1 and poster.spooled == 1
    poster.flush()
    assert len(post.calls) == 1
    url, token, payload = post.calls[0]
    assert url.endswith("/api/v1/edge/violation-attributions") and token == "worker-token"
    assert payload["violation_id"] == record.event_id
    assert payload["person_id"] == record.business_id
    assert poster.pending == 0 and poster.spooled == 0


def test_failed_delivery_keeps_the_spool_and_the_queue_head(tmp_path):
    post = StubPost(error=ConnectionError("edged down"))
    poster = _poster(AttributionPoster, post, tmp_path, attempts=1)
    assert poster.submit(_record()) is True
    poster.flush()
    assert poster.pending == 1 and poster.spooled == 1
    post.error = None
    poster.flush()
    assert poster.pending == 0 and poster.spooled == 0


def test_permanent_refusal_drops_instead_of_wedging(tmp_path):
    post = StubPost(error=EdgeHTTPError(400, "http://edged:8080"))
    poster = _poster(AttributionPoster, post, tmp_path, attempts=3)
    first, second = _record(), _record()
    poster.submit(first)
    poster.submit(second)
    poster.flush()
    # Both were attempted; the refused one is gone, the second delivered
    # (the stub refuses everything, so both drop — the point is the
    # second was reached at all).
    assert len(post.calls) == 2
    assert poster.pending == 0 and poster.spooled == 0


def test_spool_survives_a_restart_and_redelivers(tmp_path):
    post = StubPost(error=ConnectionError("down"))
    poster = _poster(AttributionPoster, post, tmp_path, attempts=1)
    record = _record()
    poster.submit(record)
    poster.flush()
    del poster

    post2 = StubPost()
    revived = _poster(AttributionPoster, post2, tmp_path, attempts=1)
    assert revived.pending == 1  # reloaded from the spool
    revived.flush()
    assert [c[2]["violation_id"] for c in post2.calls] == [record.event_id]
    assert revived.spooled == 0


def test_background_flusher_delivers_without_an_explicit_flush(tmp_path):
    post = StubPost()
    poster = _poster(
        AttributionPoster, post, tmp_path, autostart=True, flush_interval_sec=0.05
    )
    try:
        assert poster.submit(_record()) is True
        deadline = time.time() + 5.0
        while not post.calls and time.time() < deadline:
            time.sleep(0.02)
        assert len(post.calls) == 1
    finally:
        poster.stop()


def test_unconfigured_poster_without_spool_drops_but_never_raises():
    poster = AttributionPoster("", "", SITE, spool_dir="", post=StubPost(), autostart=False)
    assert poster.submit(_record()) is False
    poster.flush()  # no-op, no raise
    poster.stop()


def test_spool_files_are_plain_json_with_the_payload(tmp_path):
    post = StubPost(error=ConnectionError("down"))
    poster = _poster(DwellPoster, post, tmp_path, attempts=1)
    episode = _episode()
    assert poster.submit(episode) is True
    files = list((tmp_path / "spool").glob("*.json"))
    assert len(files) == 1
    stored = json.loads(files[0].read_text())
    assert stored["id"] == episode.id and stored["door_id"] == "door-bath-1"
