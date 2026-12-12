"""Role rules: the pure evaluator (ROLE_BASED_RULES spec, slice 2).

Magdy defines roles (Worker, Management, Visitor, custom) and a rule
matrix per role; this module is the decision half of that feature and
nothing else. It parses the roles/rules/mode section of the extended
person-registry relay document (spec s.5.1) into immutable values and
answers, for one identified person in one zone, whether the entry or
the PPE observation violates the matrix. No I/O, no threads, no clock
of its own — the caller supplies the wall time — so the whole truth
table is unit-testable, in the style of ``worker.zones_v2.zones``.

Resolution (spec s.2.1): each dimension resolves independently,
specific-zone rule > zone-type rule > role default, every cell
tri-state (set / inherit). A rule cell carrying a schedule applies
only inside its windows; outside them resolution falls through to the
next level. With no wall time supplied a scheduled cell does not
apply — for an "allowed only in this window" cell that is fail-closed,
which is the safe direction for access (spec s.2.5: the worker passes
real local time; this module never invents it).

PPE semantics (spec s.2.3): PPE is required by place, modulated by
role. The mask/hairnet dimension only bites when the zone type is
``ppe_required`` or a specific-zone rule explicitly sets that
dimension for the role — a specific-zone rule can switch PPE on in
any zone (hairnet in a warehouse drawn as ``pedestrian_walkway``) or
off inside a production zone for one role (Management). Whether a
beard net or an improperly worn mask *is* a missing mask is the
detector's call (it produces the observation); this layer only
decides whether compliance is required of this role in this place.

Unknown persons never reach this module: they have no role to
evaluate and Magdy ruled they produce an alert, never a violation
(spec s.1.4). The runtime half (``role_engine``) owns that path.
"""

import logging
from dataclasses import dataclass, field
from datetime import datetime
from typing import Dict, FrozenSet, Mapping, Optional, Sequence, Tuple

from worker.zones_v2.zones import ScheduleWindow, ZoneSchedule, ZoneType

log = logging.getLogger(__name__)

#: Rollout modes (spec s.3.5). Anything unrecognised parses to "off":
#: a malformed document must never switch enforcement on.
MODES = ("off", "shadow", "enforce")

#: Rule codes a violation record can carry (spec s.3.4). Dwell is
#: resolved here but enforced in a later slice (spec s.7 slice 6).
RULE_ZONE_ACCESS_DENIED = "zone_access_denied"
RULE_PPE_MASK_MISSING = "ppe_mask_missing"
RULE_PPE_HAIRNET_MISSING = "ppe_hairnet_missing"
RULE_DWELL_OVER_LIMIT = "dwell_over_limit"

#: Unknown-alert severities (spec s.3.6) and their zone-type defaults.
SEVERITIES = ("routine", "elevated", "critical")
DEFAULT_SEVERITY_BY_ZONE_TYPE = {
    ZoneType.RESTRICTED_ENTRY.value: "critical",
    ZoneType.PPE_REQUIRED.value: "elevated",
}

MAX_ROLES = 256
MAX_RULES = 8192
MAX_NAME_LEN = 120
MAX_ID_LEN = 128


@dataclass(frozen=True)
class Role:
    """One operator-defined role with its matrix defaults (spec s.1.1)."""

    role_id: str
    name: str
    is_system: bool = False
    default_access: str = "denied"  # "allowed" | "denied"
    default_mask_required: bool = False
    default_hairnet_required: bool = False
    dwell_limit_min: Optional[int] = None  # None = no role limit


@dataclass(frozen=True)
class RoleRule:
    """One matrix cell: a role x (specific zone | zone type).

    Exactly one of ``zone_id`` / ``zone_type`` is set. Every dimension
    is tri-state: None inherits from the next resolution level.
    """

    role_id: str
    zone_id: Optional[str] = None
    zone_type: Optional[str] = None
    access: Optional[str] = None  # "allowed" | "denied" | None
    mask_required: Optional[bool] = None
    hairnet_required: Optional[bool] = None
    dwell_limit_min: Optional[int] = None
    schedule: Optional[ZoneSchedule] = None

    def applies_at(self, when: Optional[datetime]) -> bool:
        """Schedule gate: unscheduled always; scheduled needs the clock."""
        if self.schedule is None or not self.schedule.windows:
            return True
        if when is None:
            return False
        return self.schedule.is_active(when)


