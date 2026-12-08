import random
import unittest
from datetime import datetime, timedelta, timezone
from types import SimpleNamespace

from worker.learning.review_producer import (
    LearningReviewProducer,
    parse_class_bands,
    producer_from_config,
)

T0 = datetime(2026, 12, 8, 9, 0, tzinfo=timezone.utc)
LABELS = ["person", "carton_intact", "carton_damaged", "bag"]


def det(label, confidence):
    return SimpleNamespace(label=label, confidence=confidence)


class FakePoster:
    """Delivery-boundary fake: records items, accepts on demand."""

    def __init__(self, accept=True):
        self.items = []
        self.accept = accept
        self.flush_calls = 0

    def submit(self, item):
        if self.accept:
            self.items.append(item)
        return self.accept

    def flush(self):
        self.flush_calls += 1


class ScriptedSampler:
    """Spot-check coin with a fixed script of draws (and a call count)."""

    def __init__(self, draws):
        self.draws = list(draws)
        self.calls = 0

    def __call__(self):
        self.calls += 1
        return self.draws.pop(0) if self.draws else 0.99


def make_producer(poster, **kwargs):
    kwargs.setdefault("enabled", True)
    kwargs.setdefault("labels", LABELS)
    kwargs.setdefault("sampler", ScriptedSampler([0.99] * 64))
    return LearningReviewProducer(poster, **kwargs)


class BandSelectionTests(unittest.TestCase):
    def test_band_edges(self):
        poster = FakePoster()
        producer = make_producer(poster, dedupe_window_sec=0)
        cases = [
            (0.3499, None),               # below the band: not queued
            (0.35, "low_confidence"),     # low edge is inclusive
            (0.50, "low_confidence"),
            (0.6499, "low_confidence"),
            (0.65, None),                 # high edge: spot-check territory, coin says no
            (0.99, None),
        ]
        for confidence, expected in cases:
            poster.items.clear()
            queued = producer.observe("cam-1", "", [det("bag", confidence)], T0)
            if expected is None:
                self.assertEqual(queued, 0, f"conf={confidence}")
                self.assertEqual(poster.items, [])
            else:
                self.assertEqual(queued, 1, f"conf={confidence}")
                self.assertEqual(poster.items[0].reason, expected)
                self.assertEqual(poster.items[0].predicted_class, "bag")
                self.assertEqual(poster.items[0].confidence, confidence)

    def test_coin_only_flipped_for_confident_detections(self):
        sampler = ScriptedSampler([0.0])
        producer = make_producer(FakePoster(), sampler=sampler, dedupe_window_sec=0)
        producer.observe("cam-1", "", [det("bag", 0.10)], T0)   # below band
        producer.observe("cam-1", "", [det("bag", 0.50)], T0)   # in band
        self.assertEqual(sampler.calls, 0)
        producer.observe("cam-1", "", [det("bag", 0.90)], T0)   # confident: one flip
        self.assertEqual(sampler.calls, 1)

    def test_per_class_band_override(self):
        poster = FakePoster()
        producer = make_producer(
            poster,
            band=(0.35, 0.65),
            class_bands={"carton_damaged": (0.55, 0.85)},
            dedupe_window_sec=0,
        )
        # 0.50 is inside the default band but below this class's band.
        self.assertEqual(producer.observe("cam-1", "", [det("carton_damaged", 0.50)], T0), 0)
        # 0.70 is above the default band but inside this class's band.
        self.assertEqual(producer.observe("cam-1", "", [det("carton_damaged", 0.70)], T0), 1)
        self.assertEqual(poster.items[0].reason, "low_confidence")
        # Other classes keep the default band.
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.50)], T0), 1)

    def test_nan_and_blank_detections_skipped(self):
        poster = FakePoster()
        producer = make_producer(poster)
        queued = producer.observe(
            "cam-1", "",
            [det("bag", float("nan")), det("", 0.5), det("bag", 0.5)],
            T0,
        )
        self.assertEqual(queued, 1)
        self.assertEqual(poster.items[0].predicted_class, "bag")


