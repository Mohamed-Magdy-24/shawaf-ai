import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

from worker.learning.review_poster import (
    REVIEW_PATH,
    LearningReviewPoster,
    build_payload,
    poster_from_config,
    validate_payload,
)
from worker.learning.review_producer import ReviewItem

SITE_ID = "3f6b0f4e-7a1c-4b6d-9c2a-5e8f0a1b2c3d"
T0 = datetime(2026, 12, 8, 9, 30, tzinfo=timezone.utc)

# The fields of the proposed ingestion DTO — the columns of
# learning_review_items (migration 00034) the worker supplies, no more,
# no fewer (the backend's strict decoders reject unknown fields).
DTO_FIELDS = {
    "id",
    "site_id",
    "camera_id",
    "camera_name",
    "predicted_class",
    "confidence",
    "reason",
    "snapshot_path",
    "candidate_classes",
    "detected_at",
}

_counter = [0]


def item(**overrides):
    _counter[0] += 1
    values = dict(
        id=f"00000000-0000-4000-8000-{_counter[0]:012d}",
        camera_id="cam-1",
        camera_name="Packing 2",
        predicted_class="carton_damaged",
        confidence=0.512345678,
        reason="low_confidence",
        snapshot_path="",
        candidate_classes=["carton_intact", "bag"],
        detected_at=T0,
    )
    values.update(overrides)
    if not values["snapshot_path"]:
        values["snapshot_path"] = f"{SITE_ID}/2026/12/08/{values['id']}.jpg"
    return ReviewItem(**values)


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


def make_poster(post, spool_dir="", **kwargs):
    kwargs.setdefault("sleep", lambda _seconds: None)
    kwargs.setdefault("autostart", False)  # delivery is driven by explicit flush() calls
    return LearningReviewPoster(
        "http://127.0.0.1:8080", "tok", SITE_ID, spool_dir=spool_dir, post=post, **kwargs
    )


class PayloadShapeTests(unittest.TestCase):
    def test_payload_matches_contract_exactly(self):
        payload = build_payload(item(), SITE_ID)
        self.assertEqual(set(payload), DTO_FIELDS)
        self.assertEqual(payload["site_id"], SITE_ID)
        self.assertEqual(payload["predicted_class"], "carton_damaged")
        self.assertEqual(payload["confidence"], 0.5123)  # rounded for stable bytes
        self.assertEqual(payload["detected_at"], "2026-12-08T09:30:00Z")
        self.assertEqual(payload["candidate_classes"], ["carton_intact", "bag"])

    def test_candidate_list_is_copied(self):
        it = item()
        payload = build_payload(it, SITE_ID)
        it.candidate_classes.append("person")
        self.assertEqual(payload["candidate_classes"], ["carton_intact", "bag"])

    def test_valid_payload_passes_validation(self):
        self.assertIsNone(validate_payload(build_payload(item(), SITE_ID)))
        self.assertIsNone(validate_payload(build_payload(item(snapshot_path=""), SITE_ID)))


class ValidationTests(unittest.TestCase):
    def assert_refused(self, **overrides):
        payload = build_payload(item(), SITE_ID)
        payload.update(overrides)
        self.assertIsNotNone(validate_payload(payload), f"expected refusal for {overrides}")

    def test_schema_violations_refused(self):
        self.assert_refused(id="not-a-uuid")
        self.assert_refused(site_id="not-a-uuid")
        self.assert_refused(camera_id="c" * 101)          # VARCHAR(100)
        self.assert_refused(camera_name="n" * 201)        # VARCHAR(200)
        self.assert_refused(predicted_class="")           # NOT NULL, non-empty
        self.assert_refused(predicted_class="x" * 101)    # VARCHAR(100)
        self.assert_refused(predicted_class="bad\x07class")
        self.assert_refused(confidence=1.01)              # 00034 CHECK [0, 1]
        self.assert_refused(confidence=-0.1)
        self.assert_refused(confidence=float("nan"))
        self.assert_refused(confidence=True)
        self.assert_refused(reason="uncertain")           # 00034 CHECK enum
        self.assert_refused(candidate_classes=["ok"] * 129)
        self.assert_refused(candidate_classes=["bad\x07"])
        self.assert_refused(detected_at="2026-12-08 09:30:00")
        self.assert_refused(detected_at="not-a-time")

    def test_snapshot_path_containment(self):
        # The backend snapshot handler only serves paths inside the
        # item's own tenant folder.
        self.assert_refused(snapshot_path="../secret.jpg")
        self.assert_refused(snapshot_path="/abs/path.jpg")
        self.assert_refused(snapshot_path="other-site/2026/12/08/x.jpg")
        self.assert_refused(snapshot_path=f"{SITE_ID}/../escape.jpg")
        self.assert_refused(snapshot_path=f"{SITE_ID}\\windows.jpg")


