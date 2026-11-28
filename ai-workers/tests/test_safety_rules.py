from worker.safety_rules import FallDetector, KeepClearMonitor, NearMissMonitor, TemporalVote, RULES

STAND = (0.40, 0.20, 0.48, 0.60)   # 0.08 wide, 0.40 tall
LYING = (0.35, 0.50, 0.60, 0.60)   # 0.25 wide, 0.10 tall


def test_fall_fires_once_after_staying_down():
    f = FallDetector(down_sec=3)
    fired = []
    for t in range(0, 4):
        fired += f.update(t, {1: STAND})
    for t in range(4, 12):
        fired += f.update(t, {1: LYING})
    assert fired == [1]
    for t in range(12, 20):
        assert f.update(t, {1: LYING}) == []     # no repeat while still down


def test_getting_up_quickly_or_lying_from_the_start_is_not_a_fall():
    f = FallDetector(down_sec=3)
    f.update(0, {1: STAND})
    f.update(1, {1: LYING})
    f.update(2, {1: LYING})
    assert f.update(2.5, {1: STAND}) == []       # up again before 3 s
    g = FallDetector(down_sec=3)
    out = []
    for t in range(0, 20):
        out += g.update(t, {7: LYING})           # never seen upright: a person lying on a bench, a bag, a pallet
    assert out == []


def test_fall_rearms_after_standing_up():
    f = FallDetector(down_sec=2)
    out = []
    for t in (0, 1):
        out += f.update(t, {1: STAND})
    for t in (2, 3, 4, 5):
        out += f.update(t, {1: LYING})
    out += f.update(6, {1: STAND})
    for t in (7, 8, 9, 10):
        out += f.update(t, {1: LYING})
    assert out == [1, 1]


def test_keep_clear_fires_after_limit_and_resets_on_leaving():
    m = KeepClearMonitor([(0, 0), (0.5, 0), (0.5, 0.5), (0, 0.5)], limit_sec=10)
    assert m.update(0, {1: (0.2, 0.2)}) == []
    assert m.update(9, {1: (0.2, 0.2)}) == []
    assert m.update(10, {1: (0.2, 0.2)}) == [1]
    assert m.update(30, {1: (0.2, 0.2)}) == []     # once
    assert m.update(31, {1: (0.9, 0.9)}) == []     # left
    assert m.update(32, {1: (0.2, 0.2)}) == []     # clock restarts
    assert KeepClearMonitor([], 1).update(5, {1: (0.2, 0.2)}) == []   # no area drawn: nothing to watch
    assert m.update(100, {2: (0.9, 0.9)}) == []    # outside the area never counts


def test_temporal_vote_needs_enough_hits_and_then_cools_down():
    v = TemporalVote(need=3, window=5, cooldown_sec=60)
    assert [v.update(t, h) for t, h in enumerate([True, False, True, False])] == [False] * 4
    assert v.update(4, True) is True                # 3 hits in 5 frames
    assert [v.update(5 + t, True) for t in range(5)] == [False] * 5   # cooling down
    assert v.update(100, True) is True   # cooldown over and the window is full of hits again


def test_one_noisy_frame_never_alarms():
    v = TemporalVote(need=6, window=10)
    assert not any(v.update(t, t == 3) for t in range(50))


def test_near_miss_holds_and_cools_down():
    n = NearMissMonitor(min_gap=0.05, hold_sec=1, cooldown_sec=30)
    person, far, near = (0.1, 0.5, 0.15, 0.7), (0.6, 0.5, 0.8, 0.8), (0.18, 0.5, 0.4, 0.8)
    assert n.update(0, [person], [far]) is False
    assert n.update(1, [person], [near]) is False   # just got close
    assert n.update(2.1, [person], [near]) is True
    assert n.update(3, [person], [near]) is False   # cooling down
    assert n.update(4, [], [near]) is False


def test_every_rule_states_its_status():
    assert set(RULES) == {"fall", "blocked_exit", "fight", "fire_smoke", "near_miss", "ppe_zone", "head_cover", "face_mask", "smoking"}
    assert all(r["status"] in {"heuristic", "needs_setup", "needs_model"} and r["note"] for r in RULES.values())


def test_rules_source_is_off_until_the_server_answers_and_keeps_state_on_errors():
    import time
    from worker.safety_runtime import SafetyRulesSource
    s = SafetyRulesSource("edged:1", "t", "s", get=lambda u, t: {"enabled": ["fall"]})
    assert not s.is_on("fall")
    s.poll(0)
    for _ in range(50):
        if s.is_on("fall"):
            break
        time.sleep(0.02)
    assert s.is_on("fall") and not s.is_on("fire_smoke")

    def boom(u, t):
        raise OSError("down")
    s._get, s._next = boom, 0
    s.poll(1)
    time.sleep(0.1)
    assert s.is_on("fall")   # an outage never switches a rule off by accident


def test_keep_clear_source_reads_area_and_keeps_old_on_error():
    from worker.safety_runtime import KeepClearSource
    answers = [{"area": [[0.1, 0.1], [0.6, 0.1], [0.6, 0.5]]}, None]

    def get(url, token):
        a = answers.pop(0)
        if a is None:
            raise OSError("down")
        return a

    s = KeepClearSource("http://x", "t", "site", "cam", get=get)
    s._fetch()
    assert s.area == [(0.1, 0.1), (0.6, 0.1), (0.6, 0.5)]
    s._fetch()
    assert s.area is not None


def test_fight_rule_fires_for_close_fast_movers_only():
    from worker.safety_rules import FightMonitor
    close_fast = FightMonitor()
    out = False
    for i in range(12):   # both people jerk the same way every 0.5 s and stay 0.3 body heights apart
        sw = 0.8 if i % 2 else 0.0
        out = close_fast.update(i * 0.5, {1: (0.40 + sw * 0.5, 0.2, 0.5 + sw * 0.5, 0.6), 2: (0.52 + sw * 0.5, 0.2, 0.62 + sw * 0.5, 0.6)}) or out
    assert out is True
    still = FightMonitor()
    assert not any(still.update(i * 0.5, {1: (0.4, 0.2, 0.5, 0.6), 2: (0.52, 0.2, 0.62, 0.6)}) for i in range(20))
    far = FightMonitor()
    fired = False
    for i in range(12):   # fast, but 4 body heights apart
        sw = 0.8 if i % 2 else 0.0
        fired = far.update(i * 0.5, {1: (0.05 + sw * 0.5, 0.2, 0.15 + sw * 0.5, 0.6), 2: (1.85 + sw * 0.5, 0.2, 1.95 + sw * 0.5, 0.6)}) or fired
    assert fired is False
