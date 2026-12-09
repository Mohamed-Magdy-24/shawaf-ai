"""Dwell tracker: door events -> episodes, thresholds, stale closes."""
import uuid
from datetime import datetime, timedelta, timezone

import pytest

from worker.persons.dwell import DwellTracker, parse_dwell_doors
from worker.zones_v2.doors import DoorEvent

PERSON = str(uuid.uuid4())
T0 = datetime(2026, 12, 9, 10, 0, tzinfo=timezone.utc)


def _wall(mono):
    return T0 + timedelta(seconds=mono)


class RecordingPoster:
    def __init__(self):
        self.episodes = []

    def submit(self, episode):
        self.episodes.append(episode)
        return True

    def flush(self):
        pass

    def stop(self):
        pass


def _tracker(poster=None, enabled=True, threshold=600.0, **kwargs):
    return DwellTracker(
        poster if poster is not None else RecordingPoster(),
        doors=parse_dwell_doors(
            '{"door-bath-1": {"threshold_sec": %s, "camera_id": "cam-3"}}' % threshold
        ),
        enabled=enabled,
        **kwargs,
    )


def _event(kind, at, track=7, door="door-bath-1"):
    return DoorEvent(kind=kind, door_id=door, track_id=track, at=at)


def test_entry_then_exit_closes_an_episode_with_monotonic_duration():
    poster = RecordingPoster()
    tracker = _tracker(poster)
    assert tracker.observe(_event("entry", 100.0), _wall(100.0)) is None
    assert tracker.open_count == 1
    episode = tracker.observe(_event("exit", 400.0), _wall(400.0))
    assert episode is not None
    assert episode.duration_sec == 300.0
    assert episode.over_threshold is False
    assert episode.end_reason == "exit"
    assert episode.door_id == "door-bath-1" and episode.camera_id == "cam-3"
    assert episode.entered_at == _wall(100.0) and episode.exited_at == _wall(400.0)
    assert poster.episodes == [episode]
    assert tracker.open_count == 0


def test_a_stay_beyond_the_threshold_is_flagged():
    tracker = _tracker()
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    episode = tracker.observe(_event("exit", 601.0), _wall(601.0))
    assert episode.over_threshold is True
    # Exactly at the threshold is not beyond it.
    tracker.observe(_event("entry", 1000.0), _wall(1000.0))
    episode = tracker.observe(_event("exit", 1600.0), _wall(1600.0))
    assert episode.over_threshold is False


def test_approaches_loitering_and_unknown_doors_open_nothing():
    poster = RecordingPoster()
    tracker = _tracker(poster)
    assert tracker.observe(_event("approach", 10.0), _wall(10.0)) is None
    assert tracker.observe(_event("loitering", 20.0), _wall(20.0)) is None
    assert tracker.observe(_event("entry", 30.0, door="door-other"), _wall(30.0)) is None
    assert tracker.open_count == 0 and poster.episodes == []


def test_exit_without_entry_is_ignored():
    tracker = _tracker()
    assert tracker.observe(_event("exit", 50.0), _wall(50.0)) is None
    assert tracker.open_count == 0


def test_disabled_tracker_ignores_everything():
    poster = RecordingPoster()
    tracker = _tracker(poster, enabled=False)
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    assert tracker.observe(_event("exit", 900.0), _wall(900.0)) is None
    assert tracker.open_count == 0 and poster.episodes == []


def test_identity_resolver_names_the_person_else_the_cluster():
    poster = RecordingPoster()
    tracker = _tracker(poster)
    tracker.set_resolver(lambda door_id, track_id: (PERSON, None))
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    episode = tracker.observe(_event("exit", 60.0), _wall(60.0))
    assert episode.person_id == PERSON

    tracker.set_resolver(lambda door_id, track_id: (None, "journey:42"))
    tracker.observe(_event("entry", 100.0, track=9), _wall(100.0))
    episode = tracker.observe(_event("exit", 160.0, track=9), _wall(160.0))
    assert episode.person_id is None and episode.cluster_ref == "journey:42"

    # No resolver at all: the episode still names its door track, so it
    # can be re-attributed later instead of being dropped.
    tracker.set_resolver(None)
    tracker.observe(_event("entry", 200.0, track=11), _wall(200.0))
    episode = tracker.observe(_event("exit", 260.0, track=11), _wall(260.0))
    assert episode.person_id is None
    assert episode.cluster_ref == "door-track:door-bath-1:11"


def test_two_people_can_dwell_at_once():
    tracker = _tracker()
    tracker.observe(_event("entry", 0.0, track=1), _wall(0.0))
    tracker.observe(_event("entry", 10.0, track=2), _wall(10.0))
    first = tracker.observe(_event("exit", 100.0, track=1), _wall(100.0))
    second = tracker.observe(_event("exit", 200.0, track=2), _wall(200.0))
    assert first.duration_sec == 100.0 and second.duration_sec == 190.0


def test_stale_episodes_close_as_track_lost_at_last_seen():
    poster = RecordingPoster()
    tracker = _tracker(poster, max_open_sec=3600.0)
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    tracker.note_seen("door-bath-1", 7, 120.0)
    assert tracker.close_stale(now_mono=1800.0, wall_now=_wall(1800.0)) == []
    closed = tracker.close_stale(now_mono=3601.0, wall_now=_wall(3601.0))
    assert len(closed) == 1
    assert closed[0].end_reason == "track_lost"
    assert closed[0].duration_sec == 120.0  # to last seen, not to the cap
    assert closed[0].exited_at == _wall(120.0)
    assert poster.episodes == closed


def test_close_all_ends_open_episodes_as_shutdown():
    tracker = _tracker()
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    tracker.note_seen("door-bath-1", 7, 45.0)
    closed = tracker.close_all(_wall(9999.0))
    assert len(closed) == 1
    assert closed[0].end_reason == "shutdown" and closed[0].duration_sec == 45.0
    assert tracker.open_count == 0


def test_reentry_without_exit_supersedes_the_open_episode():
    poster = RecordingPoster()
    tracker = _tracker(poster)
    tracker.observe(_event("entry", 0.0), _wall(0.0))
    closed = tracker.observe(_event("entry", 300.0), _wall(300.0))
    assert closed is not None and closed.end_reason == "superseded"
    episode = tracker.observe(_event("exit", 400.0), _wall(400.0))
    assert episode.duration_sec == 100.0
    assert len(poster.episodes) == 2


def test_parse_dwell_doors_accepts_numbers_and_objects_and_skips_bad_entries():
    doors = parse_dwell_doors(
        '{"a": 600, "b": {"threshold_sec": 900, "camera_id": "cam-9", "alert_inbox": true},'
        ' "c": {"threshold_sec": -1}, "d": "soon", "e": {"camera_id": "cam-1"}}'
    )
    assert set(doors) == {"a", "b"}
    assert doors["a"].threshold_sec == 600.0 and doors["a"].camera_id == ""
    assert doors["b"].threshold_sec == 900.0 and doors["b"].camera_id == "cam-9"
    assert doors["b"].alert_inbox is True
    assert parse_dwell_doors("") == {}
    assert parse_dwell_doors("{broken") == {}
    assert parse_dwell_doors('["not", "an", "object"]') == {}
