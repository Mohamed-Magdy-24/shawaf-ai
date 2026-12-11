"""The live floor evaluator: door discipline and zone hysteresis.

Door scenarios prove the adoption keeps the zones_v2 promise end to
end: an approach is never an entry, a directed crossing is exactly
one entry, and the tailgate window flags a follower. Zone scenarios
prove the design doc's membership rule (0.3 m hysteresis, 2 s dwell)
on the live path, and that restricted-zone intruders are emitted per
episode, not per frame.
"""
from datetime import datetime, timezone

from worker.floor_zones import FloorZoneEvaluator
from worker.persons.dwell import DwellTracker
from worker.zones_sync.client import FloorPlanStore
from worker.zones_sync.plan import build_plan
from worker.zones_sync.tests.floor_fixtures import DWELL_DOOR, documents, person_at

WALL = datetime(2026, 12, 9, 8, 0, tzinfo=timezone.utc)


def _evaluator(documents_value=None, sink=None):
    store = FloorPlanStore()
    plan = build_plan(documents() if documents_value is None else documents_value)
    assert plan is not None
    store.swap(plan)
    return FloorZoneEvaluator("cam-1", store, door_event_sink=sink)


def _kinds(result):
    return [event.kind for event in result.door_events]


# -- doors ---------------------------------------------------------------------


def test_approach_and_retreat_is_never_an_entry():
    evaluator = _evaluator()
    # Outside -> between -> outside: came to the door, turned back.
    assert _kinds(evaluator.evaluate([person_at(3.0, 0.2)], 0.0, WALL)) == []
    assert _kinds(evaluator.evaluate([person_at(3.0, 1.4)], 1.0, WALL)) == []
    result = evaluator.evaluate([person_at(3.0, 0.2)], 2.0, WALL)
    assert _kinds(result) == ["approach"]
    assert result.intruders == []


def test_directed_crossing_is_exactly_one_entry_then_one_exit():
    evaluator = _evaluator()
    evaluator.evaluate([person_at(3.0, 0.2)], 0.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4)], 1.0, WALL)
    result = evaluator.evaluate([person_at(3.0, 2.6)], 2.0, WALL)
    assert _kinds(result) == ["entry"]
    assert result.door_events[0].tailgate is False
    # Standing inside produces no further events.
    assert _kinds(evaluator.evaluate([person_at(3.0, 2.6)], 3.0, WALL)) == []
    # The way back out: inside -> between -> outside is one exit.
    evaluator.evaluate([person_at(3.0, 1.4)], 4.0, WALL)
    result = evaluator.evaluate([person_at(3.0, 0.2)], 5.0, WALL)
    assert _kinds(result) == ["exit"]


def test_tailgate_window_flags_a_follower():
    evaluator = _evaluator()
    # Track 1 crosses in at t=2.
    evaluator.evaluate([person_at(3.0, 0.2, track_id=1)], 0.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4, track_id=1)], 1.0, WALL)
    first = evaluator.evaluate([person_at(3.0, 2.6, track_id=1)], 2.0, WALL)
    assert first.door_events[0].tailgate is False
    # Track 2 follows at t=3, inside the 1.5 s window: flagged.
    evaluator.evaluate([person_at(3.2, 0.2, track_id=2)], 2.2, WALL)
    evaluator.evaluate([person_at(3.2, 1.4, track_id=2)], 2.6, WALL)
    second = evaluator.evaluate([person_at(3.2, 2.6, track_id=2)], 3.0, WALL)
    assert _kinds(second) == ["entry"] and second.door_events[0].tailgate is True
    # Track 3 crosses long after the window: not a tailgate.
    evaluator.evaluate([person_at(3.0, 0.2, track_id=3)], 18.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4, track_id=3)], 19.0, WALL)
    third = evaluator.evaluate([person_at(3.0, 2.6, track_id=3)], 20.0, WALL)
    assert _kinds(third) == ["entry"] and third.door_events[0].tailgate is False


