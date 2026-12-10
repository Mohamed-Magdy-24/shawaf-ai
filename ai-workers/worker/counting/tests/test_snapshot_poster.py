import json
import os
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace
from unittest import mock

from worker.counting.reconcile import ProductionSnapshot
from worker.counting.snapshot_poster import (
    SNAPSHOT_PATH,
    ProductionSnapshotPoster,
    build_payload,
    format_rfc3339,
    poster_from_config,
    validate_payload,
)

SITE_ID = "3f6b0f4e-7a1c-4b6d-9c2a-5e8f0a1b2c3d"
START = datetime(2026, 12, 7, 8, 0, tzinfo=timezone.utc)
END = datetime(2026, 12, 7, 9, 0, tzinfo=timezone.utc)

# The fields of the Go DTO in production_handlers.go — no more, no fewer
# (the decoder runs with DisallowUnknownFields).
DTO_FIELDS = {
    "site_id",
    "window_start",
    "window_end",
    "raw_cakes",
    "raw_rejects",
    "bags",
    "packing_rejects",
    "cartons_sealed",
    "sku_mix",
    "bags_per_carton",
}


def snapshot(**overrides):
    values = dict(
        raw_cakes=1000,
        raw_rejects=20,
        bags=960,
        packing_rejects=20,
        cartons_sealed=24,
        sku_mix={"Beef": 24},
        bags_per_carton={"Beef": 40},
    )
    values.update(overrides)
    return ProductionSnapshot(**values)


class RecordingPost:
    """Fake transport: records (url, token, payload), fails on demand."""

    def __init__(self, failures=0):
        self.calls = []
        self.failures = failures  # fail this many times, then succeed

    def __call__(self, url, token, payload):
        self.calls.append((url, token, payload))
        if self.failures > 0:
            self.failures -= 1
            raise ConnectionError("edged unreachable")


def make_poster(post, **kwargs):
    kwargs.setdefault("sleep", lambda _seconds: None)
    kwargs.setdefault("autostart", False)  # delivery is driven by explicit flush() calls
    return ProductionSnapshotPoster("http://127.0.0.1:8080", "tok", SITE_ID, post=post, **kwargs)


class PayloadShapeTests(unittest.TestCase):
    def test_payload_matches_go_dto_exactly(self):
        payload = build_payload(snapshot(), SITE_ID, START, END)
        self.assertEqual(set(payload), DTO_FIELDS)
        self.assertEqual(payload["site_id"], SITE_ID)
        self.assertEqual(payload["window_start"], "2026-12-07T08:00:00Z")
        self.assertEqual(payload["window_end"], "2026-12-07T09:00:00Z")
        self.assertEqual(payload["raw_cakes"], 1000)
        self.assertEqual(payload["raw_rejects"], 20)
        self.assertEqual(payload["bags"], 960)
        self.assertEqual(payload["packing_rejects"], 20)
        self.assertEqual(payload["cartons_sealed"], 24)
        self.assertEqual(payload["sku_mix"], {"Beef": 24})
        self.assertEqual(payload["bags_per_carton"], {"Beef": 40})

    def test_payload_maps_are_copies_not_aliases(self):
        snap = snapshot()
        payload = build_payload(snap, SITE_ID, START, END)
        snap.sku_mix["Beef"] = 99
        self.assertEqual(payload["sku_mix"], {"Beef": 24})

    def test_rfc3339_converts_offsets_to_utc(self):
        plus_two = timezone(timedelta(hours=2))
        moment = datetime(2026, 12, 7, 10, 30, tzinfo=plus_two)
        self.assertEqual(format_rfc3339(moment), "2026-12-07T08:30:00Z")

    def test_same_window_repost_is_byte_identical(self):
        # Same-window replace only works if a re-report carries the same
        # (site_id, window_start, window_end) identity and body.
        post = RecordingPost()
        poster = make_poster(post)
        self.assertTrue(poster.submit(snapshot(), START, END))
        poster.flush()
        self.assertTrue(poster.submit(snapshot(), START, END))
        poster.flush()
        first, second = post.calls[0][2], post.calls[1][2]
        self.assertEqual(json.dumps(first, sort_keys=True), json.dumps(second, sort_keys=True))
        for key in ("site_id", "window_start", "window_end"):
            self.assertEqual(first[key], second[key])

    def test_url_construction(self):
        post = RecordingPost()
        poster = ProductionSnapshotPoster(
            "127.0.0.1:8080/", "tok", SITE_ID, post=post, sleep=lambda s: None,
            autostart=False,
        )
        self.assertTrue(poster.submit(snapshot(), START, END))
        poster.flush()
        url, token, _payload = post.calls[0]
        self.assertEqual(url, "http://127.0.0.1:8080" + SNAPSHOT_PATH)
        self.assertEqual(token, "tok")


