from worker.edge_http import EdgeHTTPError
from worker.zone_timers import ZoneTimer, ZoneActivityReporter


def run(t, steps, start=1000.0):
    """steps: list of (seconds since start, set of track ids inside)."""
    for s, ids in steps:
        t.update(start + s, 1_700_000_000 + s, set(ids))
    return start


def test_empty_zone_reports_empty_since_watching_started():
    t = ZoneTimer()
    run(t, [(0, []), (10, [])])
    s = t.snapshot(1010.0)
    assert s["occupied"] is False and s["seen_occupied"] is False and s["state_sec"] == 10.0


def test_occupied_then_empty_timers_and_one_interval():
    t = ZoneTimer(grace_sec=3)
    run(t, [(0, []), (5, [1]), (6, [1]), (10, [1, 2]), (11, [1, 2]), (12, [1]), (13, [1])])
    s = t.snapshot(1013.0)
    assert s["occupied"] and s["people"] == 2 and s["state_sec"] == 8.0  # track 2 left 2 s ago, still inside the 3 s grace
    assert s["dwell_sec"][1] == 8.0
    run(t, [(20, []), (25, [])])  # nobody for more than the grace period: interval closes at the last time somebody was seen
    s = t.snapshot(1025.0)
    assert not s["occupied"] and s["seen_occupied"] and s["state_sec"] == 12.0  # empty since second 13
    out = t.drain(1025.0)
    assert len(out) == 1 and out[0]["open"] is False
    assert out[0]["peak_people"] == 2 and out[0]["visits"] == 1  # track 2 was inside only 1 s: not a visit
    assert out[0]["started_at"] == 1_700_000_005 and out[0]["ended_at"] == 1_700_000_013
    # person seconds: 1s*1 (5->6) + 2 stalled-capped steps; integrated only over real steps
    assert 8.0 <= out[0]["person_seconds"] <= 11.0


def test_brief_detection_gap_inside_grace_does_not_split_the_visit():
    t = ZoneTimer(grace_sec=3)
    run(t, [(0, [7]), (1, [7]), (2, []), (3, []), (4, [7]), (5, [7])])
    assert t.snapshot(1005.0)["dwell_sec"][7] == 5.0
    assert t.drain(1005.0, force=True)[0]["visits"] == 1


def test_stalled_stream_is_not_counted_as_time():
    t = ZoneTimer(max_step_sec=2)
    run(t, [(0, [1]), (600, [1])])
    out = t.drain(1600.0, force=True)
    assert out[0]["person_seconds"] <= 2.0


def test_open_interval_is_flushed_periodically_with_same_id_and_closes_on_finish():
    t = ZoneTimer(flush_every_sec=30)
    run(t, [(0, [1]), (1, [1])])
    assert t.drain(1001.0) == []  # too soon
    first = t.drain(1031.0)
    assert len(first) == 1 and first[0]["open"] is True
    run(t, [(40, [1])])
    last = t.finish(1041.0, 0)
    assert len(last) == 1 and last[0]["interval_id"] == first[0]["interval_id"] and last[0]["open"] is False


def test_reporter_retries_failed_sends_and_never_grows_without_bound():
    sent, fail = [], [True]

    def post(url, token, payload):
        if fail[0]:
            raise OSError("down")
        sent.append(payload)

    r = ZoneActivityReporter("127.0.0.1:18080", "tok", "site-1", post=post, max_queue=3, autostart=False)
    assert r.url == "http://127.0.0.1:18080/api/v1/edge/zone-activity"
    for i in range(5):
        r.submit("cam", "zone-1", [{"interval_id": str(i)}])
    assert sent == [] and len(r._queue) == 3
    fail[0] = False
    r.flush()
    assert [p["intervals"][0]["interval_id"] for p in sent] == ["2", "3", "4"]


def test_reporter_drops_a_permanently_refused_payload_and_flows_on():
    # A 4xx refusal (rotated token, tightened validation) is about this
    # payload: keeping it at the head would block every later payload.
    sent = []

    def post(url, token, payload):
        if payload["intervals"][0]["interval_id"] == "bad":
            raise EdgeHTTPError(400, url)
        sent.append(payload)

    r = ZoneActivityReporter("127.0.0.1:18080", "tok", "site-1", post=post, autostart=False)
    r.submit("cam", "zone-1", [{"interval_id": "bad"}])
    r.submit("cam", "zone-1", [{"interval_id": "good"}])
    r.flush()  # the background pass, driven explicitly here
    assert [p["intervals"][0]["interval_id"] for p in sent] == ["good"]
    assert r._queue == []


def test_reporter_keeps_a_transiently_refused_payload_queued():
    def post(url, token, payload):
        raise EdgeHTTPError(503, url)

    r = ZoneActivityReporter("127.0.0.1:18080", "tok", "site-1", post=post, autostart=False)
    r.submit("cam", "zone-1", [{"interval_id": "later"}])
    assert len(r._queue) == 1


def test_reporter_is_off_without_zone_or_token():
    called = []
    r = ZoneActivityReporter("http://x", "", "site", post=lambda *a: called.append(a))
    r.submit("cam", "z", [{"a": 1}])
    r2 = ZoneActivityReporter("http://x", "tok", "site", post=lambda *a: called.append(a))
    r2.submit("cam", "", [{"a": 1}])
    assert called == []


def test_reporter_reads_the_site_late():
    sent, site = [], [""]
    r = ZoneActivityReporter("http://x", "tok", lambda: site[0], post=lambda u, t, p: sent.append(p), autostart=False)
    r.submit("c", "z", [{"a": 1}])
    assert sent == []          # site not known yet: nothing is sent, nothing crashes
    site[0] = "s-1"
    r.submit("c", "z", [{"a": 2}])
    r.flush()
    assert sent[0]["site_id"] == "s-1"


def test_flicker_ids_are_not_counted_as_visits():
    t = ZoneTimer(min_visit_sec=2)
    run(t, [(0, [1]), (0.5, [1]), (1.0, [2]), (1.5, [3]), (2.0, [4]), (2.5, [4]), (6, [5]), (9, [5])])
    out = t.drain(1009.0, force=True)
    assert out[0]["visits"] == 1  # only track 5 stayed 2 s; the short-lived ids were flicker or id switches


def test_payload_batch_id_is_stable_across_retries():
    from worker.zone_timers import ZoneActivityReporter
    sent, fail = [], [True]

    def post(url, token, item):
        if fail[0]:
            raise OSError("down")
        sent.append(item)

    r = ZoneActivityReporter("http://x", "t", "site", post=post, path="/p", autostart=False)
    r.submit_payload({"camera_id": "c", "in": 1})
    fail[0] = False
    r.flush()
    r.submit_payload({"camera_id": "c", "in": 1})
    r.flush()  # the background pass, driven explicitly here
    assert len(sent) == 2 and sent[0]["batch_id"] and sent[0]["batch_id"] != sent[1]["batch_id"]


def test_tunable_reads_env_and_ignores_bad_values(monkeypatch):
    from worker.tuning import tunable
    assert tunable("X_TEST", 3.0) == 3.0
    monkeypatch.setenv("SHAWAF_X_TEST", "4.5")
    assert tunable("X_TEST", 3.0) == 4.5
    monkeypatch.setenv("SHAWAF_X_TEST", "abc")
    assert tunable("X_TEST", 3.0) == 3.0
    monkeypatch.setenv("SHAWAF_X_TEST", "-1")
    assert tunable("X_TEST", 3.0) == 3.0