def test_loitering_between_the_lines_is_reported_once():
    evaluator = _evaluator()
    evaluator.evaluate([person_at(3.0, 0.2)], 0.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4)], 1.0, WALL)  # between from t=1
    assert _kinds(evaluator.evaluate([person_at(3.0, 1.4)], 10.9, WALL)) == []
    result = evaluator.evaluate([person_at(3.0, 1.4)], 11.0, WALL)  # 10 s: loiter
    assert _kinds(result) == ["loitering"]
    assert _kinds(evaluator.evaluate([person_at(3.0, 1.4)], 12.0, WALL)) == []


# -- zones ---------------------------------------------------------------------


def test_zone_membership_needs_depth_and_dwell():
    evaluator = _evaluator()
    deep = person_at(5.35, 0.9)  # 0.7 m inside the restricted zone
    result = evaluator.evaluate([deep], 0.0, WALL)
    assert result.active and result.zone_events == [] and result.intruders == []
    result = evaluator.evaluate([deep], 1.9, WALL)  # not yet 2 s
    assert result.zone_events == [] and result.intruders == []
    result = evaluator.evaluate([deep], 2.0, WALL)  # confirmed entry
    assert [e.kind for e in result.zone_events] == ["entered"]
    assert result.intruders == [deep] and result.occupied is True
    # Standing inside: no re-emission (one alert per episode).
    result = evaluator.evaluate([deep], 3.0, WALL)
    assert result.intruders == [] and result.occupied is True
    # Leaving needs the same depth + dwell on the other side.
    out = person_at(3.0, 0.9)
    assert evaluator.evaluate([out], 4.0, WALL).zone_events == []
    result = evaluator.evaluate([out], 6.0, WALL)
    assert [e.kind for e in result.zone_events] == ["exited"]
    assert result.occupied is False


def test_hysteresis_band_never_accumulates_into_an_entry():
    evaluator = _evaluator()
    in_band = person_at(4.6, 0.9)  # 0.1 m inside: within the 0.3 m band
    for t in (0.0, 5.0, 30.0):
        result = evaluator.evaluate([in_band], t, WALL)
        assert result.zone_events == [] and result.intruders == []
    # Deep enough to pend, back into the band before the dwell: reset.
    deep = person_at(4.85, 0.9)  # 0.35 m inside
    evaluator.evaluate([deep], 40.0, WALL)
    evaluator.evaluate([in_band], 41.0, WALL)  # band resets the pending entry
    evaluator.evaluate([deep], 42.0, WALL)
    result = evaluator.evaluate([deep], 43.9, WALL)
    assert result.zone_events == []
    result = evaluator.evaluate([deep], 44.0, WALL)
    assert [e.kind for e in result.zone_events] == ["entered"]


# -- activation -------------------------------------------------------------------


def test_uncalibrated_camera_is_inactive():
    store = FloorPlanStore()
    store.swap(build_plan(documents(calibrations={})))
    evaluator = FloorZoneEvaluator("cam-1", store)
    result = evaluator.evaluate([person_at(5.35, 0.9)], 0.0, WALL)
    assert result.active is False and result.intruders == []


def test_empty_plan_is_inactive():
    evaluator = _evaluator(documents(zones=[], doors=[]))
    result = evaluator.evaluate([person_at(5.35, 0.9)], 0.0, WALL)
    assert result.active is False


def test_plan_swap_rebuilds_state():
    store = FloorPlanStore()
    store.swap(build_plan(documents()))
    evaluator = FloorZoneEvaluator("cam-1", store)
    deep = person_at(5.35, 0.9)
    evaluator.evaluate([deep], 0.0, WALL)
    evaluator.evaluate([deep], 2.0, WALL)
    assert evaluator.is_inside(1, "restricted-1") is True
    # An operator edit (new plan version) restarts membership cleanly.
    store.swap(build_plan(documents(doors=[])))
    assert evaluator.is_inside(1, "restricted-1") is False


