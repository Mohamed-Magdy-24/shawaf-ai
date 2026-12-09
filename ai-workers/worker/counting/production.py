"""Drive the counting core from the live pipeline: lines, windows, delivery.

This module is the integration layer the counting core's NOTES prescribed:

1. A per-camera :class:`CameraProductionCounter` owns the ``LineCounter``s
   for the production count points that camera watches and feeds them from
   the detector output, exactly the way ``GateCounter`` is fed foot points
   in ``CameraPipeline._publish_overlay`` — except the tracked objects are
   production items (cakes, bags, cartons), so the counter runs its own
   ``IoUTracker`` over just those detections and never touches the people
   tracker.
2. A per-worker :class:`ProductionWindows` owns the accounting window: on a
   configurable cadence it assembles a ``ProductionSnapshot`` from every
   camera counter, reconciles it locally for the log, and hands it to the
   ``ProductionSnapshotPoster``.

Count points (design doc, section 4): P1 raw output (``raw_cakes``), the
raw-stage reject stream (``raw_rejects``), P2 packing output (``bags``), the
packing reject stream (``packing_rejects``), P3 carton sealing
(``cartons_sealed``). Which camera watches which point, and where its line
sits, is configuration only (``PRODUCTION_LINES_JSON`` on ``WorkerConfig``)
— a deployment with no lines configured has this whole module switched
off, and no geometry is ever invented here.

Reset semantics (the window-closing contract with the poster):

- ``poster.submit(...)`` returning True means the poster has taken custody
  of the window: it is queued in memory and retried until edged
  acknowledges it, and a re-report of the same window replaces the stored
  one server-side, so custody transfer can never double-count. Only then
  are the counters reset and the window start advanced.
- ``submit(...)`` returning False (poster validation refused the report)
  leaves the counters and the window start untouched: the window widens
  and the close is retried on the next poll, so a refused window is never
  silently dropped and its counts are never split across two windows.
- A poster that is not configured at all (no edged HTTP address / token /
  site yet) cannot take custody of anything; windows then close locally —
  the figures are logged and the counters reset — so a deployment running
  without ingestion still gets bounded memory and a production log, the
  same drop-quietly discipline as the worker's other reporters.

Only counts leave this module: no track ids, no identity, no images.
"""

import json
import logging
import math
import threading
from dataclasses import dataclass
from datetime import datetime
from typing import Dict, List, Optional, Tuple

from worker.counting.line_counter import LineCounter
from worker.counting.reconcile import ProductionSnapshot, Reconciler
from worker.iou_tracker import IoUTracker

log = logging.getLogger(__name__)

#: The five measured streams of a production snapshot, in snapshot order.
ROLES = ("raw_cakes", "raw_rejects", "bags", "packing_rejects", "cartons_sealed")

#: Detector labels each role counts when a line does not name its own.
#: These are the counting core's classes (line_counter.COUNTED_CLASSES);
#: a deployment whose model emits different labels names them per line.
DEFAULT_CLASSES: Dict[str, Tuple[str, ...]] = {
    "raw_cakes": ("raw_cake",),
    "raw_rejects": ("raw_cake",),
    "bags": ("bag",),
    "packing_rejects": ("bag",),
    "cartons_sealed": ("carton",),
}


@dataclass(frozen=True)
class ProductionLineSpec:
    """One configured counting line: a role, a line, the labels it counts.

    ``line`` is ((ax, ay), (bx, by)) in normalised image coordinates
    (0..1), directed so the production flow crosses negative -> positive
    (the LineCounter's FORWARD). Distances (``deadband``, ``max_jump``)
    are in those same normalised units and default to the gate counter's
    scale.

    ``point_id`` optionally names the physical count point this line
    watches, in the vocabulary of the swarm topology
    (``SWARM_TOPOLOGY_JSON`` conveyor links): two cameras watching the
    same point name it identically, which is what lets the swarm
    coordinator deduplicate their crossings. Unset (the default) means
    the line takes no part in swarm dedup.
    """

    role: str
    line: Tuple[Tuple[float, float], Tuple[float, float]]
    classes: Tuple[str, ...]
    deadband: float = 0.02
    max_jump: float = 0.35
    point_id: Optional[str] = None


