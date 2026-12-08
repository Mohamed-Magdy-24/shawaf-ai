"""Select detections for the governed self-learning review queue.

Design doc s.6: the loop learns from mistakes AND from confirmed
successes. Two kinds of detection are worth thirty seconds of a
supervisor's time:

- **low_confidence** — inferences inside the uncertain band: the model
  produced a detection but was not sure, so the inference is not trusted
  either way until a human looks at it.
- **spot_check** — a random sample (design doc: 1%) of high-confidence
  inferences, so correct behaviour is reinforced too and the feedback
  pool is not made only of failures.

This module is the selection half. It consumes the detector's finalized
output for one camera (the same list ``CameraPipeline._detect`` feeds
the production counter), picks the detections above, attaches the saved
evidence snapshot's relative path and the model's other labels as
correction candidates, deduplicates against recently queued items, and
hands each item to the delivery boundary
(:class:`worker.learning.review_poster.LearningReviewPoster`). The
backend schema it feeds is ``learning_review_items`` (migration 00034);
the delivery contract is documented in the poster's module docstring
and NOTES.md.

Discipline, mirrored from the counting integration:

- **Configuration only.** The band edges, per-class band overrides, the
  spot-check rate and the dedupe window all come from ``WorkerConfig``;
  nothing is hardcoded per class or camera. The whole feature is
  switched by ``LEARNING_REVIEW_ENABLED`` and is OFF by default.
- **Fail off, never sideways.** Malformed configuration disables the
  feature (logged), a broken snapshot saver costs the item its snapshot
  but not its place in the queue, and nothing in here raises into the
  frame loop.
- **Dedupe before cost.** A (camera, class) pair that was queued inside
  the dedupe window is not re-queued and does not re-save a snapshot:
  the tray is for distinct detections, not for every frame of one
  uncertain object.
"""

import json
import logging
import math
import random
import uuid
from dataclasses import dataclass, field
from datetime import datetime
from typing import Callable, Dict, List, Optional, Sequence, Tuple

log = logging.getLogger(__name__)

#: Reason strings, identical to migration 00034's CHECK and ports.ReviewReason*.
REASON_LOW_CONFIDENCE = "low_confidence"
REASON_SPOT_CHECK = "spot_check"

#: Default uncertain band. The design doc fixes the band's existence and
#: the 1% spot-check rate, not the band's edges; [0.35, 0.65] centres the
#: band on the worker's default detector threshold (0.50), and every
#: edge is configuration, per class when a class needs its own.
DEFAULT_BAND = (0.35, 0.65)

#: The design doc's spot-check rate: "the system samples 1% for review".
DEFAULT_SPOT_CHECK_RATE = 0.01

#: How long a (camera, class) pair stays deduplicated after a queueing.
DEFAULT_DEDUPE_WINDOW_SEC = 300.0

_MAX_DEDUPE_KEYS = 4096


@dataclass
class ReviewItem:
    """One detection selected for operator review.

    Field-for-field the ``learning_review_items`` row the backend will
    store (migration 00034), minus the site id — that is the poster's
    identity, added when the payload is built, like every other edge
    reporter. ``snapshot_path`` is the evidence-root-relative path
    (``<site_id>/<yyyy>/<mm>/<dd>/<id>.jpg``), or "" when no frame could
    be saved; ``candidate_classes`` are the model's other labels, the
    choices a "corrected" verdict may pick from (the decision handler
    validates against this list when it is non-empty).
    """

    id: str
    camera_id: str
    camera_name: str
    predicted_class: str
    confidence: float
    reason: str
    snapshot_path: str = ""
    candidate_classes: List[str] = field(default_factory=list)
    detected_at: Optional[datetime] = None


def _valid_band(low: object, high: object) -> Optional[Tuple[float, float]]:
    try:
        lo, hi = float(low), float(high)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        return None
    if not (math.isfinite(lo) and math.isfinite(hi)) or not 0.0 <= lo < hi <= 1.0:
        return None
    return (lo, hi)


