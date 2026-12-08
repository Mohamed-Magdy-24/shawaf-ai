import time

import grpc

from worker.grpc_client import EdgeIngestionClient


class _Err(grpc.RpcError):
    def __init__(self, code):
        self._code = code

    def code(self):
        return self._code

    def details(self):
        return "x"


class _Resp:
    def __init__(self, accepted=True, duplicate=False):
        self.accepted, self.duplicate, self.status_message = accepted, duplicate, ""


class _Req:
    def __init__(self, i):
        self.event_id = f"e{i}"


class _Client(EdgeIngestionClient):
    def __init__(self, script):
        super().__init__("127.0.0.1:1")
        self.script = list(script)
        self.sent = []

    def submit_event(self, request, timeout=5.0):
        step = self.script.pop(0) if self.script else None
        if isinstance(step, Exception):
            raise step
        self.sent.append(request.event_id)
        return _Resp()


def _wait(cond, seconds=8.0):
    end = time.time() + seconds
    while time.time() < end:
        if cond():
            return True
        time.sleep(0.02)
    return False


def test_event_survives_a_temporary_outage():
    c = _Client([_Err(grpc.StatusCode.UNAVAILABLE), _Err(grpc.StatusCode.UNAVAILABLE)])
    c.submit_event_reliable(_Req(1))
    assert _wait(lambda: c.sent == ["e1"]), "event must be delivered once edged is back"
    assert c.pending_event_count() == 0
    c.close()


def test_permanent_refusal_is_dropped_not_retried_forever():
    c = _Client([_Err(grpc.StatusCode.UNAUTHENTICATED)])
    c.submit_event_reliable(_Req(1))
    assert _wait(lambda: c.pending_event_count() == 0)
    assert c.sent == []
    c.close()


def test_queue_is_bounded_and_never_blocks_the_caller():
    c = _Client([])
    c.MAX_PENDING_EVENTS = 5
    c.script = [_Err(grpc.StatusCode.UNAVAILABLE)] * 1000
    t0 = time.time()
    for i in range(50):
        c.submit_event_reliable(_Req(i))
    assert time.time() - t0 < 1.0
    assert c.pending_event_count() <= 5
    c.close()


def test_event_that_always_makes_edged_fail_internally_is_dropped():
    # A payload edged chokes on (INTERNAL) would otherwise be retried at the
    # head of the queue forever, starving every later safety event.
    c = _Client([_Err(grpc.StatusCode.INTERNAL)] * 3)
    c.MAX_HEAD_ATTEMPTS = 3
    c.submit_event_reliable(_Req(1))
    c.submit_event_reliable(_Req(2))
    assert _wait(lambda: c.sent == ["e2"], seconds=15), "the poisoned head must be dropped so later events flow"
    assert c.pending_event_count() == 0
    c.close()


def test_outage_failures_never_drop_the_head_event():
    # UNAVAILABLE blames the server, not the event: even more consecutive
    # failures than the poison cap must end in delivery once edged is back.
    c = _Client([_Err(grpc.StatusCode.UNAVAILABLE)] * 3)
    c.MAX_HEAD_ATTEMPTS = 3
    c.submit_event_reliable(_Req(1))
    assert _wait(lambda: c.sent == ["e1"], seconds=15)
    assert c.pending_event_count() == 0
    c.close()


def test_order_is_kept():
    c = _Client([])
    for i in range(5):
        c.submit_event_reliable(_Req(i))
    assert _wait(lambda: len(c.sent) == 5)
    assert c.sent == [f"e{i}" for i in range(5)]
    c.close()