@dataclass(frozen=True)
class RoleRulesDocument:
    """The roles/rules/mode section of one relay document, parsed.

    ``mode`` defaults to "off" and the matrix to empty, so a document
    from a backend that predates slice 1 (no roles section at all)
    parses to "feature off, legacy behaviour" — never to invented
    rules (spec s.3.1).
    """

    mode: str = "off"
    roles: Mapping[str, Role] = field(default_factory=dict)
    rules: Tuple[RoleRule, ...] = ()
    severity_by_zone_type: Mapping[str, str] = field(default_factory=dict)
    version: str = ""

    def role(self, role_id: str) -> Optional[Role]:
        return self.roles.get(role_id or "")

    def severity_for(self, zone_type: str) -> str:
        """Unknown-alert severity for a zone type (spec s.3.6)."""
        override = self.severity_by_zone_type.get(zone_type or "")
        if override in SEVERITIES:
            return override
        return DEFAULT_SEVERITY_BY_ZONE_TYPE.get(zone_type or "", "routine")


@dataclass(frozen=True)
class EffectiveRule:
    """The resolved matrix answer for one (role, zone) pair.

    ``mask_applies`` / ``hairnet_applies`` say whether the dimension
    is in play in this place at all (spec s.2.3); the ``*_required``
    flags are the role's obligation when it is.
    """

    access: str  # "allowed" | "denied"
    mask_required: bool
    hairnet_required: bool
    mask_applies: bool
    hairnet_applies: bool
    dwell_limit_min: Optional[int]


@dataclass(frozen=True)
class PpeObservation:
    """What the detector saw on one person. None = not observed."""

    missing_mask: Optional[bool] = None
    missing_hairnet: Optional[bool] = None


@dataclass(frozen=True)
class Evaluation:
    """One candidate's verdict. Empty ``rule_codes`` = no violation."""

    role_id: str
    role_name: str
    zone_id: str
    zone_type: str
    effective: EffectiveRule
    rule_codes: Tuple[str, ...] = ()

    @property
    def violates(self) -> bool:
        return bool(self.rule_codes)


def _cell_for(
    document: RoleRulesDocument,
    role_id: str,
    zone_id: str,
    zone_type: str,
    when: Optional[datetime],
) -> Tuple[Optional[RoleRule], Optional[RoleRule]]:
    """The (specific-zone, zone-type) cells in force at ``when``."""
    specific = None
    by_type = None
    for rule in document.rules:
        if rule.role_id != role_id or not rule.applies_at(when):
            continue
        if rule.zone_id is not None:
            if rule.zone_id == zone_id:
                specific = rule
        elif rule.zone_type == zone_type:
            by_type = rule
    return specific, by_type


def resolve(
    document: RoleRulesDocument,
    role: Role,
    zone_id: str,
    zone_type: str,
    when: Optional[datetime] = None,
) -> EffectiveRule:
    """Resolve every dimension for (role, zone) at ``when`` (spec s.2)."""
    specific, by_type = _cell_for(document, role.role_id, zone_id, zone_type, when)

    def pick(attr, default):
        for cell in (specific, by_type):
            if cell is not None and getattr(cell, attr) is not None:
                return getattr(cell, attr)
        return default

    ppe_place = zone_type == ZoneType.PPE_REQUIRED.value
    return EffectiveRule(
        access=pick("access", role.default_access),
        mask_required=bool(pick("mask_required", role.default_mask_required)),
        hairnet_required=bool(pick("hairnet_required", role.default_hairnet_required)),
        # A dimension bites in a ppe_required place, or wherever a
        # specific-zone rule explicitly sets it for this role.
        mask_applies=ppe_place or (specific is not None and specific.mask_required is not None),
        hairnet_applies=ppe_place or (specific is not None and specific.hairnet_required is not None),
        dwell_limit_min=pick("dwell_limit_min", role.dwell_limit_min),
    )


def evaluate(
    document: RoleRulesDocument,
    role_id: str,
    zone_id: str,
    zone_type: str,
    when: Optional[datetime] = None,
    ppe: Optional[PpeObservation] = None,
    visit_allowed_zone_ids: Optional[Sequence[str]] = None,
    check_access: bool = True,
) -> Optional[Evaluation]:
    """Evaluate one identified candidate. None when the role is unknown
    to the document (stale assignment): the caller must not invent a
    verdict for a role it does not hold — fail to legacy behaviour.

    ``visit_allowed_zone_ids`` (spec s.3.6): a visit's optional zone
    list. Non-empty means access is granted inside the list and
    denied outside it, whatever the Visitor matrix says; PPE still
    resolves through the matrix. Empty/None = the matrix decides.

    ``check_access=False`` evaluates PPE only (a PPE candidate for a
    person already inside; entry was judged at entry time).
    """
    role = document.role(role_id)
    if role is None:
        return None
    effective = resolve(document, role, zone_id, zone_type, when)
    codes = []
    if check_access:
        access = effective.access
        if visit_allowed_zone_ids:
            access = "allowed" if zone_id in visit_allowed_zone_ids else "denied"
        if access == "denied":
            codes.append(RULE_ZONE_ACCESS_DENIED)
    if ppe is not None:
        if effective.mask_applies and effective.mask_required and ppe.missing_mask:
            codes.append(RULE_PPE_MASK_MISSING)
        if effective.hairnet_applies and effective.hairnet_required and ppe.missing_hairnet:
            codes.append(RULE_PPE_HAIRNET_MISSING)
    return Evaluation(
        role_id=role.role_id,
        role_name=role.name,
        zone_id=zone_id,
        zone_type=zone_type,
        effective=effective,
        rule_codes=tuple(codes),
    )


