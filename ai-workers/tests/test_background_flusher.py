"""Background delivery proofs for the frame-path reporters.

The security pass (PR #33) documented that a synchronous flush inside
the frame loop can stall a camera pipeline for seconds — worst case
~15.75 s for the production snapshot poster retrying a dead edged at
window close. These tests pin the correction for the three reporters
that were converted to spool-first + background-flusher delivery
(worker/spool_poster.py and worker/zone_timers.py):

(a) submit() returns immediately even when the transport would block
    for a long time — the frame path only ever validates, spools and
    queues;
(b) records spooled while the server is down are delivered by the
    background flusher once the server returns, with no caller
    involvement, and their spool files are deleted on ack;
(c) a payload edged permanently refuses (4xx other than 429) is
    dropped after exactly one attempt per delivery pass — no retry
    storm — and does not wedge the records behind it.
"""

import os
import threading
import time
import uuid
from datetime import datetime, timedelta, timezone

import pytest

from worker.counting.reconcile import ProductionSnapshot
from worker.counting.snapshot_poster import ProductionSnapshotPoster
from worker.edge_http import EdgeHTTPError
from worker.learning.review_poster import LearningReviewPoster
from worker.learning.review_producer import ReviewItem
from worker.zone_timers import ZoneActivityReporter

SITE_ID = "3f6b0f4e-7a1c-4b6d-9c2a-5e8f0a1b2c3d"
START = datetime(2026, 12, 9, 8, 0, tzinfo=timezone.utc)
END = datetime(2026, 12, 9, 9, 0, tzinfo=timezone.utc)


def wait_until(predicate, timeout=5.0):
    deadline = time.monotonic() + timeout
    while time.monotonic() < deadline:
        if predicate():
            return True
        time.sleep(0.02)
    return predicate()


def snapshot():
    return ProductionSnapshot(
        raw_cakes=10, raw_rejects=1, bags=9, packing_rejects=1,
        cartons_sealed=1, sku_mix={"Beef": 1}, bags_per_carton={"Beef": 40},
    )


def review_item():
    item_id = str(uuid.uuid4())
    return ReviewItem(
        id=item_id, camera_id="cam-1", camera_name="Packing 2",
        predicted_class="carton_damaged", confidence=0.5,
        reason="low_confidence",
        snapshot_path=f"{SITE_ID}/2026/12/09/{item_id}.jpg",
        candidate_classes=["carton_intact"], detected_at=START,
    )


class BlockingPost:
    """A transport that blocks until released — a wedged edged."""

    def __init__(self):
        self.release = threading.Event()
        self.calls = []

    def __call__(self, url, token, payload):
        self.calls.append((url, token, payload))
        self.release.wait(timeout=30)


# ---------------------------------------------------------------------------
# (a) A dead/wedged server never stalls the submitting (frame) path
# ---------------------------------------------------------------------------

def test_counting_submit_never_waits_for_the_network(tmp_path):
    post = BlockingPost()
    poster = ProductionSnapshotPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), sleep=lambda s: None,
        flush_interval_sec=0.05,
    )
    try:
        began = time.monotonic()
        assert poster.submit(snapshot(), START, END) is True
        assert time.monotonic() - began < 1.0  # custody only; no network wait
        assert poster.pending == 1
        assert poster.spooled == 1
    finally:
        post.release.set()
        poster.stop()


def test_zone_reporter_submit_never_waits_for_the_network(tmp_path):
    post = BlockingPost()
    reporter = ZoneActivityReporter(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), flush_interval_sec=0.05,
    )
    try:
        began = time.monotonic()
        reporter.submit("cam", "zone-1", [{"interval_id": "i-1"}])
        reporter.submit_payload({"camera_id": "cam", "cells": []})
        assert time.monotonic() - began < 1.0
        assert reporter.pending == 2
    finally:
        post.release.set()
        reporter.stop()


def test_learning_submit_never_waits_for_the_network(tmp_path):
    post = BlockingPost()
    poster = LearningReviewPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), sleep=lambda s: None,
        flush_interval_sec=0.05,
    )
    try:
        began = time.monotonic()
        assert poster.submit(review_item()) is True
        assert time.monotonic() - began < 1.0
        assert poster.pending == 1
        assert poster.spooled == 1
    finally:
        post.release.set()
        poster.stop()


# ---------------------------------------------------------------------------
# (b) Spooled records deliver when the server returns — background only
# ---------------------------------------------------------------------------

class FlakyPost:
    """Fails (transiently) until told to recover, then records calls."""

    def __init__(self):
        self.down = True
        self.calls = []

    def __call__(self, url, token, payload):
        if self.down:
            raise ConnectionError("edged unreachable")
        self.calls.append((url, token, payload))