def _parse_spec(entry: object) -> Optional[ProductionLineSpec]:
    """One line entry of PRODUCTION_LINES_JSON, or None when invalid."""
    if not isinstance(entry, dict):
        log.warning("production line ignored: not an object: %r", entry)
        return None
    role = entry.get("role")
    if role not in ROLES:
        log.warning("production line ignored: unknown role %r", role)
        return None
    line = entry.get("line")
    if (
        not isinstance(line, (list, tuple))
        or len(line) != 4
        or not all(isinstance(v, (int, float)) and 0.0 <= float(v) <= 1.0 for v in line)
    ):
        log.warning("production line for role %s ignored: line must be [x1, y1, x2, y2] within 0..1", role)
        return None
    a = (float(line[0]), float(line[1]))
    b = (float(line[2]), float(line[3]))
    if a == b:
        log.warning("production line for role %s ignored: endpoints must differ", role)
        return None
    classes = entry.get("classes") or DEFAULT_CLASSES[role]
    if (
        not isinstance(classes, (list, tuple))
        or not classes
        or not all(isinstance(c, str) and c for c in classes)
    ):
        log.warning("production line for role %s ignored: classes must be a non-empty list of labels", role)
        return None
    try:
        deadband = float(entry.get("deadband", 0.02))
        max_jump = float(entry.get("max_jump", 0.35))
    except (TypeError, ValueError):
        log.warning("production line for role %s ignored: deadband/max_jump must be numbers", role)
        return None
    # JSON carries NaN/Infinity literals (Python's decoder accepts them) and
    # NaN fails every range comparison below, so finiteness is checked
    # explicitly: a non-finite tuning value must disable the line, never
    # reach the LineCounter, where it would silently corrupt its counting.
    if not math.isfinite(deadband) or not math.isfinite(max_jump) or deadband < 0 or max_jump <= 0:
        log.warning("production line for role %s ignored: deadband/max_jump must be finite, deadband >= 0 and max_jump > 0", role)
        return None
    if deadband > 0.25 or max_jump > 2.0:
        # Coordinates are normalised to 0..1: a deadband approaching the
        # frame size can never commit a side, so the line would silently
        # count zero forever, and a max_jump beyond the frame diagonal only
        # disables teleport rejection. Both are configuration errors, not
        # tuning, and disable the line like any other bad value.
        log.warning("production line for role %s ignored: deadband/max_jump outside the usable range (deadband <= 0.25, max_jump <= 2.0)", role)
        return None
    point = entry.get("point")
    if point is not None and not (isinstance(point, str) and point.strip()):
        # A point name that cannot be matched against the topology is a
        # configuration error on that key only: the line still counts
        # (its totals are the fallback figure), it just takes no part
        # in swarm dedup.
        log.warning("production line for role %s: point must be a non-empty string: %r; swarm dedup off for this line", role, point)
        point = None
    return ProductionLineSpec(
        role=role,
        line=(a, b),
        classes=tuple(str(c).lower() for c in classes),
        deadband=deadband,
        max_jump=max_jump,
        point_id=point,
    )


#: The production window cadence used when the configured one is unusable.
DEFAULT_WINDOW_SEC = 3600.0

#: The shortest cadence honoured: below this a window would close (and be
#: posted) on essentially every frame, flooding edged with snapshots the
#: backend accepts. A smaller configured value falls back to the default.
MIN_WINDOW_SEC = 5.0


def parse_window_sec(raw: object) -> float:
    """The production window cadence in seconds (PRODUCTION_WINDOW_SEC).

    Anything that is not a positive finite number falls back to the
    one-hour default with a logged warning. The cadence is operator
    configuration, and a typo must degrade counting to the default
    cadence — never crash the worker at startup (ProductionWindows
    refuses a non-positive window, and the supervisor builds it
    unguarded) and never silently stop windows from closing (a NaN
    cadence compares false against every elapsed time).
    """
    try:
        value = float(raw)  # type: ignore[arg-type]
    except (TypeError, ValueError):
        value = math.nan
    if not math.isfinite(value) or value < MIN_WINDOW_SEC:
        log.warning(
            "production window cadence %r is not a usable positive number (>= %.0f s); using %.0f s",
            raw, MIN_WINDOW_SEC, DEFAULT_WINDOW_SEC,
        )
        return DEFAULT_WINDOW_SEC
    return value