# -- Relay document parsing ---------------------------------------------------
#
# Tolerant in the registry's voice: a malformed entry is skipped with a
# warning, a missing section is "off", and nothing here raises. The
# backend (slice 1) is the contract's other side; the shapes are the
# spec s.5.1 document's roles/rules/unknown_alerts/mode fields.


@dataclass(frozen=True)
class DwellEvaluation:
    """One dwell stay judged against the role's effective limit.

    ``limit_sec`` is None when the role has no limit (never over);
    ``rule_code`` is ``dwell_over_limit`` only when the stay exceeded
    a real limit. ``over_door_threshold`` keeps the legacy door-only
    fact beside the role verdict so suppression is visible.
    """

    role_id: str
    role_name: str
    limit_sec: Optional[float]
    duration_sec: float
    over_door_threshold: bool
    rule_code: str = ""

    @property
    def over_limit(self) -> bool:
        return bool(self.rule_code)


def effective_dwell_limit_sec(
    document: RoleRulesDocument,
    role_id: str,
    door_threshold_sec: float,
    zone_id: str = "",
    zone_type: str = "",
    when: Optional[datetime] = None,
) -> Optional[float]:
    """Effective dwell limit in seconds (spec s.2.4), or None.

    Matrix resolution (specific-zone > zone-type > role) yields the
    role's dwell minutes: a positive value is the limit, 0 means
    explicitly no limit (None here), and unset inherits the door's
    own threshold. Unknown role = door threshold (invent nothing).
    Doors carry no zone today, so callers pass empty zone fields and
    the role-level value decides; zone cells apply if a door is ever
    bound to a zone.
    """
    role = document.role(role_id)
    if role is None:
        return float(door_threshold_sec)
    minutes = resolve(document, role, zone_id, zone_type, when).dwell_limit_min
    if minutes is None:
        return float(door_threshold_sec)
    if minutes == 0:
        return None
    return float(minutes) * 60.0


def evaluate_dwell(
    document: RoleRulesDocument,
    role_id: str,
    duration_sec: float,
    door_threshold_sec: float,
    zone_id: str = "",
    zone_type: str = "",
    when: Optional[datetime] = None,
) -> Optional[DwellEvaluation]:
    """Judge one closed dwell stay. None when the role is unknown to
    the document (stale assignment — no verdict invented)."""
    role = document.role(role_id)
    if role is None:
        return None
    limit = effective_dwell_limit_sec(
        document, role_id, door_threshold_sec, zone_id, zone_type, when
    )
    over = limit is not None and float(duration_sec) > limit
    return DwellEvaluation(
        role_id=role.role_id,
        role_name=role.name,
        limit_sec=limit,
        duration_sec=float(duration_sec),
        over_door_threshold=float(duration_sec) > float(door_threshold_sec),
        rule_code=RULE_DWELL_OVER_LIMIT if over else "",
    )


def _clean_id(value: object) -> Optional[str]:
    if isinstance(value, str) and value and len(value) <= MAX_ID_LEN:
        return value
    return None


def _optional_bool(value: object) -> Optional[bool]:
    return value if isinstance(value, bool) else None


def _optional_access(value: object) -> Optional[str]:
    return value if value in ("allowed", "denied") else None


def _optional_dwell(value: object) -> Optional[int]:
    """Dwell limit minutes. None = inherit (door threshold decides);
    0 = explicitly no limit (the Management seed, spec s.2.4) — the
    two must stay distinguishable, so 0 is a real value here."""
    if isinstance(value, bool) or not isinstance(value, (int, float)):
        return None
    minutes = int(value)
    return minutes if 0 <= minutes <= 24 * 60 else None


