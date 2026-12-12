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
HEAD_REGION = tunable("SMOKING_HEAD_REGION", 0.55)   # a cigarette counts as "in hand or mouth" when its centre is in the upper part of a person's box
SMOKING_MIN_SCORE = tunable("SMOKING_MIN_SCORE", 0.45)  # a cigarette box below this score is ignored, even though the model keeps it at its lower general threshold
# A real cigarette is small next to the person holding it. Boxes far outside this share of the person's box are noise
# (a stain, a whole arm) and never raise the rule.
SMOKING_MIN_AREA_RATIO = tunable("SMOKING_MIN_AREA_RATIO", 0.0004)
SMOKING_MAX_AREA_RATIO = tunable("SMOKING_MAX_AREA_RATIO", 0.03)


def _centre(box) -> Tuple[float, float]:
    return box[0] + box[2] / 2, box[1] + box[3] / 2


def _in_upper_part(pt, person_box, fraction: float) -> bool:
    x, y, w, h = person_box
    return x <= pt[0] <= x + w and y <= pt[1] <= y + h * fraction


def cigarette_held_by(det: dict, person: dict) -> bool:
    """True when this cigarette box passes every check for being held by that person: score, size next to the person, and position."""
    if det.get("score", 1.0) < SMOKING_MIN_SCORE:
        return False
    pw, ph = person["box"][2], person["box"][3]
    if pw <= 0 or ph <= 0:
        return False
    ratio = (det["box"][2] * det["box"][3]) / (pw * ph)
    if not SMOKING_MIN_AREA_RATIO <= ratio <= SMOKING_MAX_AREA_RATIO:
        return False
    return _in_upper_part(_centre(det["box"]), person["box"], HEAD_REGION)


def active_kinds(dets: List[dict], can_run: Set[str]) -> Set[str]:
    """Which rule kinds the boxes of one frame point at. `can_run` holds the kinds that are switched on and trained."""
    persons = [d for d in dets if d["label"] == "person"]
    found: Set[str] = set()
    for kind in can_run:
        raising = RULE_CLASSES[kind][0]
        hits = [d for d in dets if d["label"] in raising]
        if kind == "smoking":
            hits = [d for d in hits if any(cigarette_held_by(d, p) for p in persons)]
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


# -- PPE candidate association (ROLE_BASED_RULES s.3.2, slice 3) ---------------
#
# The factory model's head-cover / face-mask boxes are camera-level
# signals today. Role rules judge a *person* in a *place*, so a
# missing-PPE box must be attached to the tracked person it belongs
# to before the role engine sees it. Association is deliberately
# conservative: the box centre must sit inside the person's box in
# its upper part (head region), and when several people qualify the
# smallest person box wins (the closest, least ambiguous owner).
# A box nobody owns stays a camera-level signal only — it never
# accuses a bystander.

#: Factory/main-detector labels that mean a PPE dimension is missing.
#: ``no_head_cover`` is the factory model's hairnet dimension;
#: ``person_no_mask`` / ``person_no_hairnet`` are the trained factory
#: detector's person classes (the box is the person).
PPE_MISSING_LABELS = {
    "no_face_mask": "mask",
    "person_no_mask": "mask",
    "no_head_cover": "hairnet",
    "person_no_hairnet": "hairnet",
}
PPE_HEAD_REGION = tunable("ROLE_PPE_HEAD_REGION", 0.45)


def _person_box(person) -> Tuple[float, float, float, float]:
    return (float(person.x1), float(person.y1),
            float(person.x2), float(person.y2))


def ppe_candidates(dets: List[dict], people) -> List[Tuple[object, Dict[str, bool]]]:
    """Attach missing-PPE boxes to tracked people.

    ``dets`` are factory-model dicts ({label, box:[x,y,w,h], score});
    ``people`` are tracked detections (x1/y1/x2/y2/track_id).
    Returns [(person, {"mask": bool, "hairnet": bool}), ...] with
    only the dimensions actually observed missing — absence of a
    box is not evidence of compliance, so unobserved dimensions
    stay absent rather than False.
    """
    tracked = [p for p in people or ()
               if int(getattr(p, "track_id", -1)) >= 0]
    if not tracked:
        return []
    by_track: Dict[int, Tuple[object, Dict[str, bool]]] = {}
    for det in dets or ():
        dimension = PPE_MISSING_LABELS.get(str(det.get("label") or ""))
        if dimension is None:
            continue
        box = det.get("box") or ()
        if len(box) != 4:
            continue
        cx, cy = _centre(box)
        owners = []
        for person in tracked:
            x1, y1, x2, y2 = _person_box(person)
            if x1 <= cx <= x2 and y1 <= cy <= y1 + (y2 - y1) * PPE_HEAD_REGION:
                owners.append(((x2 - x1) * (y2 - y1), person))
        if not owners:
            continue
        owners.sort(key=lambda item: item[0])
        person = owners[0][1]
        entry = by_track.setdefault(int(person.track_id), (person, {}))
        entry[1][dimension] = True
    return list(by_track.values())


def ppe_candidates_from_detections(detections) -> List[Tuple[object, Dict[str, bool]]]:
    """Main-detector person classes (person_no_mask / person_no_hairnet).

    Those detections *are* the person box with the missing dimension
    in the label, so association is identity. Untracked detections
    are skipped: role evaluation is episode-scoped per track.
    """
    out: Dict[int, Tuple[object, Dict[str, bool]]] = {}
    for det in detections or ():
        dimension = PPE_MISSING_LABELS.get(str(getattr(det, "label", "") or ""))
        if dimension is None or int(getattr(det, "track_id", -1)) < 0:
            continue
        entry = out.setdefault(int(det.track_id), (det, {}))
        entry[1][dimension] = True
    return list(out.values())
