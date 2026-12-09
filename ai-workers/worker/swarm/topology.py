"""Camera topology: where cross-camera dedup is even possible.

Design doc s.5.3: dedup is only needed — and only attempted — across
cameras whose fields of view overlap, plus along conveyors, where a
carton's identity is carried by the line's transit time between count
points instead of by appearance. Both relations are configuration, built
from calibration and line layout; no geometry lives in code.

Two relations:

- ``overlaps``: unordered camera pairs whose floor projections overlap
  (persons and vehicles may be merged across them).
- ``conveyor_links``: directed count-point pairs on one line, each with
  the line's transit-time window. A carton crossing the downstream point
  inside the window after crossing the upstream point is the same carton;
  outside it, it is not — however similar it looks.

Plus one capability map, carried for the tracking feature
(designation.py): ``cameras`` records per-camera capabilities — today
only ``ptz`` (the camera can pan/tilt/zoom under ONVIF control). The
flag is a **passthrough**: it travels from configuration to position
updates so the UI can offer zoom where a camera supports it. Nothing
here moves a camera — the worker's camera layer is an RTSP pull
decoder with no ONVIF control path, so PTZ actuation is adoption work
for the camera layer, not something this package fakes.

Parsed from SWARM_TOPOLOGY_JSON in the counting package's fail-off voice:
malformed entries are skipped with a warning, a malformed document yields
an empty topology, and an empty topology disables merging (the
coordinator factory refuses to build on one).
"""

import json
import logging
from dataclasses import dataclass
from typing import Dict, List, Optional, Set, Tuple

log = logging.getLogger(__name__)


@dataclass(frozen=True)
class ConveyorLink:
    """One directed hop between count points on a production line."""

    line_id: str
    from_point: str
    to_point: str
    transit_min_sec: float
    transit_max_sec: float

    def carries(self, delta_t: float) -> bool:
        return self.transit_min_sec <= delta_t <= self.transit_max_sec


class CameraTopology:
    """Overlap pairs + conveyor links, with the lookups the coordinator needs."""

    def __init__(
        self,
        overlaps: Optional[Set[Tuple[str, str]]] = None,
        conveyor_links: Optional[List[ConveyorLink]] = None,
        camera_ptz: Optional[Dict[str, bool]] = None,
    ) -> None:
        self._overlaps: Set[Tuple[str, str]] = set()
        for a, b in overlaps or ():
            if a != b:
                self._overlaps.add((a, b) if a < b else (b, a))
        self._links: Dict[Tuple[str, str], ConveyorLink] = {}
        for link in conveyor_links or ():
            self._links[(link.from_point, link.to_point)] = link
        self._camera_ptz: Dict[str, bool] = dict(camera_ptz or {})

    def __bool__(self) -> bool:
        return bool(self._overlaps or self._links)

    def overlaps(self, camera_a: str, camera_b: str) -> bool:
        if camera_a == camera_b:
            return False
        key = (camera_a, camera_b) if camera_a < camera_b else (camera_b, camera_a)
        return key in self._overlaps

    def neighbours(self, camera_id: str) -> Set[str]:
        out: Set[str] = set()
        for a, b in self._overlaps:
            if a == camera_id:
                out.add(b)
            elif b == camera_id:
                out.add(a)
        return out

    def conveyor_link(self, from_point: str, to_point: str) -> Optional[ConveyorLink]:
        return self._links.get((from_point, to_point))

    def links_into(self, to_point: str) -> List[ConveyorLink]:
        return [link for link in self._links.values() if link.to_point == to_point]

    def ptz_capable(self, camera_id: str) -> bool:
        """True when configuration declares this camera PTZ-capable.

        A passthrough of the deployment's camera inventory — the
        coordinator reports it on position updates; nothing in the
        worker acts on it (no ONVIF control path exists yet).
        """
        return bool(self._camera_ptz.get(camera_id, False))

    @property
    def overlap_pairs(self) -> Set[Tuple[str, str]]:
        return set(self._overlaps)

    @property
    def conveyor_links(self) -> List[ConveyorLink]:
        return list(self._links.values())