class ValidationTests(unittest.TestCase):
    def setUp(self):
        self.post = RecordingPost()
        self.poster = make_poster(self.post)

    def assert_dropped(self, snap, start=START, end=END):
        self.assertFalse(self.poster.submit(snap, start, end))
        self.assertEqual(self.post.calls, [])
        self.assertEqual(self.poster.pending, 0)

    def test_negative_count_dropped(self):
        self.assert_dropped(snapshot(raw_cakes=-1))

    def test_count_above_backend_cap_dropped(self):
        self.assert_dropped(snapshot(bags=10_000_001))

    def test_zero_bags_per_carton_dropped(self):
        self.assert_dropped(snapshot(bags_per_carton={"Beef": 0}))

    def test_empty_sku_key_dropped(self):
        self.assert_dropped(snapshot(sku_mix={"": 3}))

    def test_control_char_sku_dropped(self):
        self.assert_dropped(snapshot(sku_mix={"Be\tef": 3}))

    def test_end_not_after_start_dropped(self):
        self.assert_dropped(snapshot(), start=END, end=START)

    def test_window_over_31_days_dropped(self):
        self.assert_dropped(snapshot(), end=START + timedelta(days=31, seconds=1))

    def test_naive_window_bounds_dropped(self):
        naive = datetime(2026, 12, 7, 8, 0)
        self.assert_dropped(snapshot(), start=naive, end=END)

    def test_validate_payload_accepts_built_payload(self):
        self.assertIsNone(validate_payload(build_payload(snapshot(), SITE_ID, START, END)))

    def test_validate_payload_rejects_non_uuid_site(self):
        payload = build_payload(snapshot(), SITE_ID, START, END)
        payload["site_id"] = "not-a-uuid"
        self.assertIsNotNone(validate_payload(payload))