def _parse_schedule(raw: object) -> Optional[ZoneSchedule]:
    """The zone schedule shape: {windows: [{days, start_min, end_min}]}."""
    if not isinstance(raw, dict):
        return None
    windows = raw.get("windows")
    if not isinstance(windows, list) or not windows or len(windows) > 64:
        return None
    parsed = []
    for entry in windows:
        if not isinstance(entry, dict):
            return None
        start, end = entry.get("start_min"), entry.get("end_min")
        if not all(isinstance(v, int) and not isinstance(v, bool) and 0 <= v <= 24 * 60
                   for v in (start, end)):
            return None
        days_raw = entry.get("days")
        days: Optional[FrozenSet[int]] = None
        if days_raw is not None:
            if not isinstance(days_raw, list) or not all(
                isinstance(d, int) and not isinstance(d, bool) and 0 <= d <= 6
                for d in days_raw
            ):
                return None
            days = frozenset(days_raw)
        parsed.append(ScheduleWindow(days=days, start_min=start, end_min=end))
    return ZoneSchedule(windows=tuple(parsed))


def _parse_role(entry: object) -> Optional[Role]:
    if not isinstance(entry, dict):
        return None
    role_id = _clean_id(entry.get("id"))
    name = entry.get("name")
    if role_id is None or not isinstance(name, str) or not name or len(name) > MAX_NAME_LEN:
        log.warning("role entry ignored: invalid id/name: %r", entry)
        return None
    return Role(
        role_id=role_id,
        name=name,
        is_system=bool(entry.get("is_system")),
        # A role whose default access is unreadable defaults to denied:
        # fail closed, never open (spec s.1.2's restrictive default).
        default_access=_optional_access(entry.get("default_access")) or "denied",
        default_mask_required=bool(entry.get("default_mask_required")),
        default_hairnet_required=bool(entry.get("default_hairnet_required")),
        dwell_limit_min=_optional_dwell(entry.get("dwell_limit_min")),
    )


def _parse_rule(entry: object, known_roles: Mapping[str, Role]) -> Optional[RoleRule]:
    if not isinstance(entry, dict):
        return None
    role_id = _clean_id(entry.get("role_id"))
    if role_id is None or role_id not in known_roles:
        log.warning("role rule ignored: unknown role: %r", entry)
        return None
    zone_id = _clean_id(entry.get("zone_id")) if entry.get("zone_id") is not None else None
    zone_type = entry.get("zone_type")
    if zone_type is not None and zone_type not in (t.value for t in ZoneType):
        log.warning("role rule ignored: unknown zone_type: %r", entry)
        return None
    if (zone_id is None) == (zone_type is None):
        log.warning("role rule ignored: exactly one of zone_id/zone_type required: %r", entry)
        return None
    schedule = None
    if entry.get("schedule") is not None:
        schedule = _parse_schedule(entry.get("schedule"))
        if schedule is None:
            log.warning("role rule ignored: malformed schedule: %r", entry)
            return None
    return RoleRule(
        role_id=role_id,
        zone_id=zone_id,
        zone_type=zone_type,
        access=_optional_access(entry.get("access")),
        mask_required=_optional_bool(entry.get("mask_required")),
        hairnet_required=_optional_bool(entry.get("hairnet_required")),
        dwell_limit_min=_optional_dwell(entry.get("dwell_limit_min")),
        schedule=schedule,
    )


def parse_role_rules(document: object, version: str = "") -> RoleRulesDocument:
    """Parse the roles section of a registry document. Never raises.

    Absent section (pre-slice-1 backend) = mode off, empty matrix.
    A present-but-malformed section degrades the same way entry by
    entry; the mode only ever reads as shadow/enforce when the
    document literally says so.
    """
    if not isinstance(document, dict):
        return RoleRulesDocument(version=version)
    mode = document.get("mode")
    mode = mode if mode in MODES else "off"

    roles: Dict[str, Role] = {}
    raw_roles = document.get("roles")
    if isinstance(raw_roles, list) and len(raw_roles) <= MAX_ROLES:
        for entry in raw_roles:
            role = _parse_role(entry)
            if role is not None:
                roles[role.role_id] = role
    elif raw_roles is not None:
        log.warning("roles section ignored: not a bounded list")

    rules = []
    raw_rules = document.get("rules")
    if isinstance(raw_rules, list) and len(raw_rules) <= MAX_RULES:
        for entry in raw_rules:
            rule = _parse_rule(entry, roles)
            if rule is not None:
                rules.append(rule)
    elif raw_rules is not None:
        log.warning("role rules section ignored: not a bounded list")

    severity: Dict[str, str] = {}
    alerts = document.get("unknown_alerts")
    if isinstance(alerts, dict):
        raw_severity = alerts.get("severity_by_zone_type")
        if isinstance(raw_severity, dict):
            for zone_type, level in raw_severity.items():
                if zone_type in (t.value for t in ZoneType) and level in SEVERITIES:
                    severity[zone_type] = level

    return RoleRulesDocument(
        mode=mode,
        roles=roles,
        rules=tuple(rules),
        severity_by_zone_type=severity,
        version=version,
    )
