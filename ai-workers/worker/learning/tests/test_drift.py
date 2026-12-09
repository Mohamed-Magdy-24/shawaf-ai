"""The drift watch: baseline/window statistics, the site-stamped flag,
the poster's custody rules, and the monitor's cooldown."""

import time
from datetime import datetime, timezone

import pytest

from worker.edge_http import EdgeHTTPError
from worker.learning.drift import (
    CameraDriftTracker,
    DriftFlag,
    DriftMonitor,
    DriftPoster,
    build_payload,
    validate_payload,
)

SITE = "11111111-1111-4111-8111-111111111111"
FLAG_ID = "12121212-1212-4121-8121-121212121212"
NOW = datetime(2026, 12, 7, 6, 30, tzinfo=timezone.utc)


def make_flag(**overrides):
    fields = dict(
        id=FLAG_ID, site_id=SITE, camera_id="cam4", camera_name="Fryer exit",
        reason="mean confidence shifted -0.30 (baseline 0.80, window 0.50, n=30)",
        detected_at=NOW,
    )
    fields.update(overrides)
    return DriftFlag(**fields)


def tracker(**kwargs):
    kwargs.setdefault("baseline_samples", 10)
    kwargs.setdefault("window_samples", 10)
    kwargs.setdefault("min_window", 5)
    return CameraDriftTracker(**kwargs)


def feed(trk, value, n):
    reason = None
    for _ in range(n):
        reason = trk.observe([value])
    return reason


def test_tracker_needs_a_baseline_before_judging():
    trk = tracker()
    assert feed(trk, 0.1, 9) is None  # still learning the baseline
    assert not trk.baseline_ready
    feed(trk, 0.9, 1)
    assert trk.baseline_ready


def test_tracker_flags_a_mean_shift():
    trk = tracker()
    feed(trk, 0.85, 10)  # baseline: confident camera
    reason = feed(trk, 0.45, 5)
    assert reason is not None and "mean confidence shifted" in reason


def test_tracker_flags_a_low_confidence_surge():
    trk = tracker(mean_shift=0.99)  # mean rule effectively off
    feed(trk, 0.62, 10)  # baseline: all above the 0.5 low threshold
    reason = feed(trk, 0.40, 5)  # window: all low, mean moved only 0.22
    assert reason is not None and "low-confidence share rose" in reason


def test_tracker_quiet_when_distribution_holds():
    trk = tracker()
    feed(trk, 0.85, 10)
    assert feed(trk, 0.83, 5) is None
    assert feed(trk, 0.86, 5) is None


def test_tracker_window_clears_after_judging():
    trk = tracker()
    feed(trk, 0.85, 10)
    assert feed(trk, 0.45, 5) is not None
    # The shifted window was spent on the verdict; a handful of fresh
    # samples is below min_window and judges nothing.
    assert feed(trk, 0.45, 4) is None


def test_payload_validation_mirrors_the_backend():
    assert validate_payload(build_payload(make_flag())) is None
    bad = build_payload(make_flag())
    bad["site_id"] = "not-a-uuid"
    assert validate_payload(bad) is not None
    bad = build_payload(make_flag())
    bad["camera_id"] = ""
    assert validate_payload(bad) is not None
    bad = build_payload(make_flag())
    bad["reason"] = "x" * 1001
    assert validate_payload(bad) is not None
    bad = build_payload(make_flag())
    bad["camera_id"] = "cam\t4"
    assert validate_payload(bad) is not None


class RecordingPost:
    def __init__(self, fail=None):
        self.calls = []
        self.fail = fail

    def __call__(self, url, token, payload):
        self.calls.append((url, token, payload))
        if self.fail is not None:
            raise self.fail


def make_poster(tmp_path, post=None, **kwargs):
    kwargs.setdefault("sleep", lambda s: None)
    return DriftPoster(
        "http://edged:8080", "tok", lambda: SITE,
        spool_dir=str(tmp_path / "spool"), post=post or RecordingPost(), **kwargs,
    )