class SpotCheckTests(unittest.TestCase):
    def test_scripted_sampling_pattern(self):
        poster = FakePoster()
        sampler = ScriptedSampler([0.004, 0.5, 0.009])
        producer = make_producer(poster, sampler=sampler, spot_check_rate=0.01, dedupe_window_sec=0)
        dets = [det("bag", 0.90), det("carton_intact", 0.95), det("person", 0.80)]
        self.assertEqual(producer.observe("cam-1", "", dets, T0), 2)
        self.assertEqual([i.predicted_class for i in poster.items], ["bag", "person"])
        self.assertTrue(all(i.reason == "spot_check" for i in poster.items))

    def test_rate_zero_never_samples_and_never_flips(self):
        sampler = ScriptedSampler([0.0])
        producer = make_producer(FakePoster(), sampler=sampler, spot_check_rate=0.0)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.99)], T0), 0)
        self.assertEqual(sampler.calls, 0)

    def test_rate_one_samples_every_confident_detection(self):
        poster = FakePoster()
        producer = make_producer(poster, spot_check_rate=1.0, dedupe_window_sec=0)
        dets = [det("bag", 0.65), det("bag", 0.80), det("bag", 1.0)]
        self.assertEqual(producer.observe("cam-1", "", dets, T0), 3)

    def test_seeded_sampling_is_deterministic(self):
        def run():
            poster = FakePoster()
            producer = make_producer(
                poster,
                sampler=random.Random(20261208).random,
                spot_check_rate=0.5,
                dedupe_window_sec=0,
            )
            dets = [det(f"class-{i % 3}", 0.90) for i in range(40)]
            producer.observe("cam-1", "", dets, T0)
            return [(i.predicted_class, i.reason) for i in poster.items]

        self.assertEqual(run(), run())
        self.assertTrue(0 < len(run()) < 40)  # the coin actually decided both ways


class DedupeTests(unittest.TestCase):
    def test_same_camera_class_within_window_suppressed(self):
        poster = FakePoster()
        producer = make_producer(poster, dedupe_window_sec=300)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0), 1)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0 + timedelta(seconds=299)), 0)
        # The window edge itself is outside the window: queued again.
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0 + timedelta(seconds=300)), 1)
        self.assertEqual(len(poster.items), 2)

    def test_dedupe_key_is_camera_and_class(self):
        producer = make_producer(FakePoster(), dedupe_window_sec=300)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0), 1)
        self.assertEqual(producer.observe("cam-1", "", [det("carton_intact", 0.5)], T0), 1)  # other class
        self.assertEqual(producer.observe("cam-2", "", [det("bag", 0.5)], T0), 1)           # other camera

    def test_dedupe_shared_across_reasons(self):
        sampler = ScriptedSampler([0.0])
        producer = make_producer(FakePoster(), sampler=sampler, dedupe_window_sec=300)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0), 1)   # low_confidence
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.95)], T0), 0)  # spot-check suppressed

    def test_rejected_submit_does_not_dedupe(self):
        poster = FakePoster(accept=False)
        producer = make_producer(poster, dedupe_window_sec=300)
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0), 0)
        poster.accept = True
        self.assertEqual(producer.observe("cam-1", "", [det("bag", 0.5)], T0), 1)

    def test_two_same_class_detections_in_one_frame_queue_once(self):
        producer = make_producer(FakePoster(), dedupe_window_sec=300)
        dets = [det("bag", 0.50), det("bag", 0.55)]
        self.assertEqual(producer.observe("cam-1", "", dets, T0), 1)


class DedupePruneTests(unittest.TestCase):
    def test_dedupe_answers_survive_the_prune_threshold(self):
        # More distinct (camera, class) pairs than the prune cap, all
        # still inside the window: expiry cannot shrink the map, and
        # the dedupe answers must be exactly as if no sweep existed.
        from worker.learning.review_producer import _MAX_DEDUPE_KEYS

        poster = FakePoster()
        producer = make_producer(poster, dedupe_window_sec=300)
        total = _MAX_DEDUPE_KEYS + 5
        for i in range(total):
            self.assertEqual(producer.observe(f"cam-{i}", "", [det("bag", 0.5)], T0), 1)
        # Nothing fresh was dropped by the sweep.
        self.assertEqual(len(producer._last_queued), total)
        # The oldest key is still inside its window: deduped.
        self.assertEqual(producer.observe("cam-0", "", [det("bag", 0.5)], T0 + timedelta(seconds=299)), 0)
        # Past the window it queues again.
        self.assertEqual(producer.observe("cam-0", "", [det("bag", 0.5)], T0 + timedelta(seconds=300)), 1)