def test_counting_spool_delivers_when_server_returns(tmp_path):
    post = FlakyPost()
    spool = tmp_path / "spool"
    poster = ProductionSnapshotPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(spool), attempts=1, sleep=lambda s: None,
        flush_interval_sec=0.05,
    )
    try:
        assert poster.submit(snapshot(), START, END) is True
        assert poster.spooled == 1
        post.down = False
        assert wait_until(lambda: poster.pending == 0 and poster.spooled == 0)
        assert len(post.calls) == 1
        assert post.calls[0][2]["window_start"] == "2026-12-09T08:00:00Z"
        assert os.listdir(spool) == []  # acked: spool file deleted
    finally:
        poster.stop()


def test_zone_spool_delivers_when_server_returns(tmp_path):
    post = FlakyPost()
    spool = tmp_path / "spool"
    reporter = ZoneActivityReporter(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(spool), flush_interval_sec=0.05,
    )
    try:
        reporter.submit("cam", "zone-1", [{"interval_id": "i-1"}])
        assert reporter.pending == 1
        post.down = False
        assert wait_until(lambda: reporter.pending == 0)
        assert [p["intervals"][0]["interval_id"] for _u, _t, p in post.calls] == ["i-1"]
        assert os.listdir(spool) == []
    finally:
        reporter.stop()


def test_zone_spool_survives_restart(tmp_path):
    spool = str(tmp_path / "spool")
    down = FlakyPost()
    first = ZoneActivityReporter(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=down,
        spool_dir=spool, autostart=False,
    )
    first.submit("cam", "zone-1", [{"interval_id": "i-9"}])
    assert first.pending == 1
    first.stop()

    post = FlakyPost()
    post.down = False
    second = ZoneActivityReporter(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=spool, autostart=False,
    )
    try:
        assert second.pending == 1  # reloaded from the spool
        second.flush()
        assert second.pending == 0
        assert [p["intervals"][0]["interval_id"] for _u, _t, p in post.calls] == ["i-9"]
    finally:
        second.stop()


# ---------------------------------------------------------------------------
# (c) Permanent 4xx: dropped after one attempt per pass, no retry storm
# ---------------------------------------------------------------------------

class RefusingPost:
    """Refuses one marked payload permanently; delivers the rest."""

    def __init__(self, marker):
        self.marker = marker
        self.attempts = []
        self.delivered = []

    def __call__(self, url, token, payload):
        self.attempts.append(payload)
        if self.marker in str(payload):
            raise EdgeHTTPError(400, url)
        self.delivered.append(payload)


def test_counting_permanent_refusal_drops_without_retry_storm(tmp_path):
    post = RefusingPost("2026-12-09T08:00:00Z")
    poster = ProductionSnapshotPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), attempts=3, sleep=lambda s: None,
        autostart=False,
    )
    poster.submit(snapshot(), START, END)  # the refused window
    poster.submit(snapshot(), START + timedelta(hours=1), END + timedelta(hours=1))
    poster.flush()
    refused = [p for p in post.attempts if p["window_start"] == "2026-12-09T08:00:00Z"]
    assert len(refused) == 1  # a permanent refusal is not retried, even with attempts=3
    assert [p["window_start"] for p in post.delivered] == ["2026-12-09T09:00:00Z"]
    assert poster.pending == 0
    assert poster.spooled == 0


def test_zone_permanent_refusal_drops_without_wedging(tmp_path):
    post = RefusingPost("bad")
    reporter = ZoneActivityReporter(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), autostart=False,
    )
    reporter.submit("cam", "zone-1", [{"interval_id": "bad"}])
    reporter.submit("cam", "zone-1", [{"interval_id": "good"}])
    reporter.flush()
    reporter.flush()  # a second pass must not re-attempt the dropped payload
    refused = [p for p in post.attempts if p["intervals"][0]["interval_id"] == "bad"]
    assert len(refused) == 1
    assert [p["intervals"][0]["interval_id"] for p in post.delivered] == ["good"]
    assert reporter.pending == 0


def test_learning_permanent_refusal_drops_and_flows_on(tmp_path):
    bad = review_item()
    post = RefusingPost(bad.id)
    poster = LearningReviewPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, post=post,
        spool_dir=str(tmp_path / "spool"), attempts=3, sleep=lambda s: None,
        autostart=False,
    )
    assert poster.submit(bad) is True
    assert poster.submit(review_item()) is True
    poster.flush()
    refused = [p for p in post.attempts if p["id"] == bad.id]
    assert len(refused) == 1
    assert len(post.delivered) == 1
    assert poster.pending == 0
    assert poster.spooled == 0


if __name__ == "__main__":
    raise SystemExit(pytest.main([__file__, "-q"]))