def test_poster_spools_then_deletes_on_ack(tmp_path, monkeypatch):
    post = RecordingPost()
    poster = make_poster(tmp_path, post=post)
    # Custody is asserted before delivery: keep the background flusher
    # out of this test and drive flush() by hand (it would otherwise
    # race the spool assertions whenever it wins the wake-up).
    monkeypatch.setattr(poster, "_ensure_flusher", lambda: None)
    assert poster.submit(make_flag()) is True
    assert len(poster._spool_files()) == 1  # custody first
    poster.flush()
    assert post.calls and post.calls[0][0].endswith("/api/v1/edge/learning/drift-flags")
    assert post.calls[0][2]["site_id"] == SITE
    assert poster._spool_files() == []  # acknowledged: file deleted
    assert poster.pending == 0


def test_poster_keeps_the_flag_spooled_on_transient_failure(tmp_path):
    post = RecordingPost(fail=RuntimeError("edged down"))
    poster = make_poster(tmp_path, post=post, attempts=2)
    assert poster.submit(make_flag()) is True
    poster.flush()
    assert len(poster._spool_files()) == 1
    assert poster.pending == 1


def test_poster_drops_a_permanently_refused_flag(tmp_path):
    post = RecordingPost(fail=EdgeHTTPError(400, "http://edged:8080/x"))
    poster = make_poster(tmp_path, post=post)
    assert poster.submit(make_flag()) is True
    poster.flush()  # must not wedge or raise
    assert poster._spool_files() == []
    assert poster.pending == 0


def test_poster_reloads_the_spool_on_restart(tmp_path, monkeypatch):
    post = RecordingPost()
    poster = make_poster(tmp_path, post=post)
    # The flag must still be spooled at "restart": no background
    # delivery from the first poster (see the ack test above).
    monkeypatch.setattr(poster, "_ensure_flusher", lambda: None)
    poster.submit(make_flag())
    revived = make_poster(tmp_path, post=post)
    assert revived.pending == 1
    revived.flush()
    assert len(post.calls) == 1


def test_poster_unconfigured_still_spools(tmp_path):
    poster = DriftPoster("", "", lambda: "", spool_dir=str(tmp_path / "spool"),
                         post=RecordingPost(), sleep=lambda s: None)
    assert poster.submit(make_flag()) is True
    assert len(poster._spool_files()) == 1


def test_poster_rejects_an_invalid_flag_at_the_source(tmp_path):
    poster = make_poster(tmp_path)
    assert poster.submit(make_flag(site_id="nope")) is False
    assert poster._spool_files() == []


class FakePoster:
    def __init__(self):
        self.flags = []

    def submit(self, flag):
        self.flags.append(flag)
        return True


def make_monitor(poster, clock=None, cooldown=100.0):
    return DriftMonitor(
        poster, lambda: SITE, cooldown_sec=cooldown,
        clock=clock or (lambda: 0.0),
        tracker_factory=lambda: tracker(),
    )


def test_monitor_flags_drift_with_the_site_stamped():
    poster = FakePoster()
    monitor = make_monitor(poster)
    for _ in range(10):
        monitor.observe("cam4", "Fryer exit", [0.85])
    flag = monitor.observe("cam4", "Fryer exit", [0.45] * 5)
    assert flag is not None
    assert flag.site_id == SITE and flag.camera_id == "cam4"
    assert poster.flags == [flag]


def test_monitor_cooldown_suppresses_repeat_flags():
    poster = FakePoster()
    now = [1000.0]
    monitor = make_monitor(poster, clock=lambda: now[0], cooldown=100.0)
    for _ in range(10):
        monitor.observe("cam4", "Fryer exit", [0.85])
    assert monitor.observe("cam4", "Fryer exit", [0.45] * 5) is not None
    # Still shifted, still inside the cooldown: no second flag.
    assert monitor.observe("cam4", "Fryer exit", [0.45] * 5) is None
    assert len(poster.flags) == 1
    # After the cooldown the same shift flags again.
    now[0] += 101.0
    assert monitor.observe("cam4", "Fryer exit", [0.45] * 5) is not None
    assert len(poster.flags) == 2


def test_monitor_without_a_site_reports_nothing():
    poster = FakePoster()
    monitor = DriftMonitor(poster, lambda: "", tracker_factory=lambda: tracker())
    for _ in range(10):
        monitor.observe("cam4", "Fryer exit", [0.85])
    assert monitor.observe("cam4", "Fryer exit", [0.45] * 5) is None
    assert poster.flags == []