def parse_production_lines(raw: object) -> Dict[str, List[ProductionLineSpec]]:
    """Parse the PRODUCTION_LINES_JSON config value.

    Shape: ``{"<camera_id>": [{"role": "raw_cakes", "line": [x1, y1, x2,
    y2], "classes": ["raw_cake"], "deadband": 0.02, "max_jump": 0.35,
    "point": "P1"}, ...]}`` — only ``role`` and ``line`` are required per
    entry; ``point`` optionally names the swarm count point the line
    watches (see ProductionLineSpec). Accepts the raw JSON string from
    the environment or an already-decoded dict.
    Anything malformed yields fewer (or no) lines and a logged warning:
    production counting fails OFF, never sideways.
    """
    if not raw:
        return {}
    data = raw
    if isinstance(raw, str):
        try:
            data = json.loads(raw)
        except ValueError as exc:
            log.warning("PRODUCTION_LINES_JSON is not valid JSON (%s); production counting disabled", exc)
            return {}
    if not isinstance(data, dict):
        log.warning("PRODUCTION_LINES_JSON must map camera ids to line lists; production counting disabled")
        return {}
    out: Dict[str, List[ProductionLineSpec]] = {}
    for camera_id, entries in data.items():
        if not isinstance(entries, list):
            log.warning("production lines for camera %s ignored: not a list", camera_id)
            continue
        specs = [spec for spec in (_parse_spec(e) for e in entries) if spec is not None]
        if specs:
            out[str(camera_id)] = specs
    return out


class CameraProductionCounter:
    """The LineCounters of one camera, fed from its detector output.

    Mirrors the GateCounter feeding pattern (normalised foot points, one
    update per detected frame) with a dedicated item tracker: the people
    tracker and its ids are never touched, and item ids live and die
    inside this counter.
    """

    def __init__(self, specs: List[ProductionLineSpec], on_crossing=None) -> None:
        self._entries = [
            (spec, LineCounter(spec.line, deadband=spec.deadband, max_jump=spec.max_jump))
            for spec in specs
        ]
        # Optional observer for counted crossings: called as
        # on_crossing(spec, crossing_event) for every crossing the lines
        # count (the swarm bridge is the production consumer). Counting
        # never depends on it — a failing observer is logged, not felt.
        self._on_crossing = on_crossing
        self._classes = {c for spec in specs for c in spec.classes}
        self._tracker = IoUTracker()
        self._lock = threading.Lock()
        #: Roles whose net went negative and were clamped to zero at
        #: assembly time (more items crossed back than forth — rework
        #: being carried off the line). Surfaced so the assembler can log
        #: it instead of the clamp passing silently.
        self.clamped_roles: set = set()

    @property
    def classes(self) -> set:
        return set(self._classes)

    def update(self, now: float, detections: list, width: int, height: int) -> None:
        """Advance one detected frame. ``detections`` are the detector's
        boxes for this camera (pixel coordinates); only the configured
        item labels are tracked and counted."""
        if width <= 0 or height <= 0:
            return
        # Lower each label and compute each foot point once per frame:
        # the per-line fan-out below used to redo both for every line a
        # detection matched, multiplying string and float work by the
        # number of configured lines on every detected frame.
        prepared = []
        for d in detections:
            label = str(d.label).lower()
            if label in self._classes:
                prepared.append((d, label, ((d.x1 + d.x2) / 2.0 / width, d.y2 / height)))
        items = [d for d, _, _ in prepared]
        with self._lock:
            self._tracker.update(items)
            for spec, counter in self._entries:
                tracks = {
                    int(d.track_id): (label, point)
                    for d, label, point in prepared
                    if label in spec.classes
                }
                crossings = counter.update(now, tracks)
                if crossings and self._on_crossing is not None:
                    for crossing in crossings:
                        try:
                            self._on_crossing(spec, crossing)
                        except Exception as exc:  # an observer must never break counting
                            log.error("production crossing observer failed: %s", exc)

    def totals(self) -> Dict[str, int]:
        """Net crossings per role since the last reset (never negative)."""
        out: Dict[str, int] = {}
        with self._lock:
            for spec, counter in self._entries:
                counts = counter.totals()
                net = sum(counts.get(c, {}).get("net", 0) for c in spec.classes)
                if net < 0:
                    self.clamped_roles.add(spec.role)
                    net = 0
                out[spec.role] = out.get(spec.role, 0) + net
        return out

    def reset(self) -> None:
        with self._lock:
            for _, counter in self._entries:
                counter.reset()
            self._tracker = IoUTracker()
            self.clamped_roles.clear()