class ItemContentTests(unittest.TestCase):
    def test_candidates_are_the_models_other_labels(self):
        poster = FakePoster()
        producer = make_producer(poster)
        producer.observe("cam-1", "Packing 2", [det("carton_intact", 0.5)], T0)
        item = poster.items[0]
        self.assertEqual(item.candidate_classes, ["person", "carton_damaged", "bag"])
        self.assertEqual(item.camera_id, "cam-1")
        self.assertEqual(item.camera_name, "Packing 2")
        self.assertEqual(item.detected_at, T0)
        self.assertTrue(item.id)

    def test_snapshot_attached_from_saver(self):
        poster = FakePoster()
        producer = make_producer(poster)
        seen = []

        def saver(item_id, detection):
            seen.append((item_id, detection.label))
            return f"site-x/2026/12/08/{item_id}.jpg"

        producer.observe("cam-1", "", [det("bag", 0.5)], T0, save_snapshot=saver)
        item = poster.items[0]
        self.assertEqual(item.snapshot_path, f"site-x/2026/12/08/{item.id}.jpg")
        self.assertEqual(seen, [(item.id, "bag")])

    def test_saver_failure_queues_without_snapshot(self):
        poster = FakePoster()
        producer = make_producer(poster)

        def saver(item_id, detection):
            raise OSError("disk full")

        queued = producer.observe("cam-1", "", [det("bag", 0.5)], T0, save_snapshot=saver)
        self.assertEqual(queued, 1)
        self.assertEqual(poster.items[0].snapshot_path, "")

    def test_saver_not_called_for_unselected_or_deduped(self):
        calls = []
        producer = make_producer(FakePoster(), dedupe_window_sec=300)
        saver = lambda item_id, d: calls.append(item_id) or "x.jpg"
        producer.observe("cam-1", "", [det("bag", 0.10)], T0, save_snapshot=saver)  # below band
        producer.observe("cam-1", "", [det("bag", 0.50)], T0, save_snapshot=saver)  # queued
        producer.observe("cam-1", "", [det("bag", 0.50)], T0, save_snapshot=saver)  # deduped
        self.assertEqual(len(calls), 1)


class DisabledTests(unittest.TestCase):
    def test_disabled_producer_is_a_no_op(self):
        poster = FakePoster()
        calls = []
        producer = make_producer(poster, enabled=False)
        queued = producer.observe(
            "cam-1", "", [det("bag", 0.5), det("bag", 0.99)], T0,
            save_snapshot=lambda i, d: calls.append(i) or "x.jpg",
        )
        self.assertEqual(queued, 0)
        self.assertEqual(poster.items, [])
        self.assertEqual(calls, [])

    def test_invalid_constructor_values_raise(self):
        with self.assertRaises(ValueError):
            LearningReviewProducer(FakePoster(), band=(0.65, 0.35))
        with self.assertRaises(ValueError):
            LearningReviewProducer(FakePoster(), spot_check_rate=1.5)
        with self.assertRaises(ValueError):
            LearningReviewProducer(FakePoster(), dedupe_window_sec=-1)


class ParseClassBandsTests(unittest.TestCase):
    def test_list_and_object_forms(self):
        bands = parse_class_bands('{"bag": [0.3, 0.6], "carton_damaged": {"low": 0.55, "high": 0.85}}')
        self.assertEqual(bands, {"bag": (0.3, 0.6), "carton_damaged": (0.55, 0.85)})

    def test_malformed_entries_skipped_not_fatal(self):
        bands = parse_class_bands(
            '{"ok": [0.3, 0.6], "reversed": [0.7, 0.4], "wide": [-0.1, 0.5],'
            ' "short": [0.5], "text": "high", "num": 3}'
        )
        self.assertEqual(bands, {"ok": (0.3, 0.6)})

    def test_broken_json_and_empty(self):
        self.assertEqual(parse_class_bands(""), {})
        self.assertEqual(parse_class_bands("{not json"), {})
        self.assertEqual(parse_class_bands('["bag"]'), {})


class ProducerFromConfigTests(unittest.TestCase):
    def config(self, **overrides):
        values = dict(
            learning_review_enabled=True,
            learning_band_low=0.40,
            learning_band_high=0.70,
            learning_class_bands_json='{"bag": [0.3, 0.6]}',
            learning_spot_check_rate=0.02,
            learning_dedupe_window_sec=120.0,
        )
        values.update(overrides)
        return SimpleNamespace(**values)

    def test_factory_reads_config(self):
        poster = FakePoster()
        producer = producer_from_config(self.config(), labels=LABELS, poster=poster)
        self.assertTrue(producer.enabled)
        self.assertEqual(producer.band_for("bag"), (0.3, 0.6))
        self.assertEqual(producer.band_for("person"), (0.40, 0.70))

    def test_factory_defaults_when_fields_missing(self):
        producer = producer_from_config(SimpleNamespace(), labels=LABELS, poster=FakePoster())
        self.assertFalse(producer.enabled)  # the flag defaults off
        self.assertEqual(producer.band_for("bag"), (0.35, 0.65))

    def test_invalid_config_band_disables_instead_of_raising(self):
        producer = producer_from_config(
            self.config(learning_band_low=0.80, learning_band_high=0.70),
            labels=LABELS, poster=FakePoster(),
        )
        self.assertFalse(producer.enabled)


if __name__ == "__main__":
    unittest.main()
