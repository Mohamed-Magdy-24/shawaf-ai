"""Role-rule evaluator truth table + relay parsing (ROLE_BASED_RULES s.2)."""
from datetime import datetime, timezone

from worker.persons.roles import (
    PpeObservation,
    evaluate,
    parse_role_rules,
    resolve,
)

WORKER = "role-worker"
MANAGEMENT = "role-management"
VISITOR = "role-visitor"


def _document(**overrides):
    doc = {
        "mode": "shadow",
        "roles": [
            {"id": WORKER, "name": "Worker", "is_system": True,
             "default_access": "denied", "default_mask_required": True,
             "default_hairnet_required": True, "dwell_limit_min": None},
            {"id": MANAGEMENT, "name": "Management", "is_system": True,
             "default_access": "allowed", "default_mask_required": False,
             "default_hairnet_required": False, "dwell_limit_min": None},
            {"id": VISITOR, "name": "Visitor", "is_system": False,
             "default_access": "denied", "default_mask_required": True,
             "default_hairnet_required": True, "dwell_limit_min": 30},
        ],
        "rules": [
            # Workers belong on production lines and walkways.
            {"role_id": WORKER, "zone_type": "ppe_required", "access": "allowed"},
            {"role_id": WORKER, "zone_type": "pedestrian_walkway", "access": "allowed"},
            # Warehouse (drawn as walkway zone-wh-1): hairnet on, mask off.
            {"role_id": WORKER, "zone_id": "zone-wh-1", "hairnet_required": True,
             "mask_required": False},
            # Line 2 crew exception is a custom role in real life; here a
            # specific-zone allowance inside a restricted zone.
            {"role_id": WORKER, "zone_id": "zone-line2", "access": "allowed"},
        ],
    }
    doc.update(overrides)
    return parse_role_rules(doc, version="v1")


def test_worker_denied_by_default_management_allowed():
    doc = _document()
    worker = evaluate(doc, WORKER, "zone-x", "restricted_entry")
    assert worker.rule_codes == ("zone_access_denied",)
    boss = evaluate(doc, MANAGEMENT, "zone-x", "restricted_entry")
    assert boss.rule_codes == ()


def test_zone_type_rule_allows_worker_on_production_line():
    doc = _document()
    ev = evaluate(doc, WORKER, "zone-line1", "ppe_required")
    assert ev.rule_codes == ()
    assert ev.effective.mask_applies and ev.effective.mask_required


def test_specific_zone_rule_beats_type_and_default():
    doc = _document()
    ev = evaluate(doc, WORKER, "zone-line2", "restricted_entry")
    assert ev.rule_codes == ()


def test_ppe_only_bites_where_place_requires_it():
    doc = _document()
    bare = PpeObservation(missing_mask=True, missing_hairnet=True)
    # Office corridor: no PPE check runs for anyone.
    ev = evaluate(doc, WORKER, "zone-office", "pedestrian_walkway", ppe=bare)
    assert ev.rule_codes == ()
    # Production line: both dimensions bite for the worker.
    ev = evaluate(doc, WORKER, "zone-line1", "ppe_required", ppe=bare)
    assert ev.rule_codes == ("ppe_mask_missing", "ppe_hairnet_missing")
    # Management exempt on the same line (Magdy's seeded policy).
    ev = evaluate(doc, MANAGEMENT, "zone-line1", "ppe_required", ppe=bare)
    assert ev.rule_codes == ()


def test_warehouse_hairnet_only_via_specific_zone_rule():
    doc = _document()
    ev = evaluate(
        doc, WORKER, "zone-wh-1", "pedestrian_walkway",
        ppe=PpeObservation(missing_mask=True, missing_hairnet=True),
    )
    assert ev.rule_codes == ("ppe_hairnet_missing",)
    # Management in the same warehouse: exempt.
    ev = evaluate(
        doc, MANAGEMENT, "zone-wh-1", "pedestrian_walkway",
        ppe=PpeObservation(missing_hairnet=True),
    )
    assert ev.rule_codes == ()


def test_access_and_ppe_both_fire():
    doc = _document()
    ev = evaluate(
        doc, WORKER, "zone-secret", "ppe_required",
        ppe=PpeObservation(missing_hairnet=True),
    )
    # ppe_required type rule allows access, so only PPE fires here;
    # use a restricted production zone id with no allowance instead.
    assert ev.rule_codes == ("ppe_hairnet_missing",)
    doc2 = _document(rules=[])
    ev = evaluate(
        doc2, WORKER, "zone-line1", "ppe_required",
        ppe=PpeObservation(missing_mask=True),
    )
    assert ev.rule_codes == ("zone_access_denied", "ppe_mask_missing")


def test_unknown_role_refuses_to_judge():
    doc = _document()
    assert evaluate(doc, "role-gone", "zone-x", "restricted_entry") is None