def parse_class_bands(text: str) -> Dict[str, Tuple[float, float]]:
    """Parse LEARNING_CLASS_BANDS_JSON into {label: (low, high)}.

    Accepted per entry: ``[low, high]`` or ``{"low": x, "high": y}``.
    Malformed entries are logged and skipped — a deployment with one bad
    entry keeps the rest, and broken JSON disables the overrides, never
    the feature (the parse_production_lines discipline).
    """
    if not text:
        return {}
    try:
        raw = json.loads(text)
    except (ValueError, TypeError) as exc:
        log.warning("LEARNING_CLASS_BANDS_JSON ignored: not valid JSON: %s", exc)
        return {}
    if not isinstance(raw, dict):
        log.warning("LEARNING_CLASS_BANDS_JSON ignored: top level is not an object")
        return {}
    bands: Dict[str, Tuple[float, float]] = {}
    for label, entry in raw.items():
        if not isinstance(label, str) or not label or len(label) > 100:
            log.warning("learning class band ignored: invalid label %r", label)
            continue
        if isinstance(entry, dict):
            pair = _valid_band(entry.get("low"), entry.get("high"))
        elif isinstance(entry, (list, tuple)) and len(entry) == 2:
            pair = _valid_band(entry[0], entry[1])
        else:
            pair = None
        if pair is None:
            log.warning("learning class band ignored for %r: not a [low, high] band within [0, 1]: %r", label, entry)
            continue
        bands[label] = pair
    return bands


class LearningReviewProducer:
    """Per-worker selection engine for the review queue.

    One instance per worker (built by the supervisor), shared by every
    camera pipeline — dedupe state is keyed by camera, so sharing is
    what makes the window mean the same thing on every camera. ``poster``
    is the delivery boundary (anything with ``submit(item) -> bool`` and
    ``flush()``); ``sampler`` is the spot-check coin, injectable so tests
    are deterministic — in production it is a ``random.Random`` draw.
    """

    def __init__(
        self,
        poster,
        enabled: bool = False,
        band: Tuple[float, float] = DEFAULT_BAND,
        class_bands: Optional[Dict[str, Tuple[float, float]]] = None,
        spot_check_rate: float = DEFAULT_SPOT_CHECK_RATE,
        dedupe_window_sec: float = DEFAULT_DEDUPE_WINDOW_SEC,
        labels: Sequence[str] = (),
        sampler: Optional[Callable[[], float]] = None,
    ) -> None:
        parsed = _valid_band(band[0], band[1])
        if parsed is None:
            raise ValueError(f"invalid default band {band!r}: need 0 <= low < high <= 1")
        if not 0.0 <= float(spot_check_rate) <= 1.0:
            raise ValueError(f"spot_check_rate must be within [0, 1], got {spot_check_rate!r}")
        if float(dedupe_window_sec) < 0:
            raise ValueError(f"dedupe_window_sec must be >= 0, got {dedupe_window_sec!r}")
        self._poster = poster
        self._enabled = bool(enabled)
        self._band = parsed
        self._class_bands = dict(class_bands or {})
        self._spot_rate = float(spot_check_rate)
        self._dedupe_window = float(dedupe_window_sec)
        self._labels = [str(l) for l in labels or ()]
        self._sampler = sampler if sampler is not None else random.Random().random
        self._last_queued: Dict[Tuple[str, str], datetime] = {}
        # The map size at which the next expiry sweep runs. Starts at
        # the cap; a sweep that cannot shrink the map (every key still
        # inside its window) raises it, so the sweep stays amortised
        # instead of rebuilding the whole map on every frame.
        self._prune_threshold = _MAX_DEDUPE_KEYS

    # -- state ----------------------------------------------------------------

    @property
    def enabled(self) -> bool:
        return self._enabled

    def band_for(self, label: str) -> Tuple[float, float]:
        """The uncertain band for one class: its override, else the default."""
        return self._class_bands.get(label, self._band)

    def candidates_for(self, predicted_class: str) -> List[str]:
        """The model's other labels — the correction choices for this item."""
        return [l for l in self._labels if l != predicted_class][:128]

    # -- selection --------------------------------------------------------------

    def _reason_for(self, label: str, confidence: float) -> Optional[str]:
        low, high = self.band_for(label)
        if low <= confidence < high:
            return REASON_LOW_CONFIDENCE
        if confidence >= high and self._spot_rate > 0.0:
            # The spot-check coin is only flipped for confident detections,
            # so a stubbed sampler in tests sees exactly those draws.
            if self._sampler() < self._spot_rate:
                return REASON_SPOT_CHECK
        return None

    def _deduped(self, key: Tuple[str, str], wall_now: datetime) -> bool:
        last = self._last_queued.get(key)
        return last is not None and (wall_now - last).total_seconds() < self._dedupe_window

    def _prune_dedupe(self, wall_now: datetime) -> None:
        # Dropping an expired entry never changes a _deduped answer —
        # an entry outside its window already reads as absent — so the
        # sweep is pure memory hygiene and may be deferred freely. When
        # every key is still inside its window (more distinct
        # (camera, class) pairs than the cap: a few hundred cameras
        # times the class list), expiry alone cannot shrink the map;
        # the threshold then grows by another cap so observe() does not
        # pay an O(n) rebuild on every frame for zero effect.
        if len(self._last_queued) <= self._prune_threshold:
            return
        self._last_queued = {
            k: v for k, v in self._last_queued.items()
            if (wall_now - v).total_seconds() < self._dedupe_window
        }
        if len(self._last_queued) > _MAX_DEDUPE_KEYS:
            self._prune_threshold = len(self._last_queued) + _MAX_DEDUPE_KEYS
        else:
            self._prune_threshold = _MAX_DEDUPE_KEYS

    def observe(
        self,
        camera_id: str,
        camera_name: str,
        detections,
        wall_now: datetime,
        save_snapshot: Optional[Callable[[str, object], str]] = None,
    ) -> int:
        """Consider one frame's finalized detections; queue the selected.

        ``detections`` are the detector's objects (anything with
        ``label`` and ``confidence`` attributes — the worker's
        ``Detection``). ``save_snapshot(item_id, detection)`` persists
        the frame and returns its evidence-root-relative path; it is
        called only for detections that are actually queued, and its
        failure costs the item its snapshot, never its queue place.
        Returns how many items were handed to the poster. Never raises.
        """
        if not self._enabled or not detections:
            return 0
        self._prune_dedupe(wall_now)
        queued = 0
        for det in detections:
            try:
                label = str(getattr(det, "label", "") or "")
                confidence = float(getattr(det, "confidence", float("nan")))
            except Exception:
                continue
            if not label or not math.isfinite(confidence):
                continue
            reason = self._reason_for(label, confidence)
            if reason is None:
                continue
            key = (camera_id, label)
            if self._deduped(key, wall_now):
                continue
            item = ReviewItem(
                id=str(uuid.uuid4()),
                camera_id=camera_id,
                camera_name=camera_name,
                predicted_class=label,
                confidence=confidence,
                reason=reason,
                candidate_classes=self.candidates_for(label),
                detected_at=wall_now,
            )
            if save_snapshot is not None:
                try:
                    item.snapshot_path = save_snapshot(item.id, det) or ""
                except Exception as exc:
                    log.warning("review snapshot for item %s failed, queueing without one: %s", item.id, exc)
                    item.snapshot_path = ""
            try:
                accepted = self._poster.submit(item)
            except Exception as exc:  # a poster must not raise, but the loop is not its hostage
                log.error("learning review poster raised on item %s: %s", item.id, exc)
                accepted = False
            if accepted:
                self._last_queued[key] = wall_now
                queued += 1
        return queued

    def flush(self) -> None:
        """Best-effort delivery attempt (worker shutdown). Never raises."""
        try:
            self._poster.flush()
        except Exception as exc:
            log.error("learning review flush failed: %s", exc)