def _parse_link(entry: object) -> Optional[ConveyorLink]:
    if not isinstance(entry, dict):
        log.warning("swarm conveyor link ignored: not an object: %r", entry)
        return None
    line_id = entry.get("line_id")
    from_point = entry.get("from_point")
    to_point = entry.get("to_point")
    if not all(isinstance(v, str) and v for v in (line_id, from_point, to_point)):
        log.warning("swarm conveyor link ignored: line_id/from_point/to_point required: %r", entry)
        return None
    try:
        lo = float(entry["transit_min_sec"])
        hi = float(entry["transit_max_sec"])
    except (KeyError, TypeError, ValueError):
        log.warning("swarm conveyor link ignored: transit window must be numeric: %r", entry)
        return None
    if not (0.0 <= lo <= hi):
        log.warning("swarm conveyor link ignored: bad transit window [%s, %s]", lo, hi)
        return None
    return ConveyorLink(
        line_id=line_id, from_point=from_point, to_point=to_point,
        transit_min_sec=lo, transit_max_sec=hi,
    )


def parse_swarm_topology(raw: object) -> CameraTopology:
    """Parse the SWARM_TOPOLOGY_JSON config value.

    Shape::

        {"overlaps": [["cam-4", "cam-7"], ...],
         "conveyor_links": [{"line_id": "line-1", "from_point": "P1",
                             "to_point": "P2", "transit_min_sec": 20,
                             "transit_max_sec": 45}, ...],
         "cameras": {"cam-4": {"ptz": true}, ...}}

    Accepts the raw JSON string or an already-decoded dict. Anything
    malformed yields fewer (or no) relations and a logged warning: swarm
    dedup fails OFF, never sideways.
    """
    if not raw:
        return CameraTopology()
    data = raw
    if isinstance(raw, str):
        try:
            data = json.loads(raw)
        except ValueError as exc:
            log.warning("SWARM_TOPOLOGY_JSON is not valid JSON (%s); swarm dedup disabled", exc)
            return CameraTopology()
    if not isinstance(data, dict):
        log.warning("SWARM_TOPOLOGY_JSON must be an object; swarm dedup disabled")
        return CameraTopology()
    overlaps: Set[Tuple[str, str]] = set()
    raw_overlaps = data.get("overlaps") or []
    if not isinstance(raw_overlaps, list):
        log.warning("swarm topology: overlaps must be a list; ignored")
        raw_overlaps = []
    for pair in raw_overlaps:
        if (
            isinstance(pair, (list, tuple))
            and len(pair) == 2
            and all(isinstance(v, str) and v for v in pair)
            and pair[0] != pair[1]
        ):
            overlaps.add((pair[0], pair[1]))
        else:
            log.warning("swarm topology: overlap pair ignored: %r", pair)
    raw_links = data.get("conveyor_links") or []
    if not isinstance(raw_links, list):
        log.warning("swarm topology: conveyor_links must be a list; ignored")
        raw_links = []
    links = [link for link in (_parse_link(e) for e in raw_links) if link is not None]
    camera_ptz: Dict[str, bool] = {}
    raw_cameras = data.get("cameras") or {}
    if not isinstance(raw_cameras, dict):
        log.warning("swarm topology: cameras must be an object; ignored")
        raw_cameras = {}
    for camera_id, entry in raw_cameras.items():
        if isinstance(camera_id, str) and camera_id and isinstance(entry, dict):
            camera_ptz[camera_id] = entry.get("ptz") is True
        else:
            log.warning("swarm topology: camera entry ignored: %r", camera_id)
    return CameraTopology(overlaps=overlaps, conveyor_links=links, camera_ptz=camera_ptz)