class DeliveryTests(unittest.TestCase):
    def test_failure_is_swallowed_and_window_stays_queued(self):
        post = RecordingPost(failures=100)
        poster = make_poster(post, attempts=2)
        self.assertTrue(poster.submit(snapshot(), START, END))  # no raise
        poster.flush()  # the background pass, driven explicitly here
        self.assertEqual(poster.pending, 1)
        self.assertEqual(len(post.calls), 2)  # both attempts were made

    def test_backoff_delays_double_and_are_capped_by_attempts(self):
        delays = []
        post = RecordingPost(failures=100)
        poster = ProductionSnapshotPoster(
            "http://127.0.0.1:8080", "tok", SITE_ID,
            post=post, attempts=4, backoff_base_sec=0.25, sleep=delays.append,
            autostart=False,
        )
        poster.submit(snapshot(), START, END)
        poster.flush()
        self.assertEqual(delays, [0.25, 0.5, 1.0])  # no sleep after the last attempt

    def test_retry_then_success_delivers(self):
        post = RecordingPost(failures=2)
        poster = make_poster(post, attempts=3)
        self.assertTrue(poster.submit(snapshot(), START, END))
        poster.flush()
        self.assertEqual(poster.pending, 0)
        self.assertEqual(len(post.calls), 3)

    def test_queued_window_is_retried_on_next_flush(self):
        post = RecordingPost(failures=3)
        poster = make_poster(post, attempts=3)
        poster.submit(snapshot(), START, END)
        poster.flush()  # exhausts its 3 attempts, stays queued
        self.assertEqual(poster.pending, 1)
        poster.submit(snapshot(), START + timedelta(hours=1), END + timedelta(hours=1))
        poster.flush()
        self.assertEqual(poster.pending, 0)
        self.assertEqual(len(post.calls), 3 + 1 + 1)  # retry of window 1, then window 2

    def test_failed_head_blocks_later_windows_fifo(self):
        post = RecordingPost(failures=100)
        poster = make_poster(post, attempts=1)
        poster.submit(snapshot(), START, END)
        poster.submit(snapshot(), START + timedelta(hours=1), END + timedelta(hours=1))
        poster.flush()
        poster.flush()  # each pass retries the head once and stops there
        self.assertEqual(poster.pending, 2)
        starts = [call[2]["window_start"] for call in post.calls]
        self.assertEqual(starts, ["2026-12-07T08:00:00Z", "2026-12-07T08:00:00Z"])

    def test_permanently_refused_head_is_dropped_and_later_windows_flow(self):
        # A 4xx refusal is about this payload (rotated token, tightened
        # validation): it must not wedge every later window behind it.
        from worker.edge_http import EdgeHTTPError

        delivered = []

        def post(url, token, payload):
            if payload["window_start"] == "2026-12-07T08:00:00Z":
                raise EdgeHTTPError(400, url)
            delivered.append(payload["window_start"])

        poster = make_poster(post, attempts=3)
        poster.submit(snapshot(), START, END)
        poster.submit(snapshot(), START + timedelta(hours=1), END + timedelta(hours=1))
        poster.flush()
        self.assertEqual(poster.pending, 0)
        self.assertEqual(delivered, ["2026-12-07T09:00:00Z"])

    def test_server_error_head_stays_queued_for_retry(self):
        from worker.edge_http import EdgeHTTPError

        def post(url, token, payload):
            raise EdgeHTTPError(503, url)

        poster = make_poster(post, attempts=1)
        poster.submit(snapshot(), START, END)
        poster.flush()
        self.assertEqual(poster.pending, 1)

    def test_bounded_queue_drops_oldest(self):
        post = RecordingPost(failures=100)
        poster = make_poster(post, attempts=1, max_queue=2)
        for hour in range(3):
            poster.submit(snapshot(), START + timedelta(hours=hour), END + timedelta(hours=hour))
        self.assertEqual(poster.pending, 2)
        queued_starts = [item["window_start"] for item in poster._queue]
        self.assertEqual(queued_starts, ["2026-12-07T09:00:00Z", "2026-12-07T10:00:00Z"])

    def test_disabled_poster_drops_quietly(self):
        post = RecordingPost()
        for base, token, site in (
            ("", "tok", SITE_ID),               # no edged HTTP address
            ("http://127.0.0.1:8080", "", SITE_ID),  # no worker token
            ("http://127.0.0.1:8080", "tok", ""),    # site not known yet
            ("http://127.0.0.1:8080", "tok", lambda: ""),  # callable, still unknown
        ):
            poster = ProductionSnapshotPoster(base, token, site, post=post, sleep=lambda s: None)
            self.assertFalse(poster.submit(snapshot(), START, END))
        self.assertEqual(post.calls, [])


class ConfigFactoryTests(unittest.TestCase):
    def test_poster_from_config_uses_config_and_env(self):
        config = SimpleNamespace(site_id=SITE_ID, shared_secret_token="tok")
        post = RecordingPost()
        with mock.patch.dict(os.environ, {"EDGED_HTTP_ADDR": "http://10.0.0.5:9000"}):
            poster = poster_from_config(config, post=post, sleep=lambda s: None, autostart=False)
        self.assertTrue(poster.enabled)
        self.assertTrue(poster.submit(snapshot(), START, END))
        poster.flush()
        url, token, payload = post.calls[0]
        self.assertEqual(url, "http://10.0.0.5:9000" + SNAPSHOT_PATH)
        self.assertEqual(token, "tok")
        self.assertEqual(payload["site_id"], SITE_ID)


if __name__ == "__main__":
    unittest.main()
