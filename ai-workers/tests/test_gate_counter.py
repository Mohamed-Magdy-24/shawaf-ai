import time

from worker.gate_counter import GateCounter, GateLineSource

H = ((0.1, 0.5), (0.9, 0.5))   # horizontal line across the middle, drawn left to right


def counter():
    c = GateCounter(flush_every_sec=0)
    c.set_line([0.1, 0.5, 0.9, 0.5])
    return c


def test_opposite_directions_give_opposite_counts():
    c = counter()
    c.update(0, {1: (0.5, 0.4)})
    d1 = c.update(1, {1: (0.5, 0.6)})
    c2 = counter()
    c2.update(0, {1: (0.5, 0.6)})
    d2 = c2.update(1, {1: (0.5, 0.4)})
    assert d1 != d2 and sum(d1) == 1 and sum(d2) == 1


def test_no_line_no_count_and_standing_still_no_count():
    c = GateCounter()
    c.update(0, {1: (0.5, 0.4)})
    assert c.update(1, {1: (0.5, 0.6)}) == (0, 0)
    c = counter()
    for t in range(10):
        assert c.update(t, {1: (0.5, 0.45)}) == (0, 0)


def test_crossing_beyond_the_end_of_the_line_is_not_counted():
    c = counter()
    c.update(0, {1: (0.95, 0.4)})
    assert c.update(1, {1: (0.95, 0.6)}) == (0, 0)


def test_jitter_on_the_line_counts_once_and_id_jump_never():
    c = counter()
    c.update(0, {1: (0.5, 0.49)})
    total = 0
    for i, y in enumerate([0.51, 0.49, 0.51, 0.49], start=1):
        total += sum(c.update(i * 0.3, {1: (0.5, y)}))
    assert total == 1   # cooldown keeps the wobble from counting again
    c = counter()
    c.update(0, {1: (0.5, 0.05)})
    assert c.update(1, {1: (0.5, 0.95)}) == (0, 0)   # 0.9 jump: a new person took over the id, nobody walked


def test_take_flushes_and_resets_and_changing_the_line_forgets_positions():
    c = counter()
    c.update(0, {1: (0.5, 0.4)})
    c.update(1, {1: (0.5, 0.6)})
    out = c.take(2, force=True)
    assert out["in"] + out["out"] == 1 and c.take(3, force=True) is None
    c.update(10, {3: (0.5, 0.4)})
    c.set_line([0.1, 0.45, 0.9, 0.45])
    assert c.update(11, {3: (0.5, 0.6)}) == (0, 0)   # first frame after the change only records a position


def test_set_line_rejects_bad_values():
    c = GateCounter()
    c.set_line([0.1, 0.5, 1.5, 0.5])
    assert c.line is None
    c.set_line(None)
    assert c.line is None


def test_line_source_fetches_in_background_and_survives_errors():
    calls = []

    def get(url, token):
        calls.append((url, token))
        return {"line": [0.1, 0.5, 0.9, 0.5]}
    s = GateLineSource("edged:8080", "tok", "11111111-1111-4111-8111-111111111111", "cam 1", get=get)
    s.poll(0)
    for _ in range(50):
        if s.known:
            break
        time.sleep(0.02)
    assert s.line == [0.1, 0.5, 0.9, 0.5] and "camera_id=cam%201" in calls[0][0] and calls[0][0].startswith("http://edged:8080/")
    s.poll(1)   # not due yet
    time.sleep(0.05)
    assert len(calls) == 1

    def boom(url, token):
        raise OSError("down")
    s2 = GateLineSource("edged:8080", "tok", "s", "c", get=boom)
    s2.poll(0)
    time.sleep(0.1)
    assert s2.line is None and not s2.known