def producer_from_config(config, labels: Sequence[str] = (), poster=None, sampler=None) -> LearningReviewProducer:
    """Build the producer from a WorkerConfig — the supervisor's wiring.

    Every value comes from the config (env-backed); invalid values
    disable the feature with a logged reason rather than raising into
    worker startup (fail off, never sideways). ``labels`` are the
    detector's class names, used as correction candidates. ``poster``
    defaults to the config-built delivery boundary.
    """
    if poster is None:
        from worker.learning.review_poster import poster_from_config

        poster = poster_from_config(config)
    enabled = bool(getattr(config, "learning_review_enabled", False))
    band = _valid_band(
        getattr(config, "learning_band_low", DEFAULT_BAND[0]),
        getattr(config, "learning_band_high", DEFAULT_BAND[1]),
    )
    if band is None:
        log.warning(
            "learning review disabled: invalid band [%r, %r] in config",
            getattr(config, "learning_band_low", None),
            getattr(config, "learning_band_high", None),
        )
        enabled = False
        band = DEFAULT_BAND
    rate = getattr(config, "learning_spot_check_rate", DEFAULT_SPOT_CHECK_RATE)
    if not isinstance(rate, (int, float)) or isinstance(rate, bool) or not 0.0 <= float(rate) <= 1.0:
        log.warning("learning review disabled: invalid spot-check rate %r in config", rate)
        enabled = False
        rate = DEFAULT_SPOT_CHECK_RATE
    window = getattr(config, "learning_dedupe_window_sec", DEFAULT_DEDUPE_WINDOW_SEC)
    if not isinstance(window, (int, float)) or isinstance(window, bool) or float(window) < 0:
        log.warning("learning review disabled: invalid dedupe window %r in config", window)
        enabled = False
        window = DEFAULT_DEDUPE_WINDOW_SEC
    return LearningReviewProducer(
        poster,
        enabled=enabled,
        band=band,
        class_bands=parse_class_bands(getattr(config, "learning_class_bands_json", "") or ""),
        spot_check_rate=float(rate),
        dedupe_window_sec=float(window),
        labels=labels,
        sampler=sampler,
    )
