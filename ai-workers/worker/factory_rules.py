"""Turns the factory detector's boxes into safety signals, one kind per rule, with a repeat vote before anything is raised.

Every rule lists the classes it needs. A rule whose classes are not trained (see FactoryDetector.usable) stays off,
so the app never shows a switch that cannot work.
"""
from typing import Dict, Iterable, List, Set, Tuple

from worker.tuning import tunable

# kind -> (classes that raise it, classes that must be trained before the rule is offered)
RULE_CLASSES: Dict[str, Tuple[Tuple[str, ...], Tuple[str, ...]]] = {
    "ppe_zone": (("no_helmet", "no_vest"), ("no_helmet",)),
    "head_cover": (("no_head_cover",), ("no_head_cover",)),
    "face_mask": (("no_face_mask",), ("no_face_mask",)),
    "smoking": (("cigarette",), ("cigarette", "person")),
    "fire_smoke": (("fire", "smoke"), ("fire", "smoke")),
}
HEAD_REGION = 0.55   # a cigarette counts as "in hand or mouth" when its centre is in the upper part of a person's box


def _centre(box) -> Tuple[float, float]:
    return box[0] + box[2] / 2, box[1] + box[3] / 2


def _in_upper_part(pt, person_box, fraction: float) -> bool:
    x, y, w, h = person_box
    return x <= pt[0] <= x + w and y <= pt[1] <= y + h * fraction


def active_kinds(dets: List[dict], can_run: Set[str]) -> Set[str]:
    """Which rule kinds the boxes of one frame point at. `can_run` holds the kinds that are switched on and trained."""
    persons = [d for d in dets if d["label"] == "person"]
    found: Set[str] = set()
    for kind in can_run:
        raising = RULE_CLASSES[kind][0]
        hits = [d for d in dets if d["label"] in raising]
        if kind == "smoking":
            hits = [d for d in hits if any(_in_upper_part(_centre(d["box"]), p["box"], HEAD_REGION) for p in persons)]
        if hits:
            found.add(kind)
    return found


def runnable(detector, switched_on: Iterable[str]) -> Set[str]:
    return {k for k in switched_on if k in RULE_CLASSES and all(detector.usable(c) for c in RULE_CLASSES[k][1])}


def capabilities(detector) -> List[str]:
    return [k for k in RULE_CLASSES if all(detector.usable(c) for c in RULE_CLASSES[k][1])]


class SignalVote:
    """A kind is raised after `confirm` samples in a row point at it, then rests for `cooldown_sec`."""

    def __init__(self, confirm: int = int(tunable("FACTORY_CONFIRM_SAMPLES", 3)), cooldown_sec: float = tunable("FACTORY_COOLDOWN_SEC", 120.0)):
        self.confirm, self.cooldown = confirm, cooldown_sec
        self._streak: Dict[str, int] = {}
        self._last: Dict[str, float] = {}

    def update(self, now: float, active: Set[str]) -> List[str]:
        raised = []
        for kind in list(self._streak):
            if kind not in active:
                del self._streak[kind]
        for kind in active:
            self._streak[kind] = self._streak.get(kind, 0) + 1
            if self._streak[kind] >= self.confirm and now - self._last.get(kind, -1e9) >= self.cooldown:
                self._last[kind] = now
                self._streak[kind] = 0
                raised.append(kind)
        return raised
