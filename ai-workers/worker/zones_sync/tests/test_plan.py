"""Floor-plan parsing: the backend envelopes, field for field.

Covers the valid world, the defensive kind handling (migration 00037
unmerged when this was written), the homography resolution order
(served matrix, then worker estimate, then uncalibrated), fail-off
skipping of malformed entries, and identity refusal.
"""
import numpy as np
import pytest

from worker.zones_sync.plan import (
    build_plan,
    parse_calibration_document,
    parse_doors_document,
    parse_zones_document,
)
from worker.zones_sync.tests.floor_fixtures import (
    CORRESPONDENCES,
    DOOR,
    DWELL_DOOR,
    HOMOGRAPHY,
    ZONE,
    calibration_document,
    documents,
)
from worker.zones_v2.zones import ZoneType


def test_valid_documents_build_a_plan():
    plan = build_plan(documents())
    assert plan is not None and plan.version
    assert [z.zone_id for z in plan.zones] == ["restricted-1"]
    assert plan.zones[0].zone_type is ZoneType.RESTRICTED_ENTRY
    assert plan.zones[0].hysteresis_m == 0.3 and plan.zones[0].min_dwell_sec == 2.0
    assert [d.door_id for d in plan.doors] == ["door-1"]
    assert plan.restricted_zone_ids() == ("restricted-1",)
    homography = plan.homography_for("cam-1")
    assert homography is not None
    np.testing.assert_allclose(homography, np.array(HOMOGRAPHY), atol=1e-9)
    spec = plan.calibrations["cam-1"]
    assert spec.reprojection_rms_m == 0.01 and spec.reprojection_max_m == 0.03
    assert plan.homography_for("cam-unknown") is None


def test_zone_defaults_come_from_the_worker_when_omitted():
    minimal = {"id": "z-1", "type": "smoking_forbidden", "polygon": ZONE["polygon"]}
    zones = parse_zones_document({"zones": [minimal]})
    assert zones is not None and len(zones) == 1
    assert zones[0].hysteresis_m == 0.3 and zones[0].min_dwell_sec == 2.0


def test_malformed_zone_entries_are_skipped_not_fatal():
    bad_type = dict(ZONE, id="bad-1", type="not_a_zone_type")
    bad_polygon = dict(ZONE, id="bad-2", polygon=[[0, 0], [1, 1]])
    zones = parse_zones_document({"zones": [bad_type, ZONE, bad_polygon]})
    assert [z.zone_id for z in zones] == ["restricted-1"]


def test_malformed_envelopes_refuse_the_plan():
    assert parse_zones_document({"zone": []}) is None
    assert parse_zones_document([]) is None
    assert parse_doors_document({"doors": {}}) is None
    assert build_plan({"zones": {"zones": []}, "doors": [], "calibrations": {}}) is None
    assert build_plan("not a document") is None


def test_empty_plan_is_legitimate():
    plan = build_plan(documents(zones=[], doors=[], calibrations={}))
    assert plan is not None and plan.zones == () and plan.doors == ()


def test_door_kind_fields_are_defensive():
    # Pre-00037 payload (no kind at all): an entrance door.
    doors = parse_doors_document({"doors": [DOOR]})
    assert doors[0].kind == "entrance"
    assert doors[0].dwell_door_config() is None
    # A dwell door with its threshold: dwell config in seconds.
    doors = parse_doors_document({"doors": [DWELL_DOOR]})
    config = doors[0].dwell_door_config()
    assert config is not None
    assert config.threshold_sec == 60.0 and config.alert_inbox is True
    # A dwell door whose threshold is missing/invalid still parses as a
    # door machine but can never produce dwell episodes.
    broken = dict(DWELL_DOOR, dwell_threshold_min=None)
    doors = parse_doors_document({"doors": [broken]})
    assert doors[0].kind == "dwell" and doors[0].dwell_door_config() is None
    # An unrecognised kind falls back to entrance, never sideways.
    weird = dict(DOOR, kind="portal")
    doors = parse_doors_document({"doors": [weird]})
    assert doors[0].kind == "entrance"


def test_served_homography_wins_and_null_falls_back_to_estimate():
    served = parse_calibration_document(calibration_document("cam-1", "served"), "cam-1")
    np.testing.assert_allclose(served.homography, np.array(HOMOGRAPHY), atol=1e-9)
    estimated = parse_calibration_document(calibration_document("cam-1", "null"), "cam-1")
    np.testing.assert_allclose(estimated.homography, np.array(HOMOGRAPHY), atol=1e-6)
    assert estimated.reprojection_rms_m is None  # the worker's own estimate carries no summary


def test_uncalibrated_and_degenerate_calibrations():
    assert parse_calibration_document({"calibration": None}, "cam-1") is None
    collinear = {
        "calibration": {
            "camera_id": "cam-1",
            "correspondences": [
                {"image": [0, 0], "floor": [0.0, 0.0]},
                {"image": [100, 100], "floor": [1.0, 1.0]},
                {"image": [200, 200], "floor": [2.0, 2.0]},
                {"image": [300, 300], "floor": [3.0, 3.0]},
            ],
            "homography": None,
            "reprojection": None,
        }
    }
    assert parse_calibration_document(collinear, "cam-1") is None
    too_few = {"calibration": {"camera_id": "cam-1", "correspondences": CORRESPONDENCES[:3]}}
    assert parse_calibration_document(too_few, "cam-1") is None


def test_wrong_camera_calibration_refuses_the_whole_plan():
    documents_wrong = documents(calibrations={"cam-1": calibration_document("cam-2", "served")})
    assert build_plan(documents_wrong) is None


def test_plan_version_is_a_stable_content_hash():
    first = build_plan(documents())
    second = build_plan(documents())
    changed = build_plan(documents(zones=[dict(ZONE, name="Renamed")]))
    assert first.version == second.version
    assert changed.version != first.version