def test_visit_allowed_zone_list_grants_and_denies():
    doc = _document()
    inside = evaluate(
        doc, VISITOR, "zone-wh-1", "pedestrian_walkway",
        visit_allowed_zone_ids=["zone-wh-1"],
    )
    assert inside.rule_codes == ()
    outside = evaluate(
        doc, VISITOR, "zone-line1", "ppe_required",
        visit_allowed_zone_ids=["zone-wh-1"],
    )
    assert outside.rule_codes == ("zone_access_denied",)
    # Empty list = Visitor matrix decides (denied by default).
    matrix = evaluate(doc, VISITOR, "zone-wh-1", "pedestrian_walkway",
                      visit_allowed_zone_ids=[])
    assert matrix.rule_codes == ("zone_access_denied",)


def test_schedule_window_gates_the_cell():
    doc = _document(rules=[
        {"role_id": WORKER, "zone_type": "restricted_entry", "access": "allowed",
         "schedule": {"windows": [{"days": [6], "start_min": 360, "end_min": 600}]}},
    ])
    sunday_morning = datetime(2026, 12, 13, 8, 0, tzinfo=timezone.utc)  # Sunday
    monday_morning = datetime(2026, 12, 14, 8, 0, tzinfo=timezone.utc)
    assert evaluate(doc, WORKER, "z", "restricted_entry", when=sunday_morning).rule_codes == ()
    assert evaluate(doc, WORKER, "z", "restricted_entry", when=monday_morning).rule_codes == (
        "zone_access_denied",
    )
    # No clock supplied: scheduled allowance does not apply (fail closed).
    assert evaluate(doc, WORKER, "z", "restricted_entry").rule_codes == (
        "zone_access_denied",
    )


def test_schedule_wraps_past_midnight():
    doc = _document(rules=[
        {"role_id": WORKER, "zone_type": "restricted_entry", "access": "allowed",
         "schedule": {"windows": [{"days": [4], "start_min": 1320, "end_min": 120}]}},
    ])
    friday_night = datetime(2026, 12, 11, 23, 0, tzinfo=timezone.utc)   # Friday
    saturday_early = datetime(2026, 12, 12, 1, 0, tzinfo=timezone.utc)  # wrap tail
    saturday_night = datetime(2026, 12, 12, 23, 0, tzinfo=timezone.utc)
    assert evaluate(doc, WORKER, "z", "restricted_entry", when=friday_night).rule_codes == ()
    assert evaluate(doc, WORKER, "z", "restricted_entry", when=saturday_early).rule_codes == ()
    assert evaluate(doc, WORKER, "z", "restricted_entry", when=saturday_night).rule_codes == (
        "zone_access_denied",
    )


def test_dwell_limit_resolution():
    doc = _document()
    visitor = doc.role(VISITOR)
    assert resolve(doc, visitor, "zone-x", "loitering_watch").dwell_limit_min == 30
    boss = doc.role(MANAGEMENT)
    assert resolve(doc, boss, "zone-x", "loitering_watch").dwell_limit_min is None


def test_severity_defaults_and_overrides():
    doc = _document()
    assert doc.severity_for("restricted_entry") == "critical"
    assert doc.severity_for("ppe_required") == "elevated"
    assert doc.severity_for("pedestrian_walkway") == "routine"
    doc2 = _document(unknown_alerts={
        "severity_by_zone_type": {"ppe_required": "routine", "bogus": "critical",
                                  "restricted_entry": "loud"},
    })
    assert doc2.severity_for("ppe_required") == "routine"
    assert doc2.severity_for("restricted_entry") == "critical"  # bad override ignored


def test_absent_section_is_off_and_empty():
    doc = parse_role_rules({"site_id": "s", "persons": []})
    assert doc.mode == "off"
    assert doc.roles == {}
    assert doc.rules == ()


def test_malformed_entries_skipped_not_fatal():
    doc = parse_role_rules({
        "mode": "enforce-please",
        "roles": [
            {"id": WORKER, "name": "Worker", "default_access": "sometimes"},
            {"id": "", "name": "No id"},
            "garbage",
        ],
        "rules": [
            {"role_id": WORKER, "zone_id": "z1", "zone_type": "ppe_required"},
            {"role_id": "role-ghost", "zone_id": "z1", "access": "allowed"},
            {"role_id": WORKER, "zone_type": "moon", "access": "allowed"},
            {"role_id": WORKER, "zone_id": "z2", "access": "allowed",
             "schedule": {"windows": [{"start_min": "x", "end_min": 5}]}},
            {"role_id": WORKER, "zone_id": "z3", "access": "allowed"},
        ],
    })
    assert doc.mode == "off"  # unrecognised mode never switches anything on
    assert list(doc.roles) == [WORKER]
    assert doc.roles[WORKER].default_access == "denied"  # fail closed
    assert len(doc.rules) == 1 and doc.rules[0].zone_id == "z3"