class ProductionWindows:
    """Assembles and hands off production snapshots on a cadence.

    One instance per worker (built by the supervisor), shared by every
    camera pipeline: pipelines feed their own counter and poll this
    object per frame; the first poll past the cadence closes the window
    under a lock, so exactly one close happens per window however many
    cameras are running.
    """

    def __init__(
        self,
        poster,
        lines_by_camera: Dict[str, List[ProductionLineSpec]],
        window_sec: float = 3600.0,
        reconciler: Optional[Reconciler] = None,
        crossing_listener=None,
        carton_counts=None,
    ) -> None:
        if window_sec <= 0:
            raise ValueError("window_sec must be > 0")
        self.poster = poster
        self.window_sec = float(window_sec)
        self._specs = dict(lines_by_camera or {})
        self._reconciler = reconciler or Reconciler()
        # Swarm adoption seams (both optional; None = behaviour exactly
        # as before). crossing_listener is called as
        # crossing_listener(camera_id, spec, crossing) for every counted
        # crossing. carton_counts is the coordinator bridge's two-phase
        # protocol: cartons_for_window() supplies the deduplicated
        # cartons_sealed figure at assembly time, and commit_window()
        # is called only once the window has been handed off — the same
        # custody moment at which the line counters reset — so a poster
        # refusal keeps the swarm figures in the widened window too.
        self._crossing_listener = crossing_listener
        self._carton_counts = carton_counts
        self._counters: Dict[str, CameraProductionCounter] = {}
        self._lock = threading.Lock()
        self._window_start_mono: Optional[float] = None
        self._window_start_wall: Optional[datetime] = None

    @property
    def enabled(self) -> bool:
        """True when at least one camera has a counting line configured."""
        return bool(self._specs)

    def counter_for(self, camera_id: str) -> Optional[CameraProductionCounter]:
        """The camera's counter, or None when it watches no count point."""
        specs = self._specs.get(camera_id)
        if not specs:
            return None
        with self._lock:
            counter = self._counters.get(camera_id)
            if counter is None:
                on_crossing = None
                if self._crossing_listener is not None:
                    listener = self._crossing_listener

                    def on_crossing(spec, crossing, _camera_id=camera_id, _listener=listener):
                        _listener(_camera_id, spec, crossing)

                counter = CameraProductionCounter(specs, on_crossing=on_crossing)
                self._counters[camera_id] = counter
            return counter

    # -- window lifecycle ---------------------------------------------------

    def poll(self, now_mono: float, wall_now: datetime) -> Optional[ProductionSnapshot]:
        """Close the current window when the cadence has elapsed.

        Returns the snapshot when a window was closed and handed off (or
        logged locally), else None. Never raises into the frame loop.
        """
        if not self.enabled:
            return None
        with self._lock:
            if self._window_start_mono is None:
                self._window_start_mono = now_mono
                self._window_start_wall = wall_now
                return None
            if now_mono - self._window_start_mono < self.window_sec:
                return None
            return self._close_locked(now_mono, wall_now)

    def close(self, now_mono: float, wall_now: datetime) -> Optional[ProductionSnapshot]:
        """Force-close the open window (worker shutdown)."""
        if not self.enabled:
            return None
        with self._lock:
            if self._window_start_mono is None:
                return None
            return self._close_locked(now_mono, wall_now)

    def _close_locked(self, now_mono: float, wall_now: datetime) -> Optional[ProductionSnapshot]:
        start_wall = self._window_start_wall
        snapshot = self._assemble()
        # Local reconciliation is advisory: the figures are logged with
        # any broken identity, and the backend re-reconciles on read and
        # surfaces the same alerts on the summary — measured counts are
        # posted either way, never dressed up and never suppressed.
        try:
            result = self._reconciler.reconcile(snapshot)
            if result.ok:
                log.info("production window %s..%s closed: %s", start_wall, wall_now, _figures(snapshot))
            else:
                for alert in result.alerts:
                    log.warning("production window %s..%s integrity: %s", start_wall, wall_now, alert.message)
        except Exception as exc:  # reconciliation must never block delivery
            log.error("production window reconciliation failed: %s", exc)

        if self.poster is not None and self.poster.enabled:
            accepted = self.poster.submit(snapshot, start_wall, wall_now)
            if not accepted:
                # The poster refused the report (validation). Keep the
                # counters and the window start: the window widens and
                # the next poll retries the close with everything in it.
                log.error(
                    "production window %s..%s not accepted by the poster; counts kept, window left open",
                    start_wall, wall_now,
                )
                return None
        else:
            log.info(
                "production window %s..%s (no ingestion configured, figures logged only): %s",
                start_wall, wall_now, _figures(snapshot),
            )

        for counter in self._counters.values():
            counter.reset()
        if self._carton_counts is not None:
            # Custody has transferred (or the window closed locally):
            # the swarm figure assembled into this snapshot is now
            # reported, exactly like the counters' reset above.
            try:
                self._carton_counts.commit_window()
            except Exception as exc:  # a failing commit must not wedge the close
                log.error("swarm carton commit failed: %s", exc)
        self._window_start_mono = now_mono
        self._window_start_wall = wall_now
        return snapshot

    def _assemble(self) -> ProductionSnapshot:
        totals: Dict[str, int] = {role: 0 for role in ROLES}
        for camera_id, counter in self._counters.items():
            for role, n in counter.totals().items():
                totals[role] = totals.get(role, 0) + n
        if self._carton_counts is not None:
            # The coordinator's deduplicated figure replaces the raw
            # line-counter sum for cartons_sealed: two cameras watching
            # the same sealing point each counted the same carton, and
            # the snapshot must publish it once. A None from the bridge
            # (coordinator trouble) keeps the counters' figure — a
            # possibly-double count is logged by the bridge, never a
            # silently invented one.
            try:
                deduped = self._carton_counts.cartons_for_window()
            except Exception as exc:
                log.error("swarm carton figure failed: %s", exc)
                deduped = None
            if deduped is not None:
                totals["cartons_sealed"] = int(deduped)
            if counter.clamped_roles:
                log.warning(
                    "camera %s: reverse crossings exceeded forward for %s; clamped to zero",
                    camera_id, ", ".join(sorted(counter.clamped_roles)),
                )
        return ProductionSnapshot(
            raw_cakes=totals["raw_cakes"],
            raw_rejects=totals["raw_rejects"],
            bags=totals["bags"],
            packing_rejects=totals["packing_rejects"],
            cartons_sealed=totals["cartons_sealed"],
            # SKU mix is not measurable from counting lines (no SKU
            # recognition exists yet), so it stays empty: the backend's
            # reconciliation flags cartons without a mix as an integrity
            # alert rather than the worker inventing a split.
            sku_mix={},
            bags_per_carton={},
        )


def _figures(snapshot: ProductionSnapshot) -> str:
    return (
        f"raw_cakes={snapshot.raw_cakes} raw_rejects={snapshot.raw_rejects} "
        f"bags={snapshot.bags} packing_rejects={snapshot.packing_rejects} "
        f"cartons_sealed={snapshot.cartons_sealed}"
    )