# -- dwell handoff -------------------------------------------------------------------


class _RecordingPoster:
    def __init__(self):
        self.episodes = []

    def submit(self, episode):
        self.episodes.append(episode)
        return True


def test_door_events_feed_the_dwell_tracker_end_to_end():
    plan = build_plan(documents(doors=[DWELL_DOOR]))
    store = FloorPlanStore()
    store.swap(plan)
    poster = _RecordingPoster()
    dwell_config = plan.doors[0].dwell_door_config()
    tracker = DwellTracker(poster, doors={dwell_config.door_id: dwell_config}, enabled=True)
    evaluator = FloorZoneEvaluator("cam-1", store, door_event_sink=tracker.observe)

    evaluator.evaluate([person_at(3.0, 0.2)], 0.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4)], 1.0, WALL)
    evaluator.evaluate([person_at(3.0, 2.6)], 2.0, WALL)   # entry opens the episode
    assert tracker.open_count == 1 and poster.episodes == []
    evaluator.evaluate([person_at(3.0, 1.4)], 121.0, WALL)
    evaluator.evaluate([person_at(3.0, 0.2)], 122.0, WALL)  # exit closes it
    assert tracker.open_count == 0 and len(poster.episodes) == 1
    episode = poster.episodes[0]
    assert episode.door_id == "bathroom-1"
    assert episode.duration_sec == 120.0
    assert episode.over_threshold is True  # threshold is 60 s (1 min on the door)
    assert episode.end_reason == "exit"
    assert episode.cluster_ref == "door-track:bathroom-1:1"  # unnamed track, never dropped


def test_an_approach_opens_no_dwell_episode():
    plan = build_plan(documents(doors=[DWELL_DOOR]))
    store = FloorPlanStore()
    store.swap(plan)
    poster = _RecordingPoster()
    dwell_config = plan.doors[0].dwell_door_config()
    tracker = DwellTracker(poster, doors={dwell_config.door_id: dwell_config}, enabled=True)
    evaluator = FloorZoneEvaluator("cam-1", store, door_event_sink=tracker.observe)
    evaluator.evaluate([person_at(3.0, 0.2)], 0.0, WALL)
    evaluator.evaluate([person_at(3.0, 1.4)], 1.0, WALL)
    evaluator.evaluate([person_at(3.0, 0.2)], 2.0, WALL)  # approach + retreat
    assert tracker.open_count == 0 and poster.episodes == []


# -- role-rule candidates -------------------------------------------------------


def test_entries_and_exits_surface_for_every_zone_type():
    """Confirmed entries/exits pair person + zone identity for role
    rules (ROLE_BASED_RULES s.3.2), beyond restricted intruders."""
    evaluator = _evaluator()
    # Deep inside the restricted corner; entry confirms after dwell.
    evaluator.evaluate([person_at(5.3, 0.9)], 0.0, WALL)
    result = evaluator.evaluate([person_at(5.3, 0.9)], 3.0, WALL)
    assert len(result.entries) == 1
    entry = result.entries[0]
    assert entry.zone_id == "restricted-1"
    assert entry.zone_type == "restricted_entry"
    assert entry.zone_name == "Restricted corner"
    assert entry.person.track_id == 1
    assert result.exits == []
    # Standing inside: no repeat candidate (one per episode).
    result = evaluator.evaluate([person_at(5.3, 0.9)], 4.0, WALL)
    assert result.entries == []
    # Leaving confirms an exit candidate the same way.
    evaluator.evaluate([person_at(3.0, 0.2)], 5.0, WALL)
    result = evaluator.evaluate([person_at(3.0, 0.2)], 8.0, WALL)
    assert len(result.exits) == 1
    assert result.exits[0].zone_id == "restricted-1"