class DeliveryTests(unittest.TestCase):
    def test_submit_posts_to_contract_path_and_clears_spool(self):
        post = RecordingPost()
        with tempfile.TemporaryDirectory() as spool:
            poster = make_poster(post, spool_dir=spool)
            self.assertTrue(poster.submit(item()))
            poster.flush()  # the background pass, driven explicitly here
            self.assertEqual(len(post.calls), 1)
            url, token, payload = post.calls[0]
            self.assertTrue(url.endswith(REVIEW_PATH))
            self.assertEqual(token, "tok")
            self.assertEqual(set(payload), DTO_FIELDS)
            self.assertEqual(poster.pending, 0)
            self.assertEqual(poster.spooled, 0)  # acknowledged: spool file deleted

    def test_failed_delivery_stays_queued_and_spooled(self):
        post = RecordingPost(failures=99)
        with tempfile.TemporaryDirectory() as spool:
            poster = make_poster(post, spool_dir=spool)
            self.assertTrue(poster.submit(item()))  # custody taken despite failure
            self.assertEqual(poster.pending, 1)
            self.assertEqual(poster.spooled, 1)

    def test_spool_survives_restart_and_delivers_later(self):
        with tempfile.TemporaryDirectory() as spool:
            first = make_poster(RecordingPost(failures=99), spool_dir=spool)
            self.assertTrue(first.submit(item()))
            self.assertEqual(first.pending, 1)

            post = RecordingPost()
            second = make_poster(post, spool_dir=spool)  # a "restarted" worker
            self.assertEqual(second.pending, 1)          # reloaded from the spool
            second.flush()
            self.assertEqual(len(post.calls), 1)
            self.assertEqual(second.pending, 0)
            self.assertEqual(second.spooled, 0)

    def test_backoff_sequence_and_eventual_success(self):
        delays = []
        post = RecordingPost(failures=2)
        poster = make_poster(post, sleep=delays.append)
        self.assertTrue(poster.submit(item()))
        poster.flush()
        self.assertEqual(delays, [0.25, 0.5])
        self.assertEqual(len(post.calls), 3)

    def test_bounded_queue_drops_oldest_and_its_spool_file(self):
        post = RecordingPost(failures=999)
        with tempfile.TemporaryDirectory() as spool:
            poster = make_poster(post, spool_dir=spool, max_queue=2)
            items = [item(detected_at=T0 + timedelta(minutes=i)) for i in range(3)]
            for it in items:
                poster.submit(it)
            self.assertEqual(poster.pending, 2)
            self.assertEqual(poster.spooled, 2)
            files = os.listdir(spool)
            self.assertEqual(len(files), 2)
            self.assertFalse(any(items[0].id in name for name in files))  # oldest dropped

    def test_spool_cap_drops_oldest_when_transport_down(self):
        with tempfile.TemporaryDirectory() as spool:
            poster = LearningReviewPoster(
                "", "", SITE_ID, spool_dir=spool, post=RecordingPost(), max_spool=2,
                sleep=lambda s: None,
            )
            for i in range(3):
                self.assertTrue(poster.submit(item(detected_at=T0 + timedelta(minutes=i))))
            self.assertEqual(poster.spooled, 2)

    def test_spooled_items_reload_oldest_first(self):
        with tempfile.TemporaryDirectory() as spool:
            down = LearningReviewPoster("", "", SITE_ID, spool_dir=spool, sleep=lambda s: None)
            later = item(detected_at=T0 + timedelta(minutes=5))
            earlier = item(detected_at=T0)
            down.submit(later)
            down.submit(earlier)
            post = RecordingPost()
            up = make_poster(post, spool_dir=spool)
            up.flush()
            self.assertEqual([c[2]["id"] for c in post.calls], [earlier.id, later.id])


class DisabledPosterTests(unittest.TestCase):
    def test_unconfigured_poster_with_spool_still_takes_custody(self):
        with tempfile.TemporaryDirectory() as spool:
            poster = LearningReviewPoster("", "", SITE_ID, spool_dir=spool, sleep=lambda s: None)
            self.assertFalse(poster.enabled)
            self.assertTrue(poster.submit(item()))
            self.assertEqual(poster.spooled, 1)
            self.assertEqual(poster.pending, 0)

    def test_unconfigured_poster_without_spool_drops_quietly(self):
        poster = LearningReviewPoster("", "", "", sleep=lambda s: None)
        self.assertFalse(poster.submit(item()))

    def test_invalid_item_refused_before_spool(self):
        with tempfile.TemporaryDirectory() as spool:
            poster = make_poster(RecordingPost(), spool_dir=spool)
            self.assertFalse(poster.submit(item(confidence=1.5)))
            self.assertEqual(poster.spooled, 0)
            self.assertEqual(poster.pending, 0)


class PosterFromConfigTests(unittest.TestCase):
    def config(self, tmp, **overrides):
        values = dict(
            shared_secret_token="tok",
            site_id=SITE_ID,
            snapshot_base_dir=os.path.join(tmp, "snapshots"),
            learning_spool_dir="",
            learning_spool_max_items=50,
        )
        values.update(overrides)
        return SimpleNamespace(**values)

    def test_spool_defaults_beside_snapshots(self):
        with tempfile.TemporaryDirectory() as tmp:
            poster = poster_from_config(
                self.config(tmp), base_url="http://127.0.0.1:8080", post=RecordingPost()
            )
            self.assertTrue(poster.enabled)
            self.assertTrue(poster.submit(item()))
            self.assertTrue(os.path.isdir(os.path.join(tmp, "learning-spool")))

    def test_explicit_spool_dir_and_site_callable(self):
        with tempfile.TemporaryDirectory() as tmp:
            spool = os.path.join(tmp, "outbox")
            cfg = self.config(tmp, learning_spool_dir=spool)
            poster = poster_from_config(cfg, base_url="")
            self.assertFalse(poster.enabled)  # no edged address yet
            self.assertTrue(poster.submit(item()))
            self.assertEqual(poster.spooled, 1)
            cfg.site_id = ""  # site unknown: custody stays spool-only
            self.assertFalse(poster.enabled)


if __name__ == "__main__":
    unittest.main()
